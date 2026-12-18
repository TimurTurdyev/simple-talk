import Foundation

/// Реплика: соседние куски одного говорящего, склеенные в одну фразу. first...last - номера кусков.
public struct Reply: Codable, Sendable, Equatable, Identifiable {
    public var start: Double
    public var end: Double
    public var speaker: String
    public var text: String
    public var unsure: [String]
    public var first: Int
    public var last: Int

    public var id: Int { first }
}

/// Формат выгрузки.
public enum Format: String, CaseIterable, Sendable, Codable {
    case md, txt, srt, vtt, json, docx

    public var fileExtension: String { rawValue }

    /// Пауза, после которой реплика того же говорящего начинается заново.
    static let pauseJoin = 2.0

    /// Склеивает соседние куски одного говорящего в реплики, если между ними нет долгой паузы.
    public static func replies(_ segs: [Seg]) -> [Reply] {
        var out: [Reply] = []
        for (i, s) in segs.enumerated() {
            let text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            if var last = out.last, last.speaker == s.speaker, s.start - last.end < pauseJoin {
                last.text += " " + text
                last.end = s.end
                last.unsure += s.unsure
                last.last = i
                out[out.count - 1] = last
                continue
            }
            out.append(Reply(start: s.start, end: s.end, speaker: s.speaker, text: text, unsure: s.unsure, first: i, last: i))
        }
        return out
    }

    /// Печатает расшифровку; субтитры идут по кускам, текст - по репликам.
    public func render(_ t: Transcript) throws -> Data {
        switch self {
        case .md: return Data(Self.markdown(t).utf8)
        case .txt:
            let lines = Self.replies(t.segments).map { "[\(Self.clock($0.start))] \(Self.speaker($0.speaker))\($0.text)\n" }
            return Data(lines.joined().utf8)
        case .srt, .vtt: return Data(subtitles(t.segments).utf8)
        case .json:
            return try JSONEncoder.pretty.encode(t) + Data("\n".utf8)
        case .docx: return try Docx.render(t)
        }
    }

    static func markdown(_ t: Transcript) -> String {
        var b = "# \(t.title)\n\n" + info(t).joined(separator: " · ") + "\n\n"
        let summary = Summary.short(t.summary).trimmingCharacters(in: .whitespacesAndNewlines)
        if !summary.isEmpty { b += summary + "\n\n---\n\n" }
        var marks = t.marks[...]
        for r in replies(t.segments) {
            while let m = marks.first, m.at <= r.end {
                b += "> **отметка \(clock(m.at))** \(m.note)\n\n"
                marks = marks.dropFirst()
            }
            b += "**\(clock(r.start))** \(speaker(r.speaker))\(r.text)\(r.unsure.isEmpty ? "" : " `[?]`")\n\n"
        }
        for m in marks { b += "> **отметка \(clock(m.at))** \(m.note)\n\n" }
        return b
    }

    /// Строка сведений под заголовком: когда, с кем, длительность. Модели не называем: выгрузку пересылают людям.
    static func info(_ t: Transcript) -> [String] {
        var out: [String] = []
        if let m = t.meta {
            out += [dateTime(m.time), m.isCall ? (m.direction == "in" ? "входящий " : m.direction == "out" ? "исходящий " : "звонок ") + m.number : "диктофон"]
            if m.incomplete { out.append("запись оборвалась") }
        }
        return out + [clock(t.duration)]
    }

    private func subtitles(_ segs: [Seg]) -> String {
        var b = self == .vtt ? "WEBVTT\n\n" : ""
        var n = 0
        for s in segs {
            let text = s.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if text.isEmpty { continue }
            n += 1
            if self == .srt {
                b += "\(n)\n\(Self.subClock(s.start, ",")) --> \(Self.subClock(s.end, ","))\n"
            } else {
                b += "\(Self.subClock(s.start, ".")) --> \(Self.subClock(s.end, "."))\n"
            }
            b += "\(Self.speaker(s.speaker))\(text)\n\n"
        }
        return b
    }

    static func speaker(_ name: String) -> String {
        name.isEmpty ? "" : name + ": "
    }

    /// Время от начала: 4:05 или 1:02:03.
    public static func clock(_ sec: Double) -> String {
        let s = Int(max(0, sec))
        let h = s / 3600, m = s / 60 % 60, r = s % 60
        return h > 0 ? String(format: "%d:%02d:%02d", h, m, r) : String(format: "%d:%02d", m, r)
    }

    static func subClock(_ sec: Double, _ msSep: String) -> String {
        let ms = Int64(sec * 1000 + 0.5)
        return String(format: "%02lld:%02lld:%02lld%@%03lld", ms / 3_600_000, ms / 60000 % 60, ms / 1000 % 60, msSep, ms % 1000)
    }

    /// Дата и время по-русски: 19.10.2026 16:10.
    public static func dateTime(_ d: Date) -> String {
        date(d) + " " + time(d)
    }

    /// 14.10.2026
    public static func date(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        return String(format: "%02d.%02d.%04d", c.day!, c.month!, c.year!)
    }

    /// 14:30
    public static func time(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.hour, .minute], from: d)
        return String(format: "%02d:%02d", c.hour!, c.minute!)
    }
}

/// Слово в нужной форме: 1 разговор, 2 разговора, 5 разговоров.
public func plural(_ n: Int, _ one: String, _ few: String, _ many: String) -> String {
    let d = n % 10, h = n % 100
    if d == 1 && h != 11 { return one }
    if (2...4).contains(d) && !(12...14).contains(h) { return few }
    return many
}
