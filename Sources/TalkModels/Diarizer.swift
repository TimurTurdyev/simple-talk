import Foundation

/// Разбивка по голосам Nemotron 3 Diarization (ONNX): кто когда говорит. Запись идёт кусками по 27 с, каждый кусок
/// слушает ещё кэш самых характерных кадров каждого голоса и очередь последних кадров - так голоса узнаются через
/// всю запись. Повторяет Nemotron3DiarizationForAudioFrameClassification из transformers в режиме целой записи.
public final class Diarizer: @unchecked Sendable {
    struct Config: Decodable {
        var sample_rate: Int
        var n_fft: Int
        var win_length: Int
        var hop_length: Int
        var features: Int
        var preemphasis: Double
        var subsampling: Int
        var speakers: Int
        var chunk: Int
        var right_context: Int
        var fifo: Int
        var update_period: Int
        var cache: Int
        var silence_frames: Int
        var score_threshold: Float
        var latest_boost: Float
        var min_positive_rate: Double
        var strong_boost_rate: Double
        var weak_boost_rate: Double
    }

    let config: Config
    let silence: [Float]
    let embed: Session
    let core: Session
    let mel: NemoMel
    let dim: Int

    /// dir - папка выгрузки (tools/export/diarization_onnx.py).
    public init(dir: URL) throws {
        config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: dir.appendingPathComponent("config.json")))
        silence = try JSONDecoder().decode([Float].self, from: Data(contentsOf: dir.appendingPathComponent("silence.json")))
        dim = silence.count
        embed = try Session(dir.appendingPathComponent("embed.onnx"), threads: 1)
        core = try Session(dir.appendingPathComponent("core.onnx"))
        mel = NemoMel(rate: config.sample_rate, nFFT: config.n_fft, win: config.win_length, hop: config.hop_length,
                      bins: config.features, preemphasis: config.preemphasis)
    }

    /// Куски речи по голосам: как extract_speaker_dict, затем куски одного голоса с паузой до 0.5 с склеены,
    /// а короче 0.3 с выброшены. Номера голосов - по первому появлению в записи, с 0.
    public func speech(_ pcm: [Float], progress: ((Int, Int) -> Void)? = nil) throws -> [Turn] {
        let active = try activity(pcm, progress: progress)
        let step = Double(config.hop_length) / Double(config.sample_rate)
        var segs: [Turn] = []
        for spk in 0..<config.speakers {
            var start: Int?
            for f in 0...active.count {
                let on = f < active.count && active[f][spk]
                if on, start == nil { start = f }
                if !on, let s = start {
                    segs.append(Turn(start: rounded(Double(s) * step, 2), end: rounded(Double(f) * step, 2), voice: spk))
                    start = nil
                }
            }
        }
        var merged: [Turn] = []
        for s in segs {
            if let last = merged.last, last.voice == s.voice, s.start - last.end < 0.5 {
                merged[merged.count - 1].end = max(last.end, s.end)
            } else {
                merged.append(s)
            }
        }
        return merged.filter { $0.end - $0.start >= 0.3 }
    }

    /// Активность голосов по кадрам 10 мс: [кадр][голос].
    func activity(_ pcm: [Float], progress: ((Int, Int) -> Void)?) throws -> [[Bool]] {
        let c = config, factor = c.subsampling
        let frames = pcm.count / c.hop_length + 1
        // Последний кадр центрированного окна признаков пуст (маска процессора); если он один в своей восьмёрке,
        // кадр encoder из него не считается вовсе - так же, как маска внимания в transformers.
        let valid = frames - 1
        let embeds = valid % factor == 0 ? valid / factor : (frames + factor - 1) / factor
        guard embeds > 0 else { return [] }
        var cache = SpeakerCache(config: c, dim: dim)
        var out: [[Bool]] = []
        out.reserveCapacity(frames)
        let steps = (embeds + c.chunk - 1) / c.chunk
        for (n, s) in stride(from: 0, to: embeds, by: c.chunk).enumerated() {
            try Task.checkCancellation()
            let e = min(s + c.chunk, embeds)
            let upto = min(e + c.right_context, embeds)
            let chunk = try embedFrames(pcm, from: s, count: upto - s, valid: valid)
            let cached = cache.cached()
            let x = cached + chunk
            let logits = try core.run([("embeds", Tensor(x, [1, x.count / dim, dim]))], outputs: ["logits"])[0].floats
            cache.update(x, logits: logits, silence: silence, chunkFrames: e - s)
            let first = (cached.count / dim) * factor, last = first + (e - s) * factor
            for f in first..<last where out.count < valid {
                out.append((0..<c.speakers).map { sigmoid(logits[f * c.speakers + $0]) > 0.5 })
            }
            progress?(n + 1, steps)
        }
        while out.count < frames { out.append([Bool](repeating: false, count: c.speakers)) }
        if out.count > frames { out.removeLast(out.count - frames) }
        return out
    }

    func sigmoid(_ x: Float) -> Float { 1 / (1 + exp(-x)) }

    /// Кадры encoder [from, from + count): признаки восьми кадров склеиваются; за концом записи - нули.
    func embedFrames(_ pcm: [Float], from: Int, count: Int, valid: Int) throws -> [Float] {
        let factor = config.subsampling, bins = config.features
        let start = from * factor, n = count * factor
        var feats = mel(pcm, from: start, count: n, valid: valid)
        if feats.count < n * bins { feats += [Float](repeating: 0, count: n * bins - feats.count) }
        return try embed.run([("features", Tensor(feats, [1, n, bins]))], outputs: ["embeds"])[0].floats
    }
}

/// Кэш голосов (Arrival-Order Speaker Cache) и очередь последних кадров, как Nemotron3DiarizationSpeakerCache.
struct SpeakerCache {
    let c: Diarizer.Config
    let dim: Int
    let speakers: Int
    var embeds: [Float] = []
    var probs: [Float] = []
    var fifo: [Float] = []
    var compressed = false
    let minPositive: Int
    let strong: Int
    let weak: Int

    init(config: Diarizer.Config, dim: Int) {
        c = config
        self.dim = dim
        speakers = config.speakers
        let budget = config.cache / config.speakers - config.silence_frames
        minPositive = Int((Double(budget) * config.min_positive_rate).rounded(.down))
        strong = Int((Double(budget) * config.strong_boost_rate).rounded(.down))
        weak = Int((Double(budget) * config.weak_boost_rate).rounded(.down))
    }

    var cacheFrames: Int { embeds.count / dim }
    var fifoFrames: Int { fifo.count / dim }

    func cached() -> [Float] { embeds + fifo }

    /// Кусок прослушан: его кадры встают в очередь, а при переполнении самые старые уходят в кэш.
    mutating func update(_ x: [Float], logits: [Float], silence: [Float], chunkFrames: Int) {
        let factor = c.subsampling
        let total = x.count / dim
        // Вероятности голосов по кадрам encoder: среднее восьми кадров 10 мс.
        var p = [Float](repeating: 0, count: total * speakers)
        for t in 0..<total {
            for s in 0..<speakers {
                var sum: Float = 0
                for k in 0..<factor { sum += 1 / (1 + exp(-logits[(t * factor + k) * speakers + s])) }
                p[t * speakers + s] = sum / Float(factor)
            }
        }
        let nCache = cacheFrames, nFifo = fifoFrames
        let chunkStart = nCache + nFifo
        var queue = fifo + Array(x[(chunkStart * dim)..<((chunkStart + chunkFrames) * dim)])
        let queued = queue.count / dim
        let popped = queued <= c.fifo ? 0 : min(max(c.update_period, queued - c.fifo), queued)
        if popped > 0 {
            let queueProbs = Array(p[(nCache * speakers)..<((nCache + queued) * speakers)])
            // Несжатый кэш хранит обычные кадры, их вероятности этот шаг уточнил; сжатый - не по порядку,
            // и верны только вероятности, сохранённые вместе с кадрами.
            let stored = compressed ? probs : Array(p[0..<(nCache * speakers)])
            var cacheEmbeds = embeds + Array(queue[0..<(popped * dim)])
            var cacheProbs = stored + Array(queueProbs[0..<(popped * speakers)])
            queue.removeFirst(popped * dim)
            if cacheEmbeds.count / dim > c.cache {
                (cacheEmbeds, cacheProbs) = compress(cacheEmbeds, cacheProbs, silence: silence)
                compressed = true
            }
            embeds = cacheEmbeds
            probs = cacheProbs
        }
        fifo = queue
    }

    /// Оценки кадров для отбора в кэш: насколько кадр уверенно принадлежит одному голосу.
    func scores(_ probs: [Float], frames: Int) -> [Float] {
        let th = c.score_threshold
        var out = [Float](repeating: 0, count: frames * speakers)
        for t in 0..<frames {
            var sumComp: Float = 0
            for s in 0..<speakers { sumComp += log(max(1 - probs[t * speakers + s], th)) }
            for s in 0..<speakers {
                let pr = probs[t * speakers + s]
                out[t * speakers + s] = log(max(pr, th)) - log(max(1 - pr, th)) + sumComp - log(Float(0.5))
            }
        }
        for s in 0..<speakers {
            var positive = 0
            for t in 0..<frames where probs[t * speakers + s] > 0.5 && out[t * speakers + s] > 0 { positive += 1 }
            let enough = positive >= minPositive
            for t in 0..<frames {
                let i = t * speakers + s
                let speech = probs[i] > 0.5
                if !speech || (enough && !(out[i] > 0)) { out[i] = -.infinity }
            }
        }
        return out
    }

    /// Оставляет c.cache самых важных кадров, по голосам и в исходном порядке внутри голоса; по silence_frames
    /// мест на голос занимает выученный кадр тишины.
    func compress(_ embeds: [Float], _ probs: [Float], silence: [Float]) -> ([Float], [Float]) {
        let frames = probs.count / speakers
        var sc = scores(probs, frames: frames)
        for t in c.cache..<frames {
            for s in 0..<speakers { sc[t * speakers + s] += c.latest_boost }
        }
        boost(&sc, frames: frames, count: strong, by: -2 * log(Float(0.5)))
        boost(&sc, frames: frames, count: weak, by: -log(Float(0.5)))
        let scored = frames + c.silence_frames
        // Плоский список "голос, кадр": кадры тишины в конце каждого голоса с бесконечной оценкой.
        var flat: [(score: Float, index: Int)] = []
        flat.reserveCapacity(scored * speakers)
        for s in 0..<speakers {
            for t in 0..<scored {
                flat.append((t < frames ? sc[t * speakers + s] : .infinity, s * scored + t))
            }
        }
        let sentinel = scored * speakers
        let top = Self.topK(flat, c.cache).map { $0.score == -.infinity ? sentinel : $0.index }.sorted()
        var outEmbeds: [Float] = [], outProbs: [Float] = []
        outEmbeds.reserveCapacity(c.cache * dim)
        for i in top {
            let t = i == sentinel ? frames : min(i % scored, frames)
            if t == frames {
                outEmbeds += silence
                outProbs += [Float](repeating: 0, count: speakers)
            } else {
                outEmbeds += embeds[(t * dim)..<((t + 1) * dim)]
                outProbs += probs[(t * speakers)..<((t + 1) * speakers)]
            }
        }
        return (outEmbeds, outProbs)
    }

    /// Бонус count лучшим кадрам каждого голоса.
    func boost(_ sc: inout [Float], frames: Int, count: Int, by value: Float) {
        for s in 0..<speakers {
            let column = (0..<frames).map { (sc[$0 * speakers + s], $0) }
            for (_, t) in Self.topK(column, count) { sc[t * speakers + s] += value }
        }
    }

    /// k наибольших; при равенстве - с меньшим номером.
    static func topK(_ items: [(score: Float, index: Int)], _ k: Int) -> [(score: Float, index: Int)] {
        Array(items.sorted { $0.score > $1.score || ($0.score == $1.score && $0.index < $1.index) }.prefix(k))
    }
}

/// Лог-мел признаки как NemotronAsrStreamingFeatureExtractor: предыскажение, окно Ханна (симметричное) в центре
/// кадра, нули за краями записи, мощность, мел-фильтры Slaney (librosa), log(x + 2^-24); последний кадр пуст.
struct NemoMel: Sendable {
    let nFFT: Int
    let win: Int
    let hop: Int
    let bins: Int
    let preemphasis: Double
    let window: [Double]
    let bank: FilterBank
    let fft: RealFFT

    init(rate: Int, nFFT: Int, win: Int, hop: Int, bins: Int, preemphasis: Double) {
        self.nFFT = nFFT
        self.win = win
        self.hop = hop
        self.bins = bins
        self.preemphasis = preemphasis
        var w = [Double](repeating: 0, count: nFFT)
        let left = (nFFT - win) / 2
        for n in 0..<win { w[left + n] = 0.5 - 0.5 * cos(2 * Double.pi * Double(n) / Double(win - 1)) }
        window = w
        bank = FilterBank(Self.slaney(rate: Double(rate), nFFT: nFFT, bins: bins))
        fft = RealFFT(nFFT)
    }

    static func hzToMel(_ f: Double) -> Double {
        let sp = 200.0 / 3, minLogHz = 1000.0, minLogMel = minLogHz / sp, step = log(6.4) / 27
        return f >= minLogHz ? minLogMel + log(f / minLogHz) / step : f / sp
    }

    static func melToHz(_ m: Double) -> Double {
        let sp = 200.0 / 3, minLogHz = 1000.0, minLogMel = minLogHz / sp, step = log(6.4) / 27
        return m >= minLogMel ? minLogHz * exp(step * (m - minLogMel)) : sp * m
    }

    /// librosa.filters.mel(norm="slaney", htk=False) с fmin 0 и fmax = половина частоты; веса во float32, как там.
    static func slaney(rate: Double, nFFT: Int, bins: Int) -> [[Double]] {
        let freqs = (0...(nFFT / 2)).map { Double($0) * rate / Double(nFFT) }
        let lo = hzToMel(0), hi = hzToMel(rate / 2)
        let pts = (0..<(bins + 2)).map { i -> Double in
            i == bins + 1 ? melToHz(hi) : melToHz(lo + Double(i) * (hi - lo) / Double(bins + 1))
        }
        return (0..<bins).map { m in
            let enorm = 2 / (pts[m + 2] - pts[m])
            return freqs.map { f in
                let lower = (f - pts[m]) / (pts[m + 1] - pts[m])
                let upper = (pts[m + 2] - f) / (pts[m + 2] - pts[m + 1])
                return Double(Float(Double(Float(max(0, min(lower, upper)))) * enorm))
            }
        }
    }

    /// Кадры [from, from + count) построчно: [кадр][мел]. Кадры от valid и дальше - нули.
    func callAsFunction(_ pcm: [Float], from: Int, count: Int, valid: Int) -> [Float] {
        let n = pcm.count
        let total = n / hop + 1
        let upto = min(from + count, total)
        guard upto > from else { return [] }
        var out = [Float](repeating: 0, count: (upto - from) * bins)
        var frame = [Double](repeating: 0, count: nFFT)
        var power = [Double](repeating: 0, count: nFFT / 2 + 1)
        let guardValue = 1.0 / Double(1 << 24)
        func emphasized(_ i: Int) -> Double {
            guard i >= 0, i < n else { return 0 }
            return i == 0 ? Double(pcm[0]) : Double(pcm[i]) - preemphasis * Double(pcm[i - 1])
        }
        for t in from..<upto where t < valid {
            let start = t * hop - nFFT / 2
            for j in 0..<nFFT { frame[j] = window[j] == 0 ? 0 : emphasized(start + j) * window[j] }
            fft.power(frame, into: &power)
            let row = (t - from) * bins
            for m in 0..<bins { out[row + m] = Float(log(bank.apply(m, power) + guardValue)) }
        }
        return out
    }
}
