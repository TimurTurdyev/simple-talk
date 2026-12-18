import Foundation

/// Эхо собеседника в микрофоне (созвон без наушников): путь звука колонка -> комната -> микрофон оценивается по всей
/// записи сразу, а не подстраивается на ходу. Своя речь с дорожкой собеседника не связана и при усреднении уходит,
/// поэтому разговор вдвоём фильтр не сбивает. Эхо собеседника, пропущенное через найденный путь, вычитается из микрофона.
/// Путь считается кусками по полминуты: человек мог передвинуть ноутбук или поменять громкость.
public enum EchoCancel {
    /// Окно оценки - 1 с: длиннее хвоста комнаты.
    static let frame = 16384
    /// Микрофон может обгонять дорожку собеседника на десятки миллисекунд (буферы разных устройств).
    static let lead = 1600
    /// Хвост комнаты, который ещё вычитается.
    static let tail = 8000
    static let chunk = 30 * Int(Cutting.rate)

    /// Микрофон без эха собеседника; nil - эха нет (наушники, запись телефона), дорожка остаётся как есть.
    public static func clean(mic: [Float], far: [Float]) -> [Float]? {
        let n = min(mic.count, far.count)
        guard n > frame else { return nil }
        var echo = [Float](repeating: 0, count: n)
        // Куски внахлёст наполовину, с треугольными весами: путь от куска к куску меняется плавно.
        let hop = chunk / 2
        var weight = [Float](repeating: 0, count: n)
        var start = 0
        while true {
            let end = min(n, start + chunk)
            let lo = max(0, start - hop / 2), hi = min(n, end + hop / 2)
            if let h = path(mic: mic[lo..<hi], far: far[lo..<hi]) {
                let part = convolve(far, h, from: start, to: end)
                for i in start..<end {
                    let w = tri(i, start, end, n)
                    echo[i] += part[i - start] * w
                    weight[i] += w
                }
            } else {
                for i in start..<end { weight[i] += tri(i, start, end, n) }
            }
            if end == n { break }
            start += hop
        }
        var micEnergy = 0.0, echoEnergy = 0.0
        for i in 0..<n {
            if weight[i] > 0 { echo[i] /= weight[i] }
            micEnergy += Double(mic[i] * mic[i])
            echoEnergy += Double(echo[i] * echo[i])
        }
        // Найденное "эхо" - шум оценки, а не звук из колонок: не трогаем дорожку.
        guard micEnergy > 0, echoEnergy / micEnergy > 0.01 else { return nil }
        var out = Array(mic[0..<n])
        for i in 0..<n { out[i] -= echo[i] }
        suppress(&out, echo: echo)
        return out
    }

    /// Остаток эха после вычитания (искажения колонки, неточность пути) распознавание слышит как бессмыслицу.
    /// В частотах, где после вычитания осталось не больше ожидаемого остатка, звук глушится; своя речь проходит.
    static let window = 512
    static let residual: Float = 0.5
    static let floorGain: Float = 0.05

    /// На месте: отсчёты [at, at + hop) готовы после окна at, следующее окно их уже не читает - отдельный массив
    /// длиной в запись не нужен (на часовом созвоне это сотни мегабайт).
    static func suppress(_ e: inout [Float], echo y: [Float]) {
        let n = e.count, hop = window / 2
        let fft = FFT(window)
        // Корень из окна Ханна при анализе и сборке: наложение наполовину собирает звук без потерь.
        let w = (0..<window).map { Float(sin(Double.pi * (Double($0) + 0.5) / Double(window))) }
        var last = [Float](repeating: 1, count: window)
        var carry = [Float](repeating: 0, count: hop)
        var er = [Float](repeating: 0, count: window), ei = er, yr = er, yi = er
        var at = 0
        while at < n {
            for i in 0..<window {
                let j = at + i
                er[i] = j < n ? e[j] * w[i] : 0
                yr[i] = j < n ? y[j] * w[i] : 0
                ei[i] = 0
                yi[i] = 0
            }
            fft.forward(&er, &ei)
            fft.forward(&yr, &yi)
            for k in 0..<window {
                let pe = er[k] * er[k] + ei[k] * ei[k], py = yr[k] * yr[k] + yi[k] * yi[k]
                var g = max(floorGain, 1 - residual * py / (pe + 1e-12))
                // Отпускать плавно: без этого остаются "булькающие" обрывки.
                g = max(g, last[k] * 0.6)
                last[k] = g
                er[k] *= g
                ei[k] *= g
            }
            fft.inverse(&er, &ei)
            for i in 0..<hop where at + i < n { e[at + i] = carry[i] + er[i] * w[i] }
            for i in 0..<hop { carry[i] = er[hop + i] * w[hop + i] }
            at += hop
        }
    }

    /// Треугольный вес места i в куске; у краёв записи - полный.
    static func tri(_ i: Int, _ start: Int, _ end: Int, _ n: Int) -> Float {
        let mid = Double(start + end) / 2, half = Double(end - start) / 2
        let w = 1 - abs(Double(i) - mid) / half
        if (start == 0 && Double(i) < mid) || (end == n && Double(i) > mid) { return 1 }
        return Float(max(w, 0.001))
    }

    /// Импульсная характеристика пути от собеседника к микрофону: отсчёты от -lead до tail.
    /// nil - в куске почти нет голоса собеседника.
    static func path(mic: ArraySlice<Float>, far: ArraySlice<Float>) -> [Float]? {
        let n = min(mic.count, far.count)
        guard n >= frame else { return nil }
        let fft = FFT(frame)
        let window = (0..<frame).map { Float(0.5 - 0.5 * cos(2 * Double.pi * Double($0) / Double(frame))) }
        var spectra: [(xr: [Float], xi: [Float], dr: [Float], di: [Float])] = []
        let m0 = mic.startIndex, f0 = far.startIndex
        var at = 0
        while at + frame <= n {
            var xr = [Float](repeating: 0, count: frame), xi = xr, dr = xr, di = xr
            for i in 0..<frame {
                xr[i] = far[f0 + at + i] * window[i]
                dr[i] = mic[m0 + at + i] * window[i]
            }
            fft.forward(&xr, &xi)
            fft.forward(&dr, &di)
            spectra.append((xr, xi, dr, di))
            at += frame / 2
        }
        guard let (hr, hi) = estimate(spectra) else { return nil }
        return response(fft, hr, hi)
    }

    /// Оценка пути в частотах: сумма D * conj(X) на сумму |X|^2.
    static func estimate(_ spectra: [(xr: [Float], xi: [Float], dr: [Float], di: [Float])]) -> ([Float], [Float])? {
        var sxx = [Double](repeating: 0, count: frame)
        var sdxRe = sxx, sdxIm = sxx
        for s in spectra {
            for k in 0..<frame {
                let a = Double(s.xr[k]), b = Double(s.xi[k]), c = Double(s.dr[k]), d = Double(s.di[k])
                sxx[k] += a * a + b * b
                sdxRe[k] += c * a + d * b
                sdxIm[k] += d * a - c * b
            }
        }
        let total = sxx.reduce(0, +)
        guard total > 1e-9 else { return nil }
        // Где у собеседника нет звука (узкая полоса телефона), делить не на что: там путь не оценивается.
        let floor = 1e-3 * total / Double(frame)
        var hr = [Float](repeating: 0, count: frame), hi = hr
        for k in 0..<frame {
            let p = sxx[k] + floor
            hr[k] = Float(sdxRe[k] / p)
            hi[k] = Float(sdxIm[k] / p)
        }
        return (hr, hi)
    }

    /// Характеристика из спектра: отрицательные задержки - в конце круговой, края сглажены, чтобы не звенело.
    static func response(_ fft: FFT, _ re: [Float], _ im: [Float]) -> [Float] {
        var hr = re, hi = im
        fft.inverse(&hr, &hi)
        var h = [Float](repeating: 0, count: lead + tail)
        for j in 0..<(lead + tail) {
            let lag = j - lead
            let edge = min(j, lead + tail - 1 - j)
            let taper: Float = edge < 160 ? Float(edge) / 160 : 1
            h[j] = hr[lag >= 0 ? lag : frame + lag] * taper
        }
        return h
    }

    /// Эхо собеседника на отрезке [from, to): свёртка дорожки с характеристикой, где h[lead] - нулевая задержка.
    static func convolve(_ far: [Float], _ h: [Float], from: Int, to: Int) -> [Float] {
        let size = FFT.size(atLeast: (to - from) + h.count)
        let fft = FFT(size)
        var hr = [Float](repeating: 0, count: size), hi = hr
        for j in 0..<h.count { hr[j] = h[j] }
        fft.forward(&hr, &hi)
        // Вход начинается за tail отсчётов до отрезка (хвост) и кончается через lead после (опережение микрофона).
        let base = from - tail
        var xr = [Float](repeating: 0, count: size), xi = xr
        for i in 0..<(to - from + tail + lead) {
            let src = base + i
            if src >= 0 && src < far.count { xr[i] = far[src] }
        }
        fft.forward(&xr, &xi)
        for k in 0..<size {
            let a = xr[k], b = xi[k], c = hr[k], d = hi[k]
            xr[k] = a * c - b * d
            xi[k] = a * d + b * c
        }
        fft.inverse(&xr, &xi)
        // Отсчёт t отрезка - на месте (t - from) + tail + lead свёртки: h[lead] - нулевая задержка.
        return (0..<(to - from)).map { xr[$0 + tail + lead] }
    }
}

/// Быстрое преобразование Фурье по основанию 2 для действительной и мнимой частей отдельно.
struct FFT: Sendable {
    let n: Int
    let cosT: [Float]
    let sinT: [Float]
    let rev: [Int]

    static func size(atLeast n: Int) -> Int {
        var s = 1
        while s < n { s <<= 1 }
        return s
    }

    init(_ n: Int) {
        self.n = n
        cosT = (0..<(n / 2)).map { Float(cos(-2 * Double.pi * Double($0) / Double(n))) }
        sinT = (0..<(n / 2)).map { Float(sin(-2 * Double.pi * Double($0) / Double(n))) }
        var bits = 0
        while (1 << bits) < n { bits += 1 }
        rev = (0..<n).map { i in
            var r = 0
            for b in 0..<bits where i & (1 << b) != 0 { r |= 1 << (bits - 1 - b) }
            return r
        }
    }

    func forward(_ re: inout [Float], _ im: inout [Float]) { run(&re, &im, sign: 1) }

    func inverse(_ re: inout [Float], _ im: inout [Float]) {
        run(&re, &im, sign: -1)
        let s = 1 / Float(n)
        for i in 0..<n {
            re[i] *= s
            im[i] *= s
        }
    }

    private func run(_ re: inout [Float], _ im: inout [Float], sign: Float) {
        re.withUnsafeMutableBufferPointer { r in
            im.withUnsafeMutableBufferPointer { m in
                for i in 0..<n where i < rev[i] {
                    r.swapAt(i, rev[i])
                    m.swapAt(i, rev[i])
                }
                var size = 2
                while size <= n {
                    let half = size / 2, step = n / size
                    var start = 0
                    while start < n {
                        var k = 0
                        for j in start..<(start + half) {
                            let wr = cosT[k], wi = sign * sinT[k]
                            let tr = r[j + half] * wr - m[j + half] * wi
                            let ti = r[j + half] * wi + m[j + half] * wr
                            r[j + half] = r[j] - tr
                            m[j + half] = m[j] - ti
                            r[j] += tr
                            m[j] += ti
                            k += step
                        }
                        start += size
                    }
                    size <<= 1
                }
            }
        }
    }
}
