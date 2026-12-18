import Foundation
import TalkCore

/// Звонок, который идёт на телефоне прямо сейчас: телефон сообщает о начале и конце, звук не передаётся.
public struct PhoneCall: Codable, Sendable, Equatable {
    public var call_id: String
    /// nil - скрытый номер.
    public var number: String?
    public var numbers: [String]?
    /// in или out.
    public var direction: String?
    /// В конце звонка телефон шлёт только call_id, ended_ms и файлы: остальное известно с начала.
    public var started_ms: Int?
    /// Имя первого файла записи в папке приёма; приходит вторым сообщением, когда запись началась.
    public var file: String?
    public var contact: String?
    /// Звонок мессенджера: его название ("WhatsApp"); у сотового нет.
    public var app: String?
    /// Когда началась запись: от него считается время заметок.
    public var recording_ms: Int?
    public var ended_ms: Int?
    public var files: [String]?

    /// Второе сообщение о том же звонке дополняет первое, а не стирает.
    public mutating func merge(_ other: PhoneCall) {
        number = other.number ?? number
        direction = other.direction ?? direction
        started_ms = other.started_ms ?? started_ms
        file = other.file ?? file
        contact = other.contact ?? contact
        app = other.app ?? app
        recording_ms = other.recording_ms ?? recording_ms
        numbers = other.numbers ?? numbers
        ended_ms = other.ended_ms ?? ended_ms
        files = other.files ?? files
    }
}

/// Заметки, набранные на Маке во время телефонного звонка, пока его запись не пришла: имя файла -> заметки.
public final class CallNotes: Sendable {
    private let file: URL
    private let map: Shared<[String: [Note]]>

    public init(file: URL) {
        self.file = file
        map = Shared((try? Data(contentsOf: file)).flatMap { try? JSONDecoder.iso.decode([String: [Note]].self, from: $0) } ?? [:])
    }

    public func add(_ note: Note, for name: String) {
        map.withLock { $0[name, default: []].append(note) }
        save()
    }

    /// Заметки для файла записи; отданные забываются.
    public func take(_ name: String) -> [Note] {
        let notes = map.withLock { $0.removeValue(forKey: name) } ?? []
        if !notes.isEmpty { save() }
        return notes
    }

    private func save() {
        try? JSONEncoder.iso.encode(map.value).save(to: file)
    }
}

extension Engine {
    /// Заметка к звонку с телефона: в запись, если она уже есть, иначе ждёт файла.
    /// at - секунда от начала записи; без recording_ms заметка без времени.
    public func addCallNote(_ text: String, call: PhoneCall, at date: Date = Date()) {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let name = call.file else { return }
        let at = call.recording_ms.map { max(0, date.timeIntervalSince1970 - Double($0) / 1000) }
        let note = Note(at: at, text: t)
        let inbox = Paths.data.appendingPathComponent("inbox", isDirectory: true).appendingPathComponent(name)
        if let r = record(forInbox: inbox) {
            _ = try? update(r.id) { $0.notes.append(note) }
        } else {
            callNotes.add(note, for: name)
        }
    }

    /// Новая запись забирает заметки, набранные во время её звонка.
    func applyCallNotes(_ id: String, files: [String]) {
        let notes = files.flatMap { callNotes.take(URL(fileURLWithPath: $0).lastPathComponent) }
        guard !notes.isEmpty else { return }
        _ = try? update(id) { $0.notes += notes }
    }
}
