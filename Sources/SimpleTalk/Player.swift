import AVFoundation
import MediaToolbox
import Observation

/// Плеер записи: части звонка склеиваются в одну дорожку, текущее время обновляется 5 раз в секунду.
@MainActor @Observable
final class Player {
    private(set) var time: Double = 0
    private(set) var duration: Double = 0
    private(set) var playing = false
    private(set) var error: String?
    /// Скорость: длинные созвоны удобно слушать на 1.5.
    var rate: Float = 1 {
        didSet { if playing { player.rate = rate } }
    }
    private let player = AVPlayer()
    private var observer: Any?
    private var clipEnd: Any?
    private var loaded = false
    private var pending: (at: Double, play: Bool)?

    init(files: [String]) {
        observer = player.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.2, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated {
                self?.time = t.seconds
                self?.playing = self?.player.rate != 0
            }
        }
        Task { await load(files) }
    }

    isolated deinit {
        if let observer { player.removeTimeObserver(observer) }
    }

    private func load(_ files: [String]) async {
        do {
            let comp = AVMutableComposition()
            guard let track = comp.addMutableTrack(withMediaType: .audio, preferredTrackID: kCMPersistentTrackID_Invalid) else { return }
            var at = CMTime.zero
            var stereo = false
            for f in files {
                let asset = AVURLAsset(url: URL(fileURLWithPath: f))
                let d = try await asset.load(.duration)
                guard let src = try await asset.loadTracks(withMediaType: .audio).first else { continue }
                try track.insertTimeRange(CMTimeRange(start: .zero, duration: d), of: src, at: at)
                at = at + d
                let formats = try await src.load(.formatDescriptions)
                stereo = stereo || formats.contains { CMAudioFormatDescriptionGetStreamBasicDescription($0)?.pointee.mChannelsPerFrame == 2 }
            }
            duration = at.seconds
            let item = AVPlayerItem(asset: comp)
            if stereo { item.audioMix = CenterMix.mix(for: track) }
            player.replaceCurrentItem(with: item)
            loaded = true
            if let p = pending {
                pending = nil
                seek(p.at, play: p.play)
            }
        } catch {
            self.error = "Не открыть звук: \(error.localizedDescription)"
        }
    }

    func toggle() {
        if player.rate == 0 { player.playImmediately(atRate: rate) } else { player.pause() }
        playing = player.rate != 0
    }

    func seek(_ seconds: Double, play: Bool = true) {
        guard loaded else {
            pending = (seconds, play)
            time = seconds
            return
        }
        player.seek(to: CMTime(seconds: max(0, seconds), preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        time = seconds
        if play {
            player.playImmediately(atRate: rate)
            playing = true
        }
    }

    func skip(_ delta: Double) {
        seek(time + delta, play: playing)
    }

    func stop() {
        player.pause()
    }

    /// Отрывок from...to и пауза в конце: послушать голос, не листая запись.
    func play(from: Double, to: Double) {
        if let clipEnd { player.removeTimeObserver(clipEnd) }
        clipEnd = player.addBoundaryTimeObserver(forTimes: [NSValue(time: CMTime(seconds: to, preferredTimescale: 600))], queue: .main) { [weak self] in
            MainActor.assumeIsolated {
                self?.player.pause()
                self?.playing = false
                if let c = self?.clipEnd { self?.player.removeTimeObserver(c) }
                self?.clipEnd = nil
            }
        }
        seek(from)
    }
}

/// Оба канала в оба уха. Своя запись созвона пишется "я слева, собеседник справа" - так голоса точно делятся
/// при расшифровке, но слушать в наушниках, когда каждый в своём ухе, неудобно. Файл остаётся как есть.
enum CenterMix {
    static func mix(for track: AVAssetTrack) -> AVAudioMix? {
        var callbacks = MTAudioProcessingTapCallbacks(
            version: kMTAudioProcessingTapCallbacksVersion_0, clientInfo: nil, init: nil, finalize: nil, prepare: nil, unprepare: nil,
            process: { tap, frames, _, buffers, framesOut, flagsOut in
                guard MTAudioProcessingTapGetSourceAudio(tap, frames, buffers, flagsOut, nil, framesOut) == noErr else { return }
                let list = UnsafeMutableAudioBufferListPointer(buffers)
                let n = Int(framesOut.pointee)
                // Сумма, а не среднее: обычно говорит один, и его голос не должен стать тише вдвое.
                if list.count == 2, let l = list[0].mData?.assumingMemoryBound(to: Float.self),
                   let r = list[1].mData?.assumingMemoryBound(to: Float.self) {
                    for i in 0..<n {
                        let m = max(-1, min(1, l[i] + r[i]))
                        l[i] = m
                        r[i] = m
                    }
                } else if list.count == 1, list[0].mNumberChannels == 2, let p = list[0].mData?.assumingMemoryBound(to: Float.self) {
                    for i in 0..<n {
                        let m = max(-1, min(1, p[2 * i] + p[2 * i + 1]))
                        p[2 * i] = m
                        p[2 * i + 1] = m
                    }
                }
            })
        var tap: MTAudioProcessingTap?
        guard MTAudioProcessingTapCreate(kCFAllocatorDefault, &callbacks, kMTAudioProcessingTapCreationFlag_PostEffects, &tap) == noErr,
              let tap else { return nil }
        let params = AVMutableAudioMixInputParameters(track: track)
        params.audioTapProcessor = tap
        let mix = AVMutableAudioMix()
        mix.inputParameters = [params]
        return mix
    }
}
