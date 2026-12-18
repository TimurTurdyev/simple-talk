import Foundation
import TalkCore
import TalkEngine

/// Папка одной записи созвона: mic.f32 и sys.f32 пишутся во время записи, session.json - сведения и отметки,
/// после остановки ffmpeg склеивает дорожки в <имя>.m4a, а сырые дорожки удаляются.
struct Session: Codable, Sendable {
    var started: Date
    var app: String
    var marks: [Mark]
    var notes: [Note] = []
    /// m4a готов и запись заведена; такую папку восстанавливать не надо.
    var saved: Bool

    static let file = "session.json"

    init(started: Date, app: String, marks: [Mark], notes: [Note] = [], saved: Bool) {
        self.started = started
        self.app = app
        self.marks = marks
        self.notes = notes
        self.saved = saved
    }

    enum CodingKeys: String, CodingKey { case started, app, marks, notes, saved }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        started = try c.decode(Date.self, forKey: .started)
        app = try c.decode(String.self, forKey: .app)
        marks = try c.decode([Mark].self, forKey: .marks)
        notes = try c.decodeIfPresent([Note].self, forKey: .notes) ?? []
        saved = try c.decode(Bool.self, forKey: .saved)
    }

    static func load(_ dir: URL) -> Session? {
        guard let data = try? Data(contentsOf: dir.appendingPathComponent(file)) else { return nil }
        return try? JSONDecoder.iso.decode(Session.self, from: data)
    }

    func save(_ dir: URL) throws {
        try JSONEncoder.pretty.encode(self).write(to: dir.appendingPathComponent(Self.file), options: .atomic)
    }

    /// Имя папки и файла: время начала, как у Simple Record.
    static func name(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: d)
        return String(format: "%04d-%02d-%02d_%02d-%02d-%02d", c.year!, c.month!, c.day!, c.hour!, c.minute!, c.second!)
    }

    var title: String {
        "Созвон \(Format.dateTime(started))" + (app.isEmpty ? "" : " (\(app))")
    }

    /// Папки записей, которые оборвались до сохранения: есть сырые дорожки, но нет отметки saved.
    static func unfinished(in root: URL) -> [URL] {
        let dirs = (try? FileManager.default.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        return dirs.filter { dir in
            let fm = FileManager.default
            let hasRaw = ["mic.f32", "sys.f32"].contains { fm.fileExists(atPath: dir.appendingPathComponent($0).path) }
            return hasRaw && load(dir)?.saved != true
        }.sorted { $0.path < $1.path }
    }
}

/// Склейка двух дорожек в стерео m4a без потерь: левый канал - микрофон (я), правый - звук системы (собеседник).
enum Mixer {
    /// Аргументы ffmpeg. Короткая дорожка добивается тишиной до длины длинной: иначе amerge обрежет по короткой.
    static func arguments(mic: URL, sys: URL, micBytes: Int, sysBytes: Int, out: URL) -> [String] {
        let seconds = Double(max(micBytes, sysBytes)) / 4 / Capture.rate
        let raw = ["-f", "f32le", "-ar", String(Int(Capture.rate)), "-ac", "1", "-i"]
        return ["-hide_banner", "-loglevel", "error", "-y"] + raw + [mic.path] + raw + [sys.path] + [
            "-filter_complex", "[0:a]apad[l];[1:a]apad[r];[l][r]amerge=inputs=2[a]",
            // Без потерь (ALAC): сжатие сверх собственного разброса модели меняет 1.5-2% слов, а место на Маке не жалко.
            // 24 кГц - с запасом для моделей (они берут 16 кГц) и голос звучит естественно при прослушивании.
            "-map", "[a]", "-t", String(format: "%.3f", seconds), "-c:a", "alac", "-ar", "24000", "-sample_fmt", "s16p", out.path,
        ]
    }

    /// Склеивает дорожки папки в m4a; пустую запись не сохраняет (nil).
    static func mix(_ dir: URL, to out: URL) async throws -> URL? {
        let mic = dir.appendingPathComponent("mic.f32"), sys = dir.appendingPathComponent("sys.f32")
        let size = { (u: URL) in (try? FileManager.default.attributesOfItem(atPath: u.path)[.size] as? Int) ?? 0 }
        let (a, b) = (size(mic), size(sys))
        // Меньше 0.1 с - ничего не записалось.
        guard max(a, b) >= Int(Capture.rate * 0.1) * 4 else { return nil }
        for u in [mic, sys] where !FileManager.default.fileExists(atPath: u.path) {
            FileManager.default.createFile(atPath: u.path, contents: nil)
        }
        try await Exec.run("ffmpeg", arguments(mic: mic, sys: sys, micBytes: a, sysBytes: b, out: out))
        return out
    }
}

public enum RecorderError: LocalizedError, Equatable {
    case noDisplay
    case appNotRunning(String)
    case busy
    case notRecording
    case permission(String)

    public var errorDescription: String? {
        switch self {
        case .noDisplay: return "не нашёл ни одного экрана"
        case .appNotRunning(let a): return "приложение \(a) не запущено"
        case .busy: return "запись уже идёт"
        case .notRecording: return "запись не идёт"
        case .permission(let m): return m
        }
    }
}
