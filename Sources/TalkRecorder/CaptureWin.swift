#if os(Windows)
import CWasapi
import Foundation
import TalkEngine
import WinSDK

/// Запись созвона на Windows: микрофон и петля звука системы через WASAPI, дорожки mic.f32 и sys.f32 как на Маке.
final class Capture: @unchecked Sendable {
    static let rate = 48000.0

    /// Дорожка: файл и пересчёт частоты устройства в 48 кГц.
    private final class Track {
        let name: String
        let handle: FileHandle
        var device: OpaquePointer?
        var deviceRate = 0
        /// Сколько отсчётов устройства на один отсчёт дорожки.
        var step = 1.0
        /// Место следующего отсчёта во входе; от -1 до 0 - между прошлым куском и этим.
        var pos = 0.0
        var last: Float = 0
        var peak: Float = 0
        var samples = 0
        var reads = 0

        init(_ url: URL, name: String) throws {
            FileManager.default.createFile(atPath: url.path, contents: nil)
            handle = try FileHandle(forWritingTo: url)
            self.name = name
        }

        func append(_ input: UnsafeBufferPointer<Float>) {
            var out: [Float]
            if step == 1 {
                out = Array(input)
            } else {
                out = []
                out.reserveCapacity(Int(Double(input.count) / step) + 2)
                while true {
                    let i = Int(pos.rounded(.down))
                    guard i + 1 < input.count else { break }
                    let a = i < 0 ? last : input[i]
                    out.append(a + (input[i + 1] - a) * Float(pos - Double(i)))
                    pos += step
                }
                pos -= Double(input.count)
                last = input[input.count - 1]
            }
            for v in out { peak = max(peak, abs(v)) }
            samples += out.count
            reads += 1
            out.withUnsafeBufferPointer { try? handle.write(contentsOf: Data(buffer: $0)) }
        }

        func silence(_ count: Int) {
            guard count > 0 else { return }
            samples += count
            try? handle.write(contentsOf: Data(count: count * MemoryLayout<Float>.size))
        }
    }

    private let mic: Track
    private let sys: Track
    private let lock = NSLock()
    private var running = false
    private var paused = false
    /// Чей звук писать вместо всей системы: главный процесс программы созвона.
    private var target: UInt32?
    private let finished = DispatchSemaphore(value: 0)
    private let onError: @Sendable (String) -> Void

    init(dir: URL, onError: @escaping @Sendable (String) -> Void) throws {
        mic = try Track(dir.appendingPathComponent("mic.f32"), name: "микрофон")
        sys = try Track(dir.appendingPathComponent("sys.f32"), name: "звук системы")
        self.onError = onError
    }

    /// Устройства открываются на потоке записи: COM живёт на нём.
    /// app "pid:<номер>" - звук только этой программы, иначе весь звук системы.
    func start(app: String?) async throws -> String {
        if let app, !app.isEmpty {
            guard app.hasPrefix("pid:"), let pid = UInt32(app.dropFirst(4)) else { throw CaptureError.unsupported }
            target = wasapi_process_root(pid)
        }
        lock.withLock { running = true }
        try await withCheckedThrowingContinuation { (opened: CheckedContinuation<Void, Error>) in
            let thread = Thread { [self] in run(opened) }
            thread.name = "запись созвона"
            thread.start()
        }
        return ""
    }

    private func run(_ opened: CheckedContinuation<Void, Error>) {
        // Расшифровка в том же процессе грузит все ядра: поток записи не должен ждать своей очереди.
        SetThreadPriority(GetCurrentThread(), THREAD_PRIORITY_TIME_CRITICAL)
        _ = wasapi_init()
        defer {
            wasapi_done()
            finished.signal()
        }
        var err: CLong = 0
        guard let m = wasapi_open(0, &err) else {
            lock.withLock { running = false }
            return opened.resume(throwing: CaptureError.device(mic.name, err))
        }
        // Петля одной программы есть с Windows 10 2004; где её нет - весь звук системы, как раньше.
        var s = target.flatMap { wasapi_open_process($0, &err) }
        if let pid = target, s == nil { Log.info("запись созвона", "звук только программы \(pid) недоступен (\(err)), пишу весь звук системы") }
        if s == nil { s = wasapi_open(1, &err) }
        guard let s else {
            wasapi_close(m)
            lock.withLock { running = false }
            return opened.resume(throwing: CaptureError.device(sys.name, err))
        }
        for (t, d) in [(mic, m), (sys, s)] {
            t.device = d
            t.deviceRate = Int(wasapi_rate(d))
            t.step = Double(t.deviceRate) / Self.rate
        }
        opened.resume()

        let capacity: Int32 = 96_000
        let buf = UnsafeMutablePointer<Float>.allocate(capacity: Int(capacity))
        defer {
            buf.deallocate()
            wasapi_close(m)
            wasapi_close(s)
        }
        while lock.withLock({ running }) {
            let pausedNow = lock.withLock { paused }
            var got: [Int] = []
            for t in [mic, sys] {
                let n = Int(wasapi_read(t.device, buf, capacity))
                if n < 0 {
                    lock.withLock { running = false }
                    onError("\(t.name): устройство отключилось")
                    return
                }
                got.append(n)
                if n > 0, !pausedNow { lock.withLock { t.append(UnsafeBufferPointer(start: buf, count: n)) } }
            }
            // Петля молчит, пока в системе нет звука: добиваем отстающую дорожку тишиной, чтобы шли вровень.
            if !pausedNow {
                lock.withLock {
                    for (i, t) in [mic, sys].enumerated() where got[i] == 0 {
                        let lag = [mic, sys][1 - i].samples - t.samples
                        if lag > Int(Self.rate * 0.05) { t.silence(lag - Int(Self.rate * 0.02)) }
                    }
                }
            }
            Thread.sleep(forTimeInterval: 0.01)
        }
    }

    func levels() -> (mic: Float, sys: Float, elapsed: Double) {
        lock.withLock {
            defer {
                mic.peak = 0
                sys.peak = 0
            }
            return (mic.peak, sys.peak, Double(max(mic.samples, sys.samples)) / Self.rate)
        }
    }

    func diagnostics() -> String {
        lock.withLock {
            "микрофон \(mic.deviceRate) Гц, кусков \(mic.reads); звук системы \(sys.deviceRate) Гц, кусков \(sys.reads)"
        }
    }

    func elapsed() -> Double {
        lock.withLock { Double(max(mic.samples, sys.samples)) / Self.rate }
    }

    func setPaused(_ on: Bool) {
        lock.withLock { paused = on }
    }

    func stop() async {
        let wasRunning = lock.withLock {
            defer { running = false }
            return running
        }
        if wasRunning {
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.global().async {
                    self.finished.wait()
                    done.resume()
                }
            }
        }
        try? mic.handle.close()
        try? sys.handle.close()
    }
}

enum CaptureError: LocalizedError {
    case unsupported
    case device(String, CLong)

    var errorDescription: String? {
        switch self {
        case .unsupported:
            return "на Windows пишется весь звук системы, без выбора программы"
        case .device(let what, let hr):
            let code = UInt32(bitPattern: Int32(truncatingIfNeeded: hr))
            switch code {
            case 0x8007_0005:
                return "\(what): нет доступа. Параметры Windows -> Конфиденциальность -> Микрофон: разрешите доступ классическим приложениям"
            case 0x8007_0490:
                return "\(what): устройство не найдено"
            default:
                return "\(what) не открылся (0x\(String(code, radix: 16)))"
            }
        }
    }
}
#endif
