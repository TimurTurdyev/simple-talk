import Foundation
import TalkCore
import TalkEngine

/// Типы запросов и ответов API; их же использует CLI.
public enum Wire {
    public static var encoder: JSONEncoder { .wire }

    public static var decoder: JSONDecoder { .iso }
}

/// Строка списка записей.
public struct RecordSummary: Codable, Sendable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var status: Status
    public var error: String?
    public var created: Date
    public var recorded: Date
    public var duration: Double
    public var files: [String]
    public var missing: Bool
    public var progress: JobProgress?
    public var topic: String?
    public var words: Int

    public init(_ r: RecordCard, progress: JobProgress? = nil) {
        id = r.id
        title = r.title
        status = r.status
        error = r.error
        created = r.created
        recorded = r.recorded
        duration = r.duration ?? 0
        files = r.files
        missing = !r.missing.isEmpty
        self.progress = progress
        topic = r.topic
        words = r.words
    }

    public init(_ r: Record, progress: JobProgress? = nil) {
        self.init(RecordCard(r), progress: progress)
    }
}

/// Запись целиком: исходный результат, правки и то, как её показывать (реплики с номерами кусков).
public struct RecordDetail: Codable, Sendable {
    public var record: Record
    public var view: Transcript
    public var replies: [Reply]
    /// Где прозвучали пункты "Договорились", "Возможно, договорились" и "Не решили": текст пункта - секунда.
    public var summaryAt: [String: Double]

    public init(_ r: Record) {
        let view = r.view
        let replies = Format.replies(view.segments)
        let items = ["Договорились", Summary.maybeAgreed, "Не решили"].flatMap { Summary.section(view.summary, $0) }
        let at = Summary.times(items, in: replies, of: view.segments)
        record = r
        self.view = view
        self.replies = replies
        summaryAt = Dictionary(zip(items, at).compactMap { i, t in t.map { (i, $0) } }, uniquingKeysWith: { a, _ in a })
    }
}

public struct AddRequest: Codable, Sendable {
    public var paths: [String]
    public var settings: Settings?

    public init(paths: [String], settings: Settings? = nil) {
        self.paths = paths
        self.settings = settings
    }
}

public struct PatchRequest: Codable, Sendable {
    public var title: String?
    /// Метка голоса -> имя; пустое имя убирает переименование.
    public var names: [String: String]?

    public init(title: String? = nil, names: [String: String]? = nil) {
        self.title = title
        self.names = names
    }
}

public struct EditRequest: Codable, Sendable {
    public var from: Int
    public var to: Int
    public var text: String?
    public var speaker: String?

    public init(from: Int, to: Int, text: String? = nil, speaker: String? = nil) {
        self.from = from
        self.to = to
        self.text = text
        self.speaker = speaker
    }
}

public struct RetryRequest: Codable, Sendable {
    public var settings: Settings?

    public init(settings: Settings? = nil) {
        self.settings = settings
    }
}

public struct SummaryRequest: Codable, Sendable {
    /// Пусто - модель из настроек (вне Мака).
    public var llm: String?

    public init(llm: String? = nil) {
        self.llm = llm
    }
}

public struct RelocateRequest: Codable, Sendable {
    public var files: [String]

    public init(files: [String]) {
        self.files = files
    }
}

public struct QueueState: Codable, Sendable {
    public var current: String?
    public var progress: JobProgress?
    public var queued: [String]
}

public struct RecStartRequest: Codable, Sendable {
    /// Часть названия или bundle id приложения; пусто - весь звук системы.
    public var app: String?

    public init(app: String? = nil) {
        self.app = app
    }
}

public struct NoteRequest: Codable, Sendable {
    public var text: String
    /// Секунда разговора; для пометки к готовой записи - необязательно.
    public var at: Double?

    public init(text: String, at: Double? = nil) {
        self.text = text
        self.at = at
    }
}

public struct MarkRequest: Codable, Sendable {
    public var note: String?

    public init(note: String? = nil) {
        self.note = note
    }
}

public struct RecStopRequest: Codable, Sendable {
    /// false - сохранить без расшифровки, расшифровать потом по retry.
    public var transcribe: Bool?

    public init(transcribe: Bool? = nil) {
        self.transcribe = transcribe
    }
}

public struct RecStopResponse: Codable, Sendable {
    /// Запись, которая ушла в очередь; nil - нечего было сохранять.
    public var record: String?
    public var file: String?

    public init(record: String?, file: String?) {
        self.record = record
        self.file = file
    }
}

public struct ServerStatus: Codable, Sendable {
    public var version: String
    public var ready: Bool
    public var missingTools: [String]
    public var appleSilicon: Bool
    public var recorder: Bool
    /// Замечает созвоны в других приложениях по микрофону (настройка autoRecord).
    public var detects: Bool?
    /// Помощник включён и готов писать (вне Мака); helper - ход загрузки или почему не готов.
    public var llm: Bool?
    public var helper: String?
}

public struct AudioApp: Codable, Sendable, Equatable, Identifiable {
    public var id: String { bundleID }
    public var name: String
    public var bundleID: String

    public init(name: String, bundleID: String) {
        self.name = name
        self.bundleID = bundleID
    }
}

/// Запись созвона; её реализует приложение, у которого есть разрешения macOS.
public protocol RecorderControl: Sendable {
    func start(app: String?) async throws
    func stop(transcribe: Bool) async throws -> RecStopResponse
    func pause() async throws
    func resume() async throws
    func mark(_ note: String) async throws
    func note(_ text: String) async throws
    func status() async -> RecorderStatus
    func apps() async throws -> [AudioApp]
    /// Замечает ли созвоны в других приложениях сам.
    var detects: Bool { get }
}

extension RecorderControl {
    public var detects: Bool { false }
}

/// Приём с телефона: слушает ли, на каком порту, действующий код сопряжения и подключённые телефоны.
public struct PhonesState: Codable, Sendable {
    public var running: Bool
    public var port: UInt16?
    public var code: String?
    public var devices: [PhoneInbox.Device]
}

public struct AskRequest: Codable, Sendable {
    public var question: String

    public init(question: String) {
        self.question = question
    }
}

public struct PromiseItem: Codable, Sendable {
    public var record: String
    public var title: String
    public var date: Date
    public var promise: Promise
}

public struct SwapRequest: Codable, Sendable {
    public var a: String
    public var b: String

    public init(a: String, b: String) {
        self.a = a
        self.b = b
    }
}

public struct VoiceRequest: Codable, Sendable {
    public var voice: String

    public init(voice: String) {
        self.voice = voice
    }
}

/// Голос записи, который движок, похоже, назвал не тем именем: voice назван как other.
public struct Misnamed: Codable, Sendable {
    public var voice: String
    public var other: String
    public var source: String?
}

public struct PeopleRequest: Codable, Sendable {
    public var add: [String]?
    public var remove: [String]?

    public init(add: [String]? = nil, remove: [String]? = nil) {
        self.add = add
        self.remove = remove
    }
}

public struct ParticipantInfo: Codable, Sendable, Equatable {
    public var name: String
    public var numbers: [String]
}

/// Тема записи: topic - id существующей, name - новая тема с этим названием; оба пусты - без темы.
public struct TopicRequest: Codable, Sendable {
    public var topic: String?
    public var name: String?

    public init(topic: String? = nil, name: String? = nil) {
        self.topic = topic
        self.name = name
    }
}

/// Правка пометки: text - новый текст; move - перенести на секунду at (без at - пометка без места).
public struct NoteEditRequest: Codable, Sendable {
    public var text: String?
    public var move: Bool?
    public var at: Double?

    public init(text: String? = nil, move: Bool? = nil, at: Double? = nil) {
        self.text = text
        self.move = move
        self.at = at
    }
}

public struct TextRequest: Codable, Sendable {
    public var text: String

    public init(text: String) {
        self.text = text
    }
}

public struct PromiseRequest: Codable, Sendable {
    public var who: String
    public var what: String
    /// "yyyy-MM-dd" или пусто.
    public var due: String?
    public var at: Double?

    public init(who: String, what: String, due: String? = nil, at: Double? = nil) {
        self.who = who
        self.what = what
        self.due = due
        self.at = at
    }
}

/// Правка обещания: пропущенные поля не меняются; state - suggested, accepted, rejected.
public struct PromisePatch: Codable, Sendable {
    public var done: Bool?
    public var state: String?
    public var due: String?
    public var what: String?
    public var body: String?

    public init(done: Bool? = nil, state: String? = nil, due: String? = nil, what: String? = nil, body: String? = nil) {
        self.done = done
        self.state = state
        self.due = due
        self.what = what
        self.body = body
    }
}

public struct NumberRequest: Codable, Sendable {
    public var number: String
    public var name: String

    public init(number: String, name: String) {
        self.number = number
        self.name = name
    }
}

public struct RenameRequest: Codable, Sendable {
    public var from: String
    public var to: String

    public init(from: String, to: String) {
        self.from = from
        self.to = to
    }
}

public struct TopicPatch: Codable, Sendable {
    public var name: String?
    public var archived: Bool?
    public var people: [Topic.Member]?

    public init(name: String? = nil, archived: Bool? = nil, people: [Topic.Member]? = nil) {
        self.name = name
        self.archived = archived
        self.people = people
    }
}

public struct MergeRequest: Codable, Sendable {
    public var into: String

    public init(into: String) {
        self.into = into
    }
}

/// Новая задача или правка: пропущенные поля не меняются; dueOn "yyyy-MM-dd", dueTime "HH:mm", пустая строка - без срока.
/// record и at - разговор и секунда, откуда задача (только при создании).
public struct TodoRequest: Codable, Sendable {
    public var title: String?
    public var body: String?
    public var items: [Todo.Item]?
    public var dueOn: String?
    public var dueTime: String?
    public var done: Bool?
    public var pinned: Bool?
    public var topic: String?
    public var person: Todo.Person?
    public var record: String?
    public var at: Double?

    public init(title: String? = nil, body: String? = nil, items: [Todo.Item]? = nil, dueOn: String? = nil, dueTime: String? = nil,
                done: Bool? = nil, pinned: Bool? = nil, topic: String? = nil, person: Todo.Person? = nil, record: String? = nil,
                at: Double? = nil) {
        self.title = title
        self.body = body
        self.items = items
        self.dueOn = dueOn
        self.dueTime = dueTime
        self.done = done
        self.pinned = pinned
        self.topic = topic
        self.person = person
        self.record = record
        self.at = at
    }
}

public struct WordRequest: Codable, Sendable {
    public var word: String
    /// name - имя (с заглавной), term - термин.
    public var kind: String?

    public init(word: String, kind: String? = nil) {
        self.word = word
        self.kind = kind
    }
}

public struct SettingsPatch: Codable, Sendable {
    public var selfName: String?
    public var diarize: Bool?
    public var models: [String]?
    public var transcribeNow: Bool?
    public var autoRecord: String?
    /// Папка Obsidian; пустая строка - выгрузку выключить.
    public var vault: String?
    public var assistant: Bool?
    public var llm: String?
    public var summaryNow: Bool?

    public init(selfName: String? = nil, diarize: Bool? = nil, models: [String]? = nil, transcribeNow: Bool? = nil,
                autoRecord: String? = nil, vault: String? = nil, assistant: Bool? = nil, llm: String? = nil, summaryNow: Bool? = nil) {
        self.assistant = assistant
        self.llm = llm
        self.summaryNow = summaryNow
        self.selfName = selfName
        self.diarize = diarize
        self.models = models
        self.transcribeNow = transcribeNow
        self.autoRecord = autoRecord
        self.vault = vault
    }
}

/// Строка новой задачи, разобранная на название и срок: "Позвонить в пятницу" -> "Позвонить", пятница.
public struct DueSplit: Codable, Sendable {
    public var title: String
    public var dueOn: String?
    /// Слова, из которых взят срок.
    public var phrase: String?
}

/// Знакомый голос: сколько отпечатков, по которым он узнаётся.
public struct VoiceInfo: Codable, Sendable, Equatable {
    public var name: String
    public var count: Int
}

/// Папка под наблюдением: новые записи из неё расшифровываются сами.
public struct FolderRequest: Codable, Sendable {
    public var path: String
    /// false - то, что уже лежит, не трогать.
    public var importExisting: Bool?

    public init(path: String, importExisting: Bool? = nil) {
        self.path = path
        self.importExisting = importExisting
    }
}

/// Чат из выгрузок Telegram для окна: что в нём, разбирать ли его и как.
public struct ChatSummary: Codable, Sendable {
    public var id: String
    public var name: String
    public var personal: Bool
    public var decision: ChatInfo.Decision
    public var messages: Int
    public var voices: Int
    public var voiceSeconds: Double
    public var first: Date?
    public var last: Date?
    /// Сколько раз между выгрузками могли пропасть сообщения.
    public var gaps: Int
    public var folder: String?
    public var topic: String?
    /// Вся переписка одним файлом для агента, когда чат разбирается.
    public var text: String?
    /// Кто присылал голосовые: имя в мессенджере и как подписывать голос.
    public var senders: [ChatSender]

    public init(_ c: ChatInfo, text: String?) {
        id = c.id
        name = c.log.name
        personal = c.log.isPersonal
        decision = c.decision
        messages = c.log.messages.count
        voices = c.voices.count
        voiceSeconds = c.voices.compactMap(\.duration).reduce(0, +)
        first = c.log.messages.first?.date
        last = c.log.messages.last?.date
        gaps = c.gaps.count
        folder = c.folder
        topic = c.topic
        self.text = text
        senders = c.voiceSenders.map { ChatSender(from: $0.from, shown: $0.name, name: c.name($0.from, $0.name)) }
    }
}

public struct ChatSender: Codable, Sendable {
    public var from: String
    public var shown: String
    public var name: String
}

public struct ChatsState: Codable, Sendable {
    /// Следит ли программа за папкой выгрузок Telegram Desktop.
    public var watching: Bool
    public var folder: String
    public var chats: [ChatSummary]
}

/// Ответ по чату: поля без значения не меняются, пустая строка папки или темы - убрать.
public struct ChatPatch: Codable, Sendable {
    public var decision: ChatInfo.Decision?
    public var folder: String?
    public var topic: String?
    public var names: [String: String]?
}

public struct WatchRequest: Codable, Sendable {
    public var on: Bool
}

/// Что занимает программа: папки и место на диске, сколько записей и людей.
public struct UsageInfo: Codable, Sendable {
    public var data: String
    public var log: String?
    public var models: UInt64
    /// Остальное в папке данных: записи, индекс, голоса.
    public var other: UInt64
    public var records: Int
    /// Сколько секунд расшифровано.
    public var seconds: Double
    public var people: Int
}

public let version = "0.7.0"
