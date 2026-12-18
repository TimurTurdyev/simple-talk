import Foundation

/// Поиск речи Silero VAD (ONNX): вероятность речи на каждые 32 мс и куски речи по ним - тот же разбор,
/// что get_speech_timestamps в пакете silero-vad, чтобы куски совпадали с прежними.
public final class SileroVAD: @unchecked Sendable {
    static let rate = 16000
    static let window = 512
    static let context = 64
    let session: Session

    public init(model: URL) throws {
        session = try Session(model, threads: 1)
    }

    /// Вероятность речи для каждого окна в 512 отсчётов; последнее окно дополнено нулями.
    public func probabilities(_ pcm: [Float]) throws -> [Float] {
        var state = [Float](repeating: 0, count: 2 * 128)
        var ctx = [Float](repeating: 0, count: Self.context)
        var out: [Float] = []
        out.reserveCapacity(pcm.count / Self.window + 1)
        var start = 0
        let sr = Tensor([Int64(Self.rate)], [])
        while start < pcm.count {
            var chunk = Array(pcm[start..<min(start + Self.window, pcm.count)])
            if chunk.count < Self.window { chunk += [Float](repeating: 0, count: Self.window - chunk.count) }
            let x = ctx + chunk
            let r = try session.run([("input", Tensor(x, [1, x.count])), ("state", Tensor(state, [2, 1, 128])), ("sr", sr)],
                                    outputs: ["output", "stateN"])
            out.append(r[0].floats[0])
            state = r[1].floats
            ctx = Array(x.suffix(Self.context))
            start += Self.window
        }
        return out
    }

    public struct Options: Sendable {
        public var threshold: Float = 0.5
        public var minSpeechMs = 250.0
        public var maxSpeechS = Double.infinity
        public var minSilenceMs = 100.0
        public var speechPadMs = 30.0
        public var minSilenceAtMaxSpeechMs = 98.0

        public init(threshold: Float = 0.5, maxSpeechS: Double = .infinity, minSilenceMs: Double = 100, speechPadMs: Double = 30) {
            self.threshold = threshold
            self.maxSpeechS = maxSpeechS
            self.minSilenceMs = minSilenceMs
            self.speechPadMs = speechPadMs
        }
    }

    /// Куски речи в секундах, округлённые до десятых, как return_seconds=True; length - отсчётов в звуке.
    public static func speech(_ probs: [Float], length: Int, _ o: Options) -> [(start: Double, end: Double)] {
        let w = Double(window), sr = Double(rate)
        let minSpeech = sr * o.minSpeechMs / 1000
        let pad = sr * o.speechPadMs / 1000
        let maxSpeech = sr * o.maxSpeechS - w - 2 * pad
        let minSilence = sr * o.minSilenceMs / 1000
        let minSilenceAtMax = sr * o.minSilenceAtMaxSpeechMs / 1000
        let neg = max(o.threshold - 0.15, 0.01)
        var triggered = false
        var speeches: [(start: Double, end: Double)] = []
        var cur: (start: Double, end: Double)?
        var tempEnd = 0.0, prevEnd = 0.0, nextStart = 0.0
        var possible: [(end: Double, dur: Double)] = []

        for (i, p) in probs.enumerated() {
            let sample = w * Double(i)
            if p >= o.threshold && tempEnd != 0 {
                let sil = sample - tempEnd
                if sil > minSilenceAtMax { possible.append((tempEnd, sil)) }
                tempEnd = 0
                if nextStart < prevEnd { nextStart = sample }
            }
            if p >= o.threshold && !triggered {
                triggered = true
                cur = (sample, 0)
                continue
            }
            if triggered, let c = cur, sample - c.start > maxSpeech {
                // Кусок дорос до предела: режем по самой длинной паузе внутри него (use_max_poss_sil_at_max_speech).
                if let best = possible.max(by: { $0.dur < $1.dur }) {
                    prevEnd = best.end
                    speeches.append((c.start, prevEnd))
                    cur = nil
                    nextStart = prevEnd + best.dur
                    if nextStart < prevEnd + sample {
                        cur = (nextStart, 0)
                    } else {
                        triggered = false
                    }
                    prevEnd = 0
                    nextStart = 0
                    tempEnd = 0
                    possible = []
                } else {
                    speeches.append((c.start, sample))
                    cur = nil
                    prevEnd = 0
                    nextStart = 0
                    tempEnd = 0
                    triggered = false
                    possible = []
                    continue
                }
            }
            if p < neg && triggered {
                if tempEnd == 0 { tempEnd = sample }
                if sample - tempEnd < minSilence { continue }
                if let c = cur, tempEnd - c.start > minSpeech { speeches.append((c.start, tempEnd)) }
                cur = nil
                prevEnd = 0
                nextStart = 0
                tempEnd = 0
                triggered = false
                possible = []
                continue
            }
        }
        if let c = cur, Double(length) - c.start > minSpeech { speeches.append((c.start, Double(length))) }

        for i in speeches.indices {
            if i == 0 { speeches[i].start = max(0, (speeches[i].start - pad).rounded(.towardZero)) }
            if i != speeches.count - 1 {
                let silence = speeches[i + 1].start - speeches[i].end
                if silence < 2 * pad {
                    speeches[i].end += (silence / 2).rounded(.down)
                    speeches[i + 1].start = max(0, (speeches[i + 1].start - (silence / 2).rounded(.down)).rounded(.towardZero))
                } else {
                    speeches[i].end = min(Double(length), (speeches[i].end + pad).rounded(.towardZero))
                    speeches[i + 1].start = max(0, (speeches[i + 1].start - pad).rounded(.towardZero))
                }
            } else {
                speeches[i].end = min(Double(length), (speeches[i].end + pad).rounded(.towardZero))
            }
        }
        let seconds = Double(length) / sr
        return speeches.map { (max(rounded($0.start / sr, 1), 0), min(rounded($0.end / sr, 1), seconds)) }
    }
}
