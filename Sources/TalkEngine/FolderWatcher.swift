import Foundation
import TalkCore

/// Следит за папками (синхронизация с телефона, приём по Wi-Fi) и ставит новые записи в очередь.
/// Файл берётся, когда он не менялся quiet секунд; части звонка Simple Record - только все вместе,
/// когда затихла последняя: иначе вторая часть пришла бы отдельной записью.
public actor FolderWatcher {
    private let engine: Engine
    private let stateFile: URL
    private let settings: @Sendable () -> Settings
    private let quiet: TimeInterval
    private var folders: [URL] = []
    /// Что уже взяли или решили не брать: путь -> размер.
    private var seen: [String: Int64] = [:]
    private var loop: Task<Void, Never>?

    public init(engine: Engine, stateFile: URL = Paths.data.appendingPathComponent("watch.json"), quiet: TimeInterval = 30,
                settings: @escaping @Sendable () -> Settings) {
        self.engine = engine
        self.stateFile = stateFile
        self.quiet = quiet
        self.settings = settings
        if let data = try? Data(contentsOf: stateFile), let s = try? JSONDecoder().decode(State.self, from: data) {
            folders = s.folders.map { URL(fileURLWithPath: $0, isDirectory: true) }
            seen = s.seen
        }
    }

    struct State: Codable {
        var folders: [String]
        var seen: [String: Int64]
    }

    public var watched: [URL] { folders }

    /// Добавляет папку. importExisting = false - то, что уже лежит, считается просмотренным.
    public func add(_ folder: URL, importExisting: Bool) {
        let f = folder.standardizedFileURL
        guard !folders.contains(where: { $0.path == f.path }) else { return }
        folders.append(f)
        if !importExisting {
            for file in Self.audio(in: f) { seen[file.path] = file.size }
        }
        save()
    }

    public func remove(_ folder: URL) {
        folders.removeAll { $0.path == folder.standardizedFileURL.path }
        save()
    }

    /// Проверяет папки раз в every секунд.
    public func start(every: Duration = .seconds(15)) {
        guard loop == nil else { return }
        loop = Task {
            while !Task.isCancelled {
                _ = await scan()
                try? await Task.sleep(for: every)
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    struct File {
        var path: String
        var size: Int64
        var modified: Date
    }

    /// Один проход: новые затихшие записи - в очередь. Возвращает заведённые записи.
    @discardableResult
    public func scan(now: Date = Date()) async -> [Record] {
        var out: [Record] = []
        for folder in folders {
            let fresh = Self.audio(in: folder).filter { seen[$0.path] != $0.size }
            let byPath = Dictionary(fresh.map { ($0.path, $0) }, uniquingKeysWith: { a, _ in a })
            for call in Call.group(fresh.map(\.path)) {
                let files = call.files.compactMap { byPath[$0] }
                guard let last = files.map(\.modified).max(), now.timeIntervalSince(last) >= quiet else { continue }
                // Оборванная запись без звука: принимаем файл, но не расшифровываем.
                if files.allSatisfy({ $0.size < 64 << 10 }), await Self.duration(call.files) < 1 {
                    for f in files { seen[f.path] = f.size }
                    continue
                }
                do {
                    out += try await engine.add(call.files, settings: settings())
                    for f in files { seen[f.path] = f.size }
                } catch {
                    // Файл исчез или не читается: попробуем на следующем проходе, а не помечаем просмотренным.
                }
            }
        }
        save()
        return out
    }

    /// Общая длительность файлов по ffprobe; непрочитанный файл считается пустым.
    static func duration(_ files: [String]) async -> Double {
        var total = 0.0
        for f in files {
            let out = try? await Exec.run("ffprobe", ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", f])
            total += Double(String(decoding: out ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0
        }
        return total
    }

    static func audio(in folder: URL) -> [File] {
        let keys: [URLResourceKey] = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                 options: [.skipsHiddenFiles])) ?? []
        return urls.compactMap { u in
            guard audioExtensions.contains(u.pathExtension.lowercased()),
                  let v = try? u.resourceValues(forKeys: Set(keys)), v.isRegularFile == true,
                  let size = v.fileSize, size > 0 else { return nil }
            return File(path: u.standardizedFileURL.path, size: Int64(size), modified: v.contentModificationDate ?? .distantPast)
        }
    }

    private func save() {
        let s = State(folders: folders.map(\.path), seen: seen)
        try? JSONEncoder().encode(s).save(to: stateFile)
    }
}
