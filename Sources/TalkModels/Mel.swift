import Foundation

/// Лог-мел признаки звука ровно как у torchaudio MelSpectrogram (окно Ханна, мощность, шкала HTK, без нормировки)
/// с логарифмом GigaAM: модели обучены на них, любое расхождение меняет распознанный текст.
public struct Mel: Sendable {
    public let features: Int
    let nFFT: Int
    let win: Int
    let hop: Int
    let center: Bool
    let window: [Double]
    let bank: FilterBank
    let fft: RealFFT

    public init(sampleRate: Int, features: Int, nFFT: Int, win: Int, hop: Int, center: Bool) {
        self.features = features
        self.nFFT = nFFT
        self.win = win
        self.hop = hop
        self.center = center
        // torch.hann_window(win, periodic=True), дополненное нулями до nFFT по центру, как в torch.stft.
        var w = [Double](repeating: 0, count: nFFT)
        let left = (nFFT - win) / 2
        for n in 0..<win { w[left + n] = 0.5 - 0.5 * cos(2 * Double.pi * Double(n) / Double(win)) }
        window = w
        bank = FilterBank(Self.filterbank(nFreqs: nFFT / 2 + 1, nMels: features, sampleRate: sampleRate))
        fft = RealFFT(nFFT)
    }

    static func hzToMel(_ f: Double) -> Double { 2595 * log10(1 + f / 700) }
    static func melToHz(_ m: Double) -> Double { 700 * (pow(10, m / 2595) - 1) }

    /// melscale_fbanks(norm=None, mel_scale="htk") с f_min 0 и f_max = половина частоты дискретизации: [мел][частота].
    static func filterbank(nFreqs: Int, nMels: Int, sampleRate: Int) -> [[Double]] {
        let fMax = Double(sampleRate / 2)
        let freqs = (0..<nFreqs).map { fMax * Double($0) / Double(nFreqs - 1) }
        let mMax = hzToMel(fMax)
        let pts = (0..<(nMels + 2)).map { melToHz(mMax * Double($0) / Double(nMels + 1)) }
        return (0..<nMels).map { m in
            freqs.map { f in
                let down = (f - pts[m]) / (pts[m + 1] - pts[m])
                let up = (pts[m + 2] - f) / (pts[m + 2] - pts[m + 1])
                return max(0, min(down, up))
            }
        }
    }

    /// Число кадров для звука из n отсчётов.
    public func frames(_ n: Int) -> Int {
        center ? n / hop + 1 : max(0, (n - nFFT) / hop + 1)
    }

    /// Признаки [мел][кадр] построчно: features x frames.
    public func callAsFunction(_ pcm: [Float]) -> (values: [Float], frames: Int) {
        var x = pcm.map(Double.init)
        if center {
            // torch.stft(center=True) дополняет отражением на nFFT/2 с каждой стороны.
            let p = nFFT / 2
            guard x.count > p else { return ([], 0) }
            let head = (1...p).map { x[$0] }.reversed()
            let tail = (1...p).map { x[x.count - 1 - $0] }
            x = Array(head) + x + tail
        }
        let t = frames(pcm.count)
        guard t > 0 else { return ([], 0) }
        let bins = nFFT / 2 + 1
        var out = [Float](repeating: 0, count: features * t)
        var frame = [Double](repeating: 0, count: nFFT)
        var power = [Double](repeating: 0, count: bins)
        for f in 0..<t {
            let start = f * hop
            for n in 0..<nFFT { frame[n] = x[start + n] * window[n] }
            fft.power(frame, into: &power)
            for m in 0..<features {
                out[m * t + f] = Float(log(min(max(bank.apply(m, power), 1e-9), 1e9)))
            }
        }
        return (out, t)
    }
}

/// Треугольные фильтры по частотам: у каждого хранится только отрезок ненулевых весов.
struct FilterBank: Sendable {
    let starts: [Int]
    let weights: [[Double]]

    /// rows - [фильтр][частота].
    init(_ rows: [[Double]]) {
        var starts: [Int] = [], weights: [[Double]] = []
        for row in rows {
            let first = row.firstIndex { $0 != 0 } ?? 0
            let last = row.lastIndex { $0 != 0 } ?? -1
            starts.append(first)
            weights.append(last >= first ? Array(row[first...last]) : [])
        }
        self.starts = starts
        self.weights = weights
    }

    var count: Int { starts.count }

    func apply(_ m: Int, _ power: [Double]) -> Double {
        var s = 0.0
        let w = weights[m], start = starts[m]
        for i in w.indices { s += w[i] * power[start + i] }
        return s
    }
}

/// Быстрое преобразование Фурье вещественного сигнала длины n = f * 2^k: f преобразований длины 2^k по
/// прореженным отсчётам, затем сборка. Для n = 320 (GigaAM) это 5 x 64.
struct RealFFT: Sendable {
    let n: Int
    let f: Int
    let m: Int
    let cosN: [Double]
    let sinN: [Double]
    let cosM: [Double]
    let sinM: [Double]
    let rev: [Int]

    init(_ n: Int) {
        self.n = n
        var m = 1
        while n % (m * 2) == 0 { m *= 2 }
        self.m = m
        f = n / m
        cosN = (0..<n).map { cos(-2 * Double.pi * Double($0) / Double(n)) }
        sinN = (0..<n).map { sin(-2 * Double.pi * Double($0) / Double(n)) }
        cosM = (0..<m).map { cos(-2 * Double.pi * Double($0) / Double(m)) }
        sinM = (0..<m).map { sin(-2 * Double.pi * Double($0) / Double(m)) }
        var bits = 0
        while (1 << bits) < m { bits += 1 }
        rev = (0..<m).map { i in
            var r = 0
            for b in 0..<bits where i & (1 << b) != 0 { r |= 1 << (bits - 1 - b) }
            return r
        }
    }

    /// Квадрат модуля для частот 0...n/2.
    func power(_ x: [Double], into out: inout [Double]) {
        // Y_r = FFT_m(x[r], x[r + f], x[r + 2f], ...)
        var re = [[Double]](repeating: [Double](repeating: 0, count: m), count: f)
        var im = re
        for r in 0..<f {
            for i in 0..<m { re[r][rev[i]] = x[r + f * i] }
            var size = 2
            while size <= m {
                let half = size / 2, step = m / size
                var start = 0
                while start < m {
                    for j in 0..<half {
                        let wr = cosM[j * step], wi = sinM[j * step]
                        let a = start + j, b = a + half
                        let tr = re[r][b] * wr - im[r][b] * wi
                        let ti = re[r][b] * wi + im[r][b] * wr
                        re[r][b] = re[r][a] - tr
                        im[r][b] = im[r][a] - ti
                        re[r][a] += tr
                        im[r][a] += ti
                    }
                    start += size
                }
                size *= 2
            }
        }
        // X[k] = sum_r W_n^(r k) * Y_r[k mod m]
        for k in 0...(n / 2) {
            var sr = 0.0, si = 0.0
            for r in 0..<f {
                let w = (r * k) % n
                let yr = re[r][k % m], yi = im[r][k % m]
                sr += yr * cosN[w] - yi * sinN[w]
                si += yr * sinN[w] + yi * cosN[w]
            }
            out[k] = sr * sr + si * si
        }
    }
}
