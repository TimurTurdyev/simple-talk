import Foundation

/// Кто сейчас пишет с микрофона: по этому видно, что начался созвон (Телемост, Zoom, браузер с Meet).
/// Список берётся на Маке из CoreAudio, на Windows - из сеансов записи WASAPI.
public enum MicUsers {
    public struct App: Sendable, Equatable, Hashable {
        public var bundleID: String
        public var name: String
        public var pid: Int32

        public init(bundleID: String, name: String, pid: Int32) {
            self.bundleID = bundleID
            self.name = name
            self.pid = pid
        }
    }
}

/// Решает, когда созвон начался и закончился, по снимкам "кто держит микрофон".
/// Начало - приложение держит микрофон не меньше startAfter; конец - отпустило и не брало endAfter.
/// Отдельно от CoreAudio, чтобы правило проверялось без звука.
public struct CallRule: Sendable {
    public enum Change: Sendable, Equatable {
        case started(MicUsers.App)
        case ended(MicUsers.App)
    }

    public var startAfter: TimeInterval = 5
    public var endAfter: TimeInterval = 15
    private var since: [String: Date] = [:]
    private var active: MicUsers.App?
    private var goneSince: Date?

    public init(startAfter: TimeInterval = 5, endAfter: TimeInterval = 15) {
        self.startAfter = startAfter
        self.endAfter = endAfter
    }

    public var call: MicUsers.App? { active }

    public mutating func update(_ users: [MicUsers.App], at now: Date) -> Change? {
        let ids = Set(users.map(\.bundleID))
        since = since.filter { ids.contains($0.key) }
        for u in users where since[u.bundleID] == nil { since[u.bundleID] = now }

        if let a = active {
            if ids.contains(a.bundleID) {
                goneSince = nil
            } else {
                if goneSince == nil { goneSince = now }
                if now.timeIntervalSince(goneSince!) >= endAfter {
                    active = nil
                    goneSince = nil
                    return .ended(a)
                }
            }
            return nil
        }
        if let u = users.first(where: { now.timeIntervalSince(since[$0.bundleID]!) >= startAfter }) {
            active = u
            return .started(u)
        }
        return nil
    }
}

extension MicUsers {
    /// Службы Windows, которые слушают микрофон не ради созвона.
    static let ignoredPrograms: Set<String> = ["voiceaccess.exe", "speechruntime.exe", "nvidia broadcast.exe"]

    /// Приложение по программе процесса: у браузера процессов много, приложение одно.
    /// Название - из описания файла ("Telegram Desktop"), без него - имя программы.
    static func app(path: String, description: String, pid: Int32) -> App? {
        let file = path.split(whereSeparator: { $0 == "\\" || $0 == "/" }).last.map(String.init) ?? ""
        let id = file.lowercased()
        guard !id.isEmpty, !ignoredPrograms.contains(id) else { return nil }
        let name = description.trimmingCharacters(in: .whitespaces)
        return App(bundleID: id, name: name.isEmpty ? (id.hasSuffix(".exe") ? String(file.dropLast(4)) : file) : name, pid: pid)
    }
}
