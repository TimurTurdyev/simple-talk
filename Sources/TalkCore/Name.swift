import Foundation

/// Расширения, которые берём из папки; одиночный файл можно отдать любой, его прочитает ffmpeg.
public let audioExtensions: Set<String> = [
    "ogg", "mp3", "wav", "m4a", "aac", "flac", "webm", "amr", "mp4", "mov", "mkv",
]

/// Что известно о записи по имени файла Simple Record: yyyy-MM-dd_HH-mm-ss_<in|out>_<номер>[_partN][_incomplete],
/// звонок мессенджера или чужой звонилки без журнала - yyyy-MM-dd_HH-mm-ss_call_unknown (direction "call", номера нет),
/// диктофон телефона - yyyy-MM-dd_HH-mm-ss_memo[_partN][_incomplete] (direction "memo", номера нет).
public struct Meta: Codable, Sendable, Equatable {
    public var time: Date
    /// in, out, call (направление неизвестно) или memo.
    public var direction: String
    public var number: String
    public var part: Int
    public var incomplete: Bool

    public init(time: Date, direction: String, number: String, part: Int = 1, incomplete: Bool = false) {
        self.time = time
        self.direction = direction
        self.number = number
        self.part = part
        self.incomplete = incomplete
    }

    /// Разбирает имя записи; nil - имя чужое, запись идёт как есть.
    public init?(path: String) {
        let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard let m = base.wholeMatch(of: Self.pattern) else { return nil }
        let digits = m.1.split(whereSeparator: { $0 == "-" || $0 == "_" }).compactMap { Int($0) }
        guard digits.count == 6 else { return nil }
        var parts = DateComponents()
        (parts.year, parts.month, parts.day, parts.hour, parts.minute, parts.second) =
            (digits[0], digits[1], digits[2], digits[3], digits[4], digits[5])
        guard let time = Calendar.current.date(from: parts) else { return nil }
        let number = m.3.map(String.init) ?? ""
        self.init(time: time, direction: m.2.map(String.init) ?? "memo", number: number == "unknown" ? "" : number,
                  part: m.5.flatMap { Int($0) } ?? 1, incomplete: m.6 != nil)
    }

    nonisolated(unsafe) private static let pattern =
        /(\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2})_(?:(in|out|call)_(.+?)|(memo))(?:_part(\d+))?(_incomplete)?/

    /// Звонок, а не запись диктофона: у него есть номер и направление.
    public var isCall: Bool { direction != "memo" }

    /// Начало звонка в виде из имени файла.
    public var stamp: String {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: time)
        return String(format: "%04d-%02d-%02d_%02d-%02d-%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
    }
}

/// Запись Диктофона Apple: "20260929 143515.m4a", при совпадении времени - с "-2" на конце.
public enum VoiceMemo {
    nonisolated(unsafe) private static let pattern = /(\d{4})(\d{2})(\d{2}) (\d{2})(\d{2})(\d{2})(?:-\d+)?/

    /// Время начала записи по имени файла; nil - имя не Диктофона.
    public static func date(path: String) -> Date? {
        let base = ((path as NSString).lastPathComponent as NSString).deletingPathExtension
        guard let m = base.wholeMatch(of: pattern) else { return nil }
        var c = DateComponents()
        (c.year, c.month, c.day, c.hour, c.minute, c.second) = (Int(m.1), Int(m.2), Int(m.3), Int(m.4), Int(m.5), Int(m.6))
        guard let d = Calendar.current.date(from: c), Calendar.current.dateComponents([.month, .day, .hour], from: d)
            == DateComponents(month: c.month, day: c.day, hour: c.hour) else { return nil }
        return d
    }
}

/// Один разговор: файлы по порядку частей и имя расшифровки без расширения.
public struct Call: Sendable, Equatable {
    public var files: [String]
    public var meta: Meta?
    public var out: String

    public init(files: [String], meta: Meta? = nil, out: String = "") {
        self.files = files
        self.meta = meta
        self.out = out
    }

    /// Собирает части одного звонка (тот же старт, направление и номер, та же папка) в один разговор.
    /// Остальные файлы идут по одному, расшифровка ложится рядом под тем же именем.
    public static func group(_ files: [String]) -> [Call] {
        var calls: [Call] = []
        var index: [String: Int] = [:]
        for f in files {
            guard let meta = Meta(path: f) else {
                calls.append(Call(files: [f], out: (f as NSString).deletingPathExtension))
                continue
            }
            let dir = (f as NSString).deletingLastPathComponent
            let key = [dir, meta.stamp, meta.direction + meta.number].joined(separator: "\u{0}")
            if let i = index[key] {
                calls[i].files.append(f)
                calls[i].meta!.incomplete = calls[i].meta!.incomplete || meta.incomplete
                continue
            }
            index[key] = calls.count
            let out = (dir as NSString).appendingPathComponent(meta.isCall ? "\(meta.stamp)_\(meta.direction)_\(meta.number.isEmpty ? "unknown" : meta.number)" : "\(meta.stamp)_memo")
            calls.append(Call(files: [f], meta: meta, out: out))
        }
        for i in calls.indices where calls[i].meta != nil {
            calls[i].files = calls[i].files.enumerated()
                .sorted { a, b in
                    let pa = Meta(path: a.element)?.part ?? 1, pb = Meta(path: b.element)?.part ?? 1
                    return pa != pb ? pa < pb : a.offset < b.offset
                }
                .map(\.element)
            calls[i].meta!.part = 0
        }
        return calls
    }

    /// Заголовок для списка записей.
    public var title: String {
        if let m = meta, !m.isCall { return "Диктофон" }
        if let m = meta {
            let dir = m.direction == "in" ? "Входящий" : m.direction == "out" ? "Исходящий" : "Звонок"
            return m.number.isEmpty ? dir : "\(dir) \(m.number)"
        }
        if VoiceMemo.date(path: files[0]) != nil { return "Диктофон" }
        return ((files[0] as NSString).lastPathComponent as NSString).deletingPathExtension
    }
}
