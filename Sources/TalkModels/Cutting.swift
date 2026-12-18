import Foundation

/// Кусок звука для распознавания: слушается [start, end), а слова берутся только начавшиеся в [from, to).
/// from и to есть там, где речь разрезана без паузы и соседние куски захватывают запас друг у друга.
public struct SpeechChunk: Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var from: Double?
    public var to: Double?

    public init(start: Double, end: Double, from: Double? = nil, to: Double? = nil) {
        self.start = start
        self.end = end
        self.from = from
        self.to = to
    }
}

/// Реплика разбивки по голосам: номер голоса по первому появлению, с 1.
public struct Turn: Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var voice: Int

    public init(start: Double, end: Double, voice: Int) {
        self.start = start
        self.end = end
        self.voice = voice
    }
}

/// Нарезка звука на куски и реплики - те же правила, что были в воркере (talk.py), с теми же числами:
/// по ним сделаны замеры качества.
public enum Cutting {
    public static let rate = 16000
    /// GigaAM берёт куски до 25 с, запас на поля VAD.
    public static let chunkMax = 22.0
    /// На пороге 0.5 Silero не слышит тихие фразы (-30...-37 dBFS), а на резе посреди речи модель теряет до 2 с у края.
    public static let vadThreshold: Float = 0.35
    public static let padBefore = 0.4, padAfter = 0.6
    public static let overlap = 2.0
    public static let phraseGap = 0.6, sentenceGap = 0.15

    public static var vadOptions: SileroVAD.Options {
        SileroVAD.Options(threshold: vadThreshold, maxSpeechS: chunkMax - 2 * overlap, minSilenceMs: 300, speechPadMs: 0)
    }

    /// Громкость для поиска речи: тихая фраза собеседника должна дойти до VAD. Модели слушают исходный звук.
    /// Огибающая по кадрам 32 мс с медленным спадом, усиление до -20 dBFS, не больше +20 дБ.
    public static func louder(_ wav: [Float]) -> [Float] {
        let n = 512
        let frames = wav.count / n
        guard frames > 0 else { return wav }
        let floor = Float(pow(10, -60.0 / 20))
        let decay = pow(10, -1 / (3.0 * Double(rate) / Double(n)))
        var gain = [Float](repeating: 1, count: frames)
        // Как в numpy: пока уровень не взят из кадра, он считается в double, потом - во float32.
        var level = pow(10, -60.0 / 20)
        var single = false
        wav.withUnsafeBufferPointer { w in
            for i in 0..<frames {
                var s = 0.0
                for j in (i * n)..<((i + 1) * n) { s += Double(w[j]) * Double(w[j]) }
                let rms = Float(s / Double(n)).squareRoot() + 1e-9
                let fallen = single ? Double(Float(level) * Float(decay)) : level * decay
                if fallen > Double(rms) {
                    level = fallen
                } else {
                    level = Double(rms)
                    single = true
                }
                // Цифровую тишину не поднимаем: в разделённом канале звонка она около -90 дБ, и усиление делало из шума речь.
                gain[i] = rms < floor ? 1 : min(max(0.1 / Float(level), 1), 10)
            }
        }
        var out = [Float](repeating: 0, count: wav.count)
        for i in 0..<wav.count {
            out[i] = min(max(wav[i] * gain[min(i / n, frames - 1)], -1), 1)
        }
        return out
    }

    /// Куски речи до chunkMax по кускам VAD (в секундах). Где речь режется без паузы, оба куска захватывают
    /// overlap за разрез, но оставляют только слова со своей стороны.
    public static func chunks(_ spans: [(start: Double, end: Double)], total: Double) -> [SpeechChunk] {
        var out: [SpeechChunk] = []
        var rawEnd: Double?
        for s in spans {
            let start = max(0, s.start - padBefore), end = min(total, s.end + padAfter)
            let gap = rawEnd.map { s.start - $0 }
            rawEnd = s.end
            if let gap, end - out[out.count - 1].start <= chunkMax, gap < 1 {
                // Соседние фразы склеиваются: модели лучше слышат с контекстом.
                out[out.count - 1].end = end
            } else if let gap, gap < 0.05 {
                let cut = s.start
                out[out.count - 1].end = min(total, cut + overlap)
                out[out.count - 1].to = cut
                out.append(SpeechChunk(start: max(0, cut - overlap), end: end, from: cut))
            } else if let gap, start < out[out.count - 1].end {
                // Поля соседних кусков налезли друг на друга: делим паузу посередине.
                let mid = s.start - gap / 2
                out[out.count - 1].end = mid
                out.append(SpeechChunk(start: mid, end: end))
            } else {
                out.append(SpeechChunk(start: start, end: end))
            }
        }
        return out
    }

    /// Куски разбивки без наложений: налезший кусок делит общее время пополам, поглощённый целиком выпадает;
    /// голоса перенумерованы по первому появлению.
    public static func ordered(_ spans: [Turn]) -> [Turn] {
        var out: [Turn] = []
        for s in stableSorted(spans, by: { $0.start < $1.start }) {
            var s = s
            if let last = out.last, s.start < last.end {
                if s.end <= last.end { continue }
                let mid = (s.start + last.end) / 2
                out[out.count - 1].end = mid
                s.start = mid
            }
            out.append(s)
        }
        var order: [Int: Int] = [:]
        for i in out.indices {
            if order[out[i].voice] == nil { order[out[i].voice] = order.count + 1 }
            out[i].voice = order[out[i].voice]!
        }
        return out
    }

    /// Стороны звонка в разных каналах. Телефон пишет так не всегда: часто оба канала одинаковые, а у диктофона
    /// два микрофона слышат одно и то же. Разделённые каналы почти не связаны (корреляция около 0.01).
    public static func separated(_ left: [Float], _ right: [Float]) -> Bool {
        var el = 0.0, er = 0.0, lr = 0.0
        var i = 0
        let n = min(left.count, right.count)
        while i < n {
            let l = Double(left[i]), r = Double(right[i])
            el += l * l
            er += r * r
            lr += l * r
            i += 4
        }
        guard el > 0, er > 0 else { return false }
        return abs(lr) / (el * er).squareRoot() < 0.15
    }

    /// Слово со временем от начала записи.
    public typealias Word = TimedWord

    /// Слова куска раздаются голосам разбивки: слово - тому, чья реплика больше всего с ним пересекается, вне реплик -
    /// ближайшей. Соседние слова одного голоса - один кусок; слова других моделей делятся по тем же границам.
    public static func bySpeaker(_ c: Recognized, models: [String], turns: [Turn]) -> [Recognized] {
        guard let pivot = c.words[models[0]], !pivot.isEmpty else { return [] }
        let voices = pivot.map { voice(c.offset + $0.start, c.offset + $0.end, turns) }
        var out: [Recognized] = []
        var lo = -Double.infinity
        var i = 0
        while i < pivot.count {
            var j = i
            while j + 1 < pivot.count, voices[j + 1] == voices[i] { j += 1 }
            let hi = j + 1 < pivot.count ? (pivot[j].end + pivot[j + 1].start) / 2 : Double.infinity
            var words: [String: [TimedWord]] = [:], hyps: [String: String] = [:]
            for m in models {
                let w = (c.words[m] ?? []).filter { lo <= $0.start && $0.start < hi }
                words[m] = w
                hyps[m] = w.map(\.text).joined(separator: " ")
            }
            out.append(Recognized(start: rounded(c.offset + pivot[i].start, 2), end: rounded(c.offset + pivot[j].end, 2),
                                  speaker: "голос \(voices[i])", hyps: hyps, words: words, offset: c.offset))
            lo = hi
            i = j + 1
        }
        return out
    }

    /// Края реплик по голосам - по разбивке, а не только по словам: речь, которую модели не разобрали, остаётся за тем,
    /// кто говорил. Не дальше widen от слов и не заходя на соседнюю реплику другого голоса.
    public static let widen = 2.0

    public static func widened(_ phrases: [Recognized], turns: [Turn]) -> [Recognized] {
        var out = phrases
        for i in out.indices where out[i].speaker.hasPrefix("голос ") {
            let c = out[i]
            let mine = turns.filter { "голос \($0.voice)" == c.speaker && $0.start < c.end + widen && $0.end > c.start - widen }
            guard let t = mine.max(by: { min($0.end, c.end) - max($0.start, c.start) < min($1.end, c.end) - max($1.start, c.start) }) else { continue }
            var start = min(c.start, max(t.start, c.start - widen))
            var end = max(c.end, min(t.end, c.end + widen))
            if let prev = out[..<i].last(where: { $0.speaker != c.speaker }) { start = max(start, min(c.start, prev.end)) }
            if let next = out[(i + 1)...].first(where: { $0.speaker != c.speaker }) { end = min(end, max(c.end, next.start)) }
            out[i].start = rounded(start, 2)
            out[i].end = rounded(end, 2)
        }
        return out
    }

    /// Чей голос в [start, end): больше всего пересечения, без пересечения - ближайшая реплика; разбивка никого не
    /// нашла - первый голос.
    static func voice(_ start: Double, _ end: Double, _ turns: [Turn]) -> Int {
        var best: Int?, most = 0.0
        for t in turns {
            let overlap = min(end, t.end) - max(start, t.start)
            if overlap > most {
                most = overlap
                best = t.voice
            }
        }
        if let best { return best }
        var near = 1, gap = Double.infinity
        for t in turns {
            let d = max(t.start - end, start - t.end)
            if d < gap {
                gap = d
                near = t.voice
            }
        }
        return near
    }

    /// Кусок слушается целиком ради контекста, а показывается по фразам: время реплики - по словам первой модели.
    /// Иначе в звонке реплики сторон встают не по порядку: кусок собеседника на 12 с целиком раньше ответа.
    /// Фраза кончается на паузе от phraseGap или на конце предложения с паузой от sentenceGap.
    public static func phrases(_ found: [Recognized], models: [String]) -> [Recognized] {
        var out: [Recognized] = []
        for c in found {
            guard let pivot = c.words[models[0]], !pivot.isEmpty, models.allSatisfy({ c.words[$0] != nil }) else {
                out.append(c)
                continue
            }
            var cuts: [Double] = []
            for (a, b) in zip(pivot, pivot.dropFirst()) {
                let gap = b.start - a.end
                if gap >= phraseGap || (gap >= sentenceGap && a.text.hasSuffix(anyOf: [".", "?", "!", "…"])) {
                    cuts.append((a.end + b.start) / 2)
                }
            }
            if cuts.isEmpty {
                out.append(c)
                continue
            }
            let bounds = [-Double.infinity] + cuts + [Double.infinity]
            for (lo, hi) in zip(bounds, bounds.dropFirst()) {
                let mine = pivot.filter { lo <= $0.start && $0.start < hi }
                guard let first = mine.first, let last = mine.last else { continue }
                var hyps: [String: String] = [:]
                for m in models {
                    hyps[m] = (c.words[m] ?? []).filter { lo <= $0.start && $0.start < hi }.map(\.text).joined(separator: " ")
                        .trimmingCharacters(in: .whitespaces)
                }
                out.append(Recognized(start: rounded(c.offset + first.start, 2), end: rounded(c.offset + last.end, 2),
                                      speaker: c.speaker, hyps: hyps))
            }
        }
        return stableSorted(out) { ($0.start, $0.end) < ($1.start, $1.end) }
    }

    /// Сортировка, сохраняющая порядок равных, как sorted в Python.
    static func stableSorted<T>(_ items: [T], by less: (T, T) -> Bool) -> [T] {
        items.enumerated().sorted { a, b in
            less(a.element, b.element) || (!less(b.element, a.element) && a.offset < b.offset)
        }.map(\.element)
    }
}

/// Распознанный кусок: время, чей голос, текст по каждой модели; слова - для деления на фразы.
public struct Recognized: Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var speaker: String
    public var hyps: [String: String]
    public var words: [String: [TimedWord]] = [:]
    /// Начало прослушанного звука: слова считаются от него.
    public var offset: Double = 0

    public init(start: Double, end: Double, speaker: String, hyps: [String: String] = [:], words: [String: [TimedWord]] = [:],
                offset: Double = 0) {
        self.start = start
        self.end = end
        self.speaker = speaker
        self.hyps = hyps
        self.words = words
        self.offset = offset
    }
}

/// round(x, n) из Python: по точному двоичному значению, половина - к чётному. printf округляет так же.
public func rounded(_ x: Double, _ digits: Int) -> Double {
    Double(String(format: "%.\(digits)f", x)) ?? x
}

extension String {
    func hasSuffix(anyOf suffixes: [String]) -> Bool {
        suffixes.contains { hasSuffix($0) }
    }
}
