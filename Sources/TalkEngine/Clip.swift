import Foundation

/// Звук разговора наружу: части звонка склеиваются, при необходимости вырезается кусок, кодируется в привычный формат.
public enum Clip {
    /// Во что кодировать для отправки. Запись хранится без потерь и весит много, в чат уходит сжатая моно-копия.
    public enum Format: String, CaseIterable, Sendable {
        /// Открывается везде, где есть звук: Telegram, WhatsApp, почта, Windows.
        case mp3
        /// Меньше и чище на той же скорости, родной для Apple.
        case m4a

        public var title: String {
            switch self {
            case .mp3: "MP3"
            case .m4a: "M4A (AAC)"
            }
        }

        var codec: [String] {
            switch self {
            case .mp3: ["-c:a", "libmp3lame", "-b:a", "64k"]
            case .m4a: ["-c:a", "aac", "-b:a", "64k", "-movflags", "+faststart"]
            }
        }
    }

    static func arguments(files: [String], range: ClosedRange<Double>?, format: Format, out: String) -> [String] {
        let inputs = files.flatMap { ["-i", $0] }
        let joined = files.indices.map { "[\($0):a]" }.joined()
        var graph = "\(joined)concat=n=\(files.count):v=0:a=1"
        if let range {
            graph += ",atrim=start=\(String(format: "%.2f", range.lowerBound)):end=\(String(format: "%.2f", range.upperBound)),asetpts=PTS-STARTPTS"
        }
        // Моно 22 кГц: речи хватает, а дорожки "я" и "собеседник" в чате должны звучать вместе.
        graph += ",aformat=channel_layouts=mono:sample_rates=22050[o]"
        return ["-hide_banner", "-loglevel", "error", "-y"] + inputs + ["-filter_complex", graph, "-map", "[o]"] + format.codec + [out]
    }

    /// Кусок from...to или вся запись, если range не задан.
    public static func export(files: [String], range: ClosedRange<Double>? = nil, format: Format = .mp3, to out: URL) async throws {
        let range = range.map { max(0, $0.lowerBound)...max($0.lowerBound + 0.5, $0.upperBound) }
        try await Exec.run("ffmpeg", arguments(files: files, range: range, format: format, out: out.path))
    }

    /// Копия во временной папке для "поделиться" и буфера обмена: файл должен жить, пока его забирает другое приложение.
    /// Каждая копия в своей папке: чат читает файл позже, и новая копия поверх того же имени портила отправку.
    public static func temporary(name: String, files: [String], range: ClosedRange<Double>? = nil, format: Format) async throws -> URL {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent("simple-talk-share", isDirectory: true)
        let dayAgo = Date().addingTimeInterval(-86_400)
        for old in (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: [.creationDateKey])) ?? [] {
            if let made = try? old.resourceValues(forKeys: [.creationDateKey]).creationDate, made < dayAgo {
                try? fm.removeItem(at: old)
            }
        }
        let dir = root.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(name).appendingPathExtension(format.rawValue)
        try await export(files: files, range: range, format: format, to: url)
        return url
    }
}
