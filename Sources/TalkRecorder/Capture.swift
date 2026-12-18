#if os(macOS)
import AppKit
import AVFoundation
import CoreAudio
import Foundation
import ScreenCaptureKit

/// Дорожка: сырые float32 48 кГц моно в файл.
final class Track {
    let handle: FileHandle
    var peak: Float = 0
    var samples = 0

    init(_ url: URL) throws {
        FileManager.default.createFile(atPath: url.path, contents: nil)
        handle = try FileHandle(forWritingTo: url)
    }
}

/// Захват через ScreenCaptureKit: микрофон и звук системы или выбранных приложений, две дорожки по времени буфера.
/// Буферы приходят на своей очереди, всё состояние под замком.
final class Capture: NSObject, SCStreamOutput, SCStreamDelegate, @unchecked Sendable {
    static let rate = 48000.0

    private let mic: Track
    private let sys: Track
    private let lock = NSLock()
    private var stream: SCStream?
    private var filter: SCContentFilter?
    private var cfg: SCStreamConfiguration?
    private var unwatch: (() -> Void)?
    // Дорожки пишутся по времени буфера, а не подряд: звук системы приходит не всегда, и без этого дорожки разъедутся.
    private var t0: Double?
    private var pausedTotal = 0.0
    private var pausedAt: Double?
    private var paused = false
    private var warned = Set<String>()
    /// Сколько буферов пришло по типам и сколько не удалось разобрать: для разбора, когда звука нет.
    private var got: [String: Int] = [:]
    /// Пересчёт частоты по дорожкам: у конвертера своё состояние, и стыки буферов не щёлкают.
    private var converters: [String: (rate: Double, converter: AVAudioConverter)] = [:]
    private let onError: @Sendable (String) -> Void

    init(dir: URL, onError: @escaping @Sendable (String) -> Void) throws {
        mic = try Track(dir.appendingPathComponent("mic.f32"))
        sys = try Track(dir.appendingPathComponent("sys.f32"))
        self.onError = onError
    }

    /// Приложения, чей звук можно писать отдельно.
    static func apps() async throws -> [SCRunningApplication] {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        let me = Bundle.main.bundleIdentifier
        var seen = Set<String>()
        // Система отдаёт все процессы с окнами, включая службы и вспомогательные окна: оставляем обычные приложения, по одному.
        return content.applications.filter {
            !$0.applicationName.isEmpty && $0.bundleIdentifier != me
                && NSRunningApplication(processIdentifier: $0.processID)?.activationPolicy == .regular
                && seen.insert($0.bundleIdentifier).inserted
        }
        .sorted { $0.applicationName.localizedCaseInsensitiveCompare($1.applicationName) == .orderedAscending }
    }

    /// Начинает захват; app - часть названия или bundle id, nil - весь звук системы. Возвращает имя найденного приложения.
    func start(app: String?) async throws -> String {
        let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
        guard let display = content.displays.first else { throw RecorderError.noDisplay }
        var filter = SCContentFilter(display: display, excludingApplications: [], exceptingWindows: [])
        var name = ""
        if let app = app?.lowercased(), !app.isEmpty {
            let found = content.applications.filter {
                $0.applicationName.lowercased().contains(app) || $0.bundleIdentifier.lowercased().contains(app)
            }
            guard !found.isEmpty else { throw RecorderError.appNotRunning(app) }
            filter = SCContentFilter(display: display, including: found, exceptingWindows: [])
            name = found.map(\.applicationName).joined(separator: ", ")
        }
        let cfg = SCStreamConfiguration()
        cfg.capturesAudio = true
        cfg.captureMicrophone = true
        cfg.excludesCurrentProcessAudio = true
        cfg.sampleRate = Int(Self.rate)
        cfg.channelCount = 1
        // Видео не нужно, но поток без него не стартует: кадр 2x2 раз в секунду почти ничего не стоит.
        cfg.width = 2
        cfg.height = 2
        cfg.minimumFrameInterval = CMTime(value: 1, timescale: 1)
        let s = try await open(filter, cfg)
        lock.withLock {
            stream = s
            self.filter = filter
            self.cfg = cfg
        }
        watchInputDevice()
        return name
    }

    private func open(_ filter: SCContentFilter, _ cfg: SCStreamConfiguration) async throws -> SCStream {
        let s = SCStream(filter: filter, configuration: cfg, delegate: self)
        let q = DispatchQueue(label: "simple-talk.capture")
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: q)
        try s.addStreamOutput(self, type: .audio, sampleHandlerQueue: q)
        try s.addStreamOutput(self, type: .microphone, sampleHandlerQueue: q)
        try await s.startCapture()
        return s
    }

    /// Сняли наушники - вход по умолчанию сменился, а поток остался на старом микрофоне и пишет тишину.
    /// Поток перезапускается; время буферов идёт по часам системы, так что дорожки не разъедутся.
    private func watchInputDevice() {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultInputDevice,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            guard let self else { return }
            Task { await self.restart() }
        }
        let system = AudioObjectID(kAudioObjectSystemObject)
        AudioObjectAddPropertyListenerBlock(system, &addr, nil, block)
        unwatch = { AudioObjectRemovePropertyListenerBlock(system, &addr, nil, block) }
    }

    private func restart() async {
        let (old, filter, cfg) = lock.withLock { (stream, self.filter, self.cfg) }
        guard let old, let filter, let cfg else { return }
        try? await old.stopCapture()
        do {
            let s = try await open(filter, cfg)
            lock.withLock { stream = s }
        } catch {
            onError("не удалось переключиться на новый микрофон: \(error.localizedDescription)")
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer buf: CMSampleBuffer, of type: SCStreamOutputType) {
        let track: Track
        let kind: String
        switch type {
        case .audio: (track, kind) = (sys, "звук")
        case .microphone: (track, kind) = (mic, "микрофон")
        default:
            lock.withLock { got["кадры", default: 0] += 1 }
            return
        }
        guard let data = mono(buf, kind) else {
            lock.withLock { got[kind + " не разобран", default: 0] += 1 }
            return
        }
        lock.withLock { got[kind, default: 0] += 1 }
        let pts = CMSampleBufferGetPresentationTimeStamp(buf).seconds
        lock.lock()
        defer { lock.unlock() }
        if paused { return }
        if t0 == nil { t0 = pts }
        let at = Int(((pts - t0!) - pausedTotal) * Self.rate)
        if at > track.samples {
            track.handle.write(Data(count: (at - track.samples) * 4))
            track.samples = at
        }
        track.handle.write(data)
        track.samples += data.count / 4
        data.withUnsafeBytes { raw in
            for v in raw.bindMemory(to: Float.self) { track.peak = max(track.peak, abs(v)) }
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        onError(error.localizedDescription)
    }

    /// Микрофон может прийти в два канала: сводим в моно float32 48 кГц.
    private func mono(_ buf: CMSampleBuffer, _ kind: String) -> Data? {
        guard let fmt = CMSampleBufferGetFormatDescription(buf),
              let asbd = CMAudioFormatDescriptionGetStreamBasicDescription(fmt)?.pointee else { return nil }
        // Размер списка буферов спрашиваем у системы: заранее выделенного может не хватить.
        let flags = kCMSampleBufferFlag_AudioBufferList_Assure16ByteAlignment
        var size = 0
        var st = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            buf, bufferListSizeNeededOut: &size, bufferListOut: nil, bufferListSize: 0, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: flags, blockBufferOut: nil)
        guard st == noErr, size > 0 else { return failed(st) }
        var block: CMBlockBuffer?
        let abl = UnsafeMutableRawPointer.allocate(byteCount: size, alignment: 16).bindMemory(to: AudioBufferList.self, capacity: 1)
        defer { abl.deallocate() }
        st = CMSampleBufferGetAudioBufferListWithRetainedBlockBuffer(
            buf, bufferListSizeNeededOut: nil, bufferListOut: abl, bufferListSize: size, blockBufferAllocator: nil,
            blockBufferMemoryAllocator: nil, flags: flags, blockBufferOut: &block)
        guard st == noErr else { return failed(st) }
        let buffers = UnsafeMutableAudioBufferListPointer(abl)
        let frames = CMSampleBufferGetNumSamples(buf)
        let isFloat = asbd.mFormatFlags & kAudioFormatFlagIsFloat != 0
        let interleaved = asbd.mFormatFlags & kAudioFormatFlagIsNonInterleaved == 0
        let ch = Int(asbd.mChannelsPerFrame)
        var out = [Float](repeating: 0, count: frames)
        for (bi, b) in buffers.enumerated() {
            guard let p = b.mData else { continue }
            let n = interleaved ? ch : 1
            for i in 0..<frames {
                var sum: Float = 0
                for c in 0..<n {
                    let idx = interleaved ? i * ch + c : i
                    sum += isFloat ? p.assumingMemoryBound(to: Float.self)[idx] : Float(p.assumingMemoryBound(to: Int16.self)[idx]) / 32768
                }
                out[i] += sum / Float(interleaved ? ch : buffers.count)
            }
            if interleaved && bi == 0 { break }
        }
        let fixed = lock.withLock { resample(out, from: asbd.mSampleRate, kind) }
        return fixed.withUnsafeBufferPointer { Data(buffer: $0) }
    }

    /// Микрофон гарнитуры по Bluetooth приходит в 16 кГц, хотя просили 48: дорожка считается по 48 кГц, и без пересчёта
    /// каждый буфер занял бы треть своего места, а остальное - тишина. Звучит как дрожание, слов не разобрать.
    private func resample(_ samples: [Float], from rate: Double, _ kind: String) -> [Float] {
        guard rate > 0, Int(rate) != Int(Self.rate), !samples.isEmpty else { return samples }
        let conv: AVAudioConverter
        if let c = converters[kind], c.rate == rate {
            conv = c.converter
        } else {
            guard let src = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: rate, channels: 1, interleaved: false),
                  let dst = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: Self.rate, channels: 1, interleaved: false),
                  let c = AVAudioConverter(from: src, to: dst) else { return samples }
            converters[kind] = (rate, c)
            conv = c
        }
        guard let input = AVAudioPCMBuffer(pcmFormat: conv.inputFormat, frameCapacity: AVAudioFrameCount(samples.count)),
              let output = AVAudioPCMBuffer(pcmFormat: conv.outputFormat,
                                            frameCapacity: AVAudioFrameCount(Double(samples.count) * Self.rate / rate) + 64)
        else { return samples }
        input.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { input.floatChannelData![0].update(from: $0.baseAddress!, count: samples.count) }
        var fed = false
        var error: NSError?
        conv.convert(to: output, error: &error) { _, status in
            if fed {
                status.pointee = .noDataNow
                return nil
            }
            fed = true
            status.pointee = .haveData
            return input
        }
        if error != nil, warned.insert("rate").inserted {
            onError("не удалось пересчитать частоту \(Int(rate)) Гц: \(error!.localizedDescription)")
        }
        return Array(UnsafeBufferPointer(start: output.floatChannelData![0], count: Int(output.frameLength)))
    }

    private func failed(_ status: OSStatus) -> Data? {
        lock.withLock { got["код \(status)", default: 0] += 1 }
        return nil
    }

    /// Уровни за время с прошлого вызова и сколько записано, секунд.
    func levels() -> (mic: Float, sys: Float, elapsed: Double) {
        lock.withLock {
            defer {
                mic.peak = 0
                sys.peak = 0
            }
            return (mic.peak, sys.peak, Double(max(mic.samples, sys.samples)) / Self.rate)
        }
    }

    /// Что пришло от системы: "звук 120, микрофон 0, кадры 3".
    func diagnostics() -> String {
        lock.withLock {
            got.isEmpty ? "буферов не было" : got.sorted { $0.key < $1.key }.map { "\($0.key) \($0.value)" }.joined(separator: ", ")
        }
    }

    /// Сколько записано, секунд.
    func elapsed() -> Double {
        lock.withLock { Double(max(mic.samples, sys.samples)) / Self.rate }
    }

    func setPaused(_ on: Bool) {
        let now = CMClockGetTime(CMClockGetHostTimeClock()).seconds
        lock.withLock {
            if on && !paused {
                paused = true
                pausedAt = now
            } else if !on && paused {
                paused = false
                pausedTotal += now - (pausedAt ?? now)
            }
        }
    }

    func stop() async {
        unwatch?()
        unwatch = nil
        let s = lock.withLock { stream }
        try? await s?.stopCapture()
        lock.withLock {
            stream = nil
            try? mic.handle.close()
            try? sys.handle.close()
        }
    }
}
#endif
