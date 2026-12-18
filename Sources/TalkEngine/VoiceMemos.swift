import Foundation
import TalkCore

/// Диктофон Apple: записи с iPhone через iCloud и с самого Мака лежат в одной папке, названия - в его базе.
public enum VoiceMemos {
    public static let folder = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Group Containers/group.com.apple.VoiceMemos.shared/Recordings", isDirectory: true)

    /// Папка есть, если Диктофон хоть раз открывали; читать её macOS разрешает после вопроса пользователю.
    public static var available: Bool {
        FileManager.default.fileExists(atPath: folder.path)
    }

    struct Row: Decodable {
        var ZPATH: String?
        var ZENCRYPTEDTITLE: String?
    }

    /// Имя файла -> название, которое дали в Диктофоне. База только читается.
    static func titles(in dir: URL) async -> [String: String] {
        let db = dir.appendingPathComponent("CloudRecordings.db").path
        guard FileManager.default.fileExists(atPath: db),
              let out = try? await Exec.run("sqlite3", ["-readonly", "-json", db, "select ZPATH, ZENCRYPTEDTITLE from ZCLOUDRECORDING"]),
              let rows = try? JSONDecoder().decode([Row].self, from: out) else { return [:] }
        var map: [String: String] = [:]
        for r in rows {
            guard let path = r.ZPATH, let title = r.ZENCRYPTEDTITLE?.trimmingCharacters(in: .whitespaces), !title.isEmpty else { continue }
            map[(path as NSString).lastPathComponent] = title
        }
        return map
    }
}
