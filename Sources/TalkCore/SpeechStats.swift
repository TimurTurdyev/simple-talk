import Foundation

/// Как вы говорите в разговоре: доля речи, темп, перебивания, монологи, слова-паразиты.
public struct SpeechStats: Codable, Equatable, Sendable {
    public var mySeconds: Double = 0
    public var otherSeconds: Double = 0
    public var myWords = 0
    /// Вы начали говорить, пока говорил собеседник.
    public var interrupted = 0
    /// Собеседник начал, пока говорили вы.
    public var interruptedBy = 0
    /// Самая длинная ваша реплика, секунд.
    public var longest: Double = 0
    public var fillers: [String: Int] = [:]

    public var share: Double? { mySeconds + otherSeconds > 0 ? mySeconds / (mySeconds + otherSeconds) : nil }
    public var wordsPerMinute: Double? { mySeconds > 10 ? Double(myWords) / (mySeconds / 60) : nil }
    public var fillersPer100: Double? { myWords >= 50 ? Double(fillers.values.reduce(0, +)) / Double(myWords) * 100 : nil }

    /// Слова, которыми заполняют паузы. Многословные ищутся по фразе, однословные - по слову целиком.
    static let fillerWords = ["э", "ээ", "эээ", "э-э", "м-м", "ну", "вот", "типа", "короче", "значит", "как бы", "в общем",
                              "это самое", "так сказать", "в принципе", "собственно"]

    /// Перекрытие меньше этого - стык реплик, а не перебивание.
    static let overlapMin = 0.4

    public static func of(_ segs: [Seg], isMe: (String) -> Bool) -> SpeechStats? {
        let spoken = segs.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty && !$0.speaker.isEmpty }
        guard spoken.contains(where: { isMe($0.speaker) }), spoken.contains(where: { !isMe($0.speaker) }) else { return nil }
        var s = SpeechStats()
        for seg in spoken {
            let len = max(0, seg.end - seg.start)
            if isMe(seg.speaker) {
                s.mySeconds += len
                let words = seg.text.lowercased().split(whereSeparator: { !$0.isLetter && $0 != "-" }).map(String.init)
                s.myWords += words.count
                count(words, into: &s.fillers)
            } else {
                s.otherSeconds += len
            }
        }
        for r in Format.replies(spoken) where isMe(r.speaker) { s.longest = max(s.longest, r.end - r.start) }
        // Перебил тот, кто начал, пока другой ещё говорил, и говорил вместе с ним хоть немного.
        // По началу реплик: дальше конца текущей можно не смотреть, иначе на долгом разговоре это n в квадрате.
        let byStart = spoken.sorted { $0.start < $1.start }
        for (i, a) in byStart.enumerated() {
            for b in byStart[(i + 1)...] {
                guard b.start < a.end - overlapMin else { break }
                if b.start > a.start && isMe(a.speaker) != isMe(b.speaker) {
                    if isMe(b.speaker) { s.interrupted += 1 } else { s.interruptedBy += 1 }
                }
            }
        }
        return s
    }

    static let singleFillers = Set(fillerWords.filter { !$0.contains(" ") })
    static let phraseFillers = fillerWords.filter { $0.contains(" ") }.map { $0.split(separator: " ").map(String.init) }

    private static func count(_ words: [String], into fillers: inout [String: Int]) {
        for (i, w) in words.enumerated() {
            if singleFillers.contains(w) { fillers[w, default: 0] += 1 }
            for f in phraseFillers where f[0] == w && i + f.count <= words.count && Array(words[i..<(i + f.count)]) == f {
                fillers[f.joined(separator: " "), default: 0] += 1
            }
        }
    }

    /// Сложение за несколько разговоров.
    public static func + (a: SpeechStats, b: SpeechStats) -> SpeechStats {
        var s = a
        s.mySeconds += b.mySeconds
        s.otherSeconds += b.otherSeconds
        s.myWords += b.myWords
        s.interrupted += b.interrupted
        s.interruptedBy += b.interruptedBy
        s.longest = max(a.longest, b.longest)
        s.fillers.merge(b.fillers, uniquingKeysWith: +)
        return s
    }

    /// Самые частые слова-паразиты.
    public var topFillers: [(word: String, count: Int)] {
        fillers.sorted { $0.value != $1.value ? $0.value > $1.value : $0.key < $1.key }.prefix(3).map { ($0.key, $0.value) }
    }
}
