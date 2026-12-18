import Foundation

/// Отпечаток голоса 3D-Speaker ERes2Net (ONNX): вектор 512, близкие голоса - близкие векторы.
public final class Voiceprint: @unchecked Sendable {
    let session: Session
    let fbank = KaldiFbank()

    public init(model: URL) throws {
        session = try Session(model)
    }

    /// Отпечаток куска звука, длина вектора 1.
    public func callAsFunction(_ wav: ArraySlice<Float>) throws -> [Float] {
        // Признаки как у sherpa-onnx, с которой модель выгружена: иначе отпечатки расходятся (косинус 0.88).
        var (feats, frames) = fbank(wav)
        guard frames > 0 else { return [] }
        let bins = fbank.bins
        for b in 0..<bins {
            var mean = 0.0
            for f in 0..<frames { mean += Double(feats[f * bins + b]) }
            let m = Float(mean / Double(frames))
            for f in 0..<frames { feats[f * bins + b] -= m }
        }
        let emb = try session.run([("x", Tensor(feats, [1, frames, bins]))], outputs: [session.outputNames[0]])[0].floats
        let norm = emb.reduce(0) { $0 + Double($1) * Double($1) }.squareRoot() + 1e-9
        return emb.map { Float(Double($0) / norm) }
    }

    /// Метка голоса -> отпечаток по самым длинным его кускам (до 90 с речи), взвешенный по длине.
    /// Кусок короче 1.5 с не берётся: в нём слишком мало голоса.
    public func voices(_ pieces: [(speaker: String, own: ArraySlice<Float>)]) throws -> [String: [Float]] {
        var by: [String: [ArraySlice<Float>]] = [:]
        var order: [String] = []
        for p in pieces where !p.speaker.isEmpty {
            if by[p.speaker] == nil { order.append(p.speaker) }
            by[p.speaker, default: []].append(p.own)
        }
        var out: [String: [Float]] = [:]
        let rate = Cutting.rate
        for who in order {
            let longest = Cutting.stableSorted(by[who]!) { $0.count > $1.count }
            var acc: [Double] = [], total = 0
            for own in longest {
                let n = own.count
                if Double(n) < 1.5 * Double(rate) { break }
                let p = try self(own)
                if acc.isEmpty { acc = [Double](repeating: 0, count: p.count) }
                for i in p.indices { acc[i] += Double(p[i]) * Double(n) }
                total += n
                if total >= 90 * rate { break }
            }
            guard total > 0 else { continue }
            let norm = acc.reduce(0) { $0 + $1 * $1 }.squareRoot()
            out[who] = acc.map { Float(rounded($0 / norm, 5)) }
        }
        return out
    }
}

/// Признаки fbank как torchaudio.compliance.kaldi.fbank(num_mel_bins=80, dither=0, high_freq=-400, snip_edges=False):
/// кадр 25 мс через 10 мс, окно Povey, предыскажение 0.97, вычитание среднего кадра, мощность, лог мел-фильтров.
struct KaldiFbank: Sendable {
    let bins = 80
    let shift = 160
    let size = 400
    let padded = 512
    let window: [Double]
    /// Частот padded/2: последняя, найквист, в фильтры не входит.
    let bank: FilterBank
    let fft = RealFFT(512)

    init(rate: Double = 16000, lowFreq: Double = 20, highFreq: Double = -400) {
        let size = 400, padded = 512, bins = 80
        window = (0..<size).map { pow(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(size - 1)), 0.85) }
        func mel(_ f: Double) -> Double { 1127 * log(1 + f / 700) }
        let high = highFreq <= 0 ? highFreq + rate / 2 : highFreq
        let width = rate / Double(padded)
        let lo = mel(lowFreq), delta = (mel(high) - lo) / Double(bins + 1)
        bank = FilterBank((0..<bins).map { b in
            let left = lo + Double(b) * delta, center = lo + Double(b + 1) * delta, right = lo + Double(b + 2) * delta
            return (0..<(padded / 2)).map { k in
                let m = mel(width * Double(k))
                return max(0, min((m - left) / (center - left), (right - m) / (right - center)))
            }
        })
    }

    /// Признаки [кадр][мел] построчно и число кадров.
    func callAsFunction(_ wav: ArraySlice<Float>) -> ([Float], Int) {
        let x = Array(wav)
        let n = x.count
        let frames = (n + shift / 2) / shift
        guard n > 0, frames > 0 else { return ([], 0) }
        // Края отражаются с повтором крайнего отсчёта: [2, 1, 0, 0, 1, 2].
        let pad = size / 2 - shift / 2
        func sample(_ i: Int) -> Double {
            var i = i
            if i < 0 { i = -i - 1 }
            if i >= n { i = 2 * n - 1 - i }
            return Double(x[max(0, min(n - 1, i))])
        }
        var out = [Float](repeating: 0, count: frames * bins)
        var frame = [Double](repeating: 0, count: padded)
        var power = [Double](repeating: 0, count: padded / 2 + 1)
        let eps = Double(Float.ulpOfOne)
        for f in 0..<frames {
            let start = f * shift - pad
            var mean = 0.0
            for j in 0..<size {
                frame[j] = sample(start + j)
                mean += frame[j]
            }
            mean /= Double(size)
            for j in 0..<size { frame[j] -= mean }
            for j in stride(from: size - 1, to: 0, by: -1) { frame[j] -= 0.97 * frame[j - 1] }
            frame[0] -= 0.97 * frame[0]
            for j in 0..<size { frame[j] *= window[j] }
            for j in size..<padded { frame[j] = 0 }
            fft.power(frame, into: &power)
            for b in 0..<bins { out[f * bins + b] = Float(log(max(bank.apply(b, power), eps))) }
        }
        return (out, frames)
    }
}
