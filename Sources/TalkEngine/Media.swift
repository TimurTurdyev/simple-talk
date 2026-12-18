import Foundation

/// Созвоны из Телемоста, Zoom и OBS приходят видео (webm, mkv, mp4). Плеер Мака WebM не открывает вовсе,
/// а телефону и выгрузке нужен звук, поэтому перед расшифровкой из видео делается звук m4a в папке данных.
/// Свой файл человека не трогается.
public enum Media {
    static let video: Set<String> = ["webm", "mkv", "mp4", "mov", "m4v", "avi", "wmv", "flv"]

    public static var folder: URL { Paths.data.appendingPathComponent("converted", isDirectory: true) }

    static func isVideo(_ path: String) -> Bool { video.contains((path as NSString).pathExtension.lowercased()) }

    /// Файлы записи, где видео заменены звуком; nil - заменять нечего.
    static func audioCopies(_ files: [String]) async throws -> [String]? {
        guard files.contains(where: isVideo) else { return nil }
        var out: [String] = []
        for f in files {
            guard isVideo(f) else {
                out.append(f)
                continue
            }
            let dir = folder.appendingPathComponent(String(UUID().uuidString.prefix(8)).lowercased(), isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let name = URL(fileURLWithPath: f).deletingPathExtension().lastPathComponent
            let to = dir.appendingPathComponent(name + ".m4a")
            let tmp = dir.appendingPathComponent(".part.m4a")
            do {
                try await Exec.run("ffmpeg", ["-v", "error", "-y", "-i", f, "-vn", "-map", "0:a:0", "-c:a", "aac", "-b:a", "128k",
                                              "-movflags", "+faststart", tmp.path])
                try FileManager.default.moveItem(at: tmp, to: to)
            } catch {
                try? FileManager.default.removeItem(at: dir)
                throw error
            }
            out.append(to.path)
        }
        return out
    }
}
