import Foundation

/// Сколько места занимает папка: файлы целиком, без перехода по ссылкам.
public enum DiskUsage {
    /// skipping - папка внутри, которую считают отдельно (модели в папке данных).
    public static func size(_ url: URL, skipping: URL? = nil) -> UInt64 {
        let keys: [URLResourceKey] = [.fileSizeKey, .isRegularFileKey, .isSymbolicLinkKey]
        let root = url.resolvingSymlinksInPath()
        guard let e = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: [], errorHandler: nil) else { return 0 }
        let skip = skipping.map { root.appendingPathComponent($0.lastPathComponent).standardizedFileURL.path }
        var total: UInt64 = 0
        for case let f as URL in e {
            if f.standardizedFileURL.path == skip {
                e.skipDescendants()
                continue
            }
            guard let v = try? f.resourceValues(forKeys: Set(keys)), v.isSymbolicLink != true, v.isRegularFile == true else { continue }
            total += UInt64(v.fileSize ?? 0)
        }
        return total
    }
}
