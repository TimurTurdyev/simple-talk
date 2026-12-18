import Foundation
import Synchronization

/// Состояние записи созвона для окна, строки меню и API.
public struct RecorderStatus: Codable, Sendable, Equatable {
    public enum State: String, Codable, Sendable { case idle, starting, recording, paused, saving }

    public var state: State
    /// Секунд записано, без пауз.
    public var elapsed: Double
    /// Пиковые уровни за последние 100 мс, 0...1.
    public var mic: Float
    public var system: Float
    /// Чей звук пишем: пусто - весь звук системы.
    public var app: String
    public var error: String?
    /// Предупреждение, которое не останавливает запись: например, микрофон давно молчит.
    public var hint: String?
    /// Сколько пометок и флажков: по ним окно узнаёт, что их добавили из другого места (CLI, Shortcuts).
    public var notes = 0
    public var marks = 0

    public init(state: State = .idle, elapsed: Double = 0, mic: Float = 0, system: Float = 0, app: String = "", error: String? = nil) {
        self.state = state
        self.elapsed = elapsed
        self.mic = mic
        self.system = system
        self.app = app
        self.error = error
    }
}

/// Приём записей с телефона: идёт ли, сколько принято, что сейчас приходит.
public struct PhoneSync: Codable, Sendable, Equatable {
    public var device = ""
    public var active = false
    /// Принято новых файлов в этом заходе и сколько телефон обещал прислать (0 - не сказал).
    public var received = 0
    public var expected = 0
    /// Файл, который приходит сейчас: имя и сколько байт из скольких.
    public var file = ""
    public var bytes = 0
    public var total = 0
    public var finished: Date?
    public var error: String?

    public init(device: String = "", active: Bool = false) {
        self.device = device
        self.active = active
    }
}

/// Что произошло: смена состояния записи, ход расшифровки, запись созвона, приём с телефона.
public struct Event: Codable, Sendable, Equatable {
    public enum Kind: String, Codable, Sendable {
        /// Запись появилась, изменилась или сменила состояние.
        case record
        case deleted
        case progress
        case recorder
        case phone
        /// Звонок на телефоне начался, дополнился или кончился.
        case call
        /// Свои задачи поменялись с телефона.
        case todos
        /// Пришла выгрузка переписки или поменялся чат.
        case chats
        /// Другое приложение на компьютере взяло или отпустило микрофон: созвон начался или кончился.
        case detected
    }

    public var kind: Kind
    public var id: String?
    public var status: Status?
    public var error: String?
    public var progress: JobProgress?
    public var recorder: RecorderStatus?
    public var phone: PhoneSync?
    public var call: PhoneCall?
    public var detected: DetectedCall?

    public init(kind: Kind, id: String? = nil, status: Status? = nil, error: String? = nil,
                progress: JobProgress? = nil, recorder: RecorderStatus? = nil, phone: PhoneSync? = nil, call: PhoneCall? = nil,
                detected: DetectedCall? = nil) {
        self.kind = kind
        self.id = id
        self.status = status
        self.error = error
        self.progress = progress
        self.recorder = recorder
        self.phone = phone
        self.call = call
        self.detected = detected
    }
}

/// Созвон в другом приложении, замеченный по микрофону.
public struct DetectedCall: Codable, Sendable, Equatable {
    /// По нему запись созвона просят начать: POST /rec/start {"app"}.
    public var app: String
    public var name: String
    /// true - созвон идёт, false - приложение отпустило микрофон.
    public var active: Bool
    /// Запись началась сама (autoRecord: auto).
    public var recording = false
    /// Запись остановилась сама вместе с созвоном и ушла в очередь.
    public var record: String?

    public init(app: String, name: String, active: Bool, recording: Bool = false, record: String? = nil) {
        self.app = app
        self.name = name
        self.active = active
        self.recording = recording
        self.record = record
    }
}

/// Раздаёт события подписчикам. Медленный подписчик теряет старые события, а не тормозит остальных.
public final class EventBus: Sendable {
    private let subs = Mutex<[UUID: AsyncStream<Event>.Continuation]>([:])

    public init() {}

    public func subscribe() -> AsyncStream<Event> {
        let id = UUID()
        let (stream, cont) = AsyncStream<Event>.makeStream(bufferingPolicy: .bufferingNewest(256))
        subs.withLock { $0[id] = cont }
        cont.onTermination = { [weak self] _ in
            _ = self?.subs.withLock { $0.removeValue(forKey: id) }
        }
        return stream
    }

    public func publish(_ e: Event) {
        for c in subs.withLock({ Array($0.values) }) {
            c.yield(e)
        }
    }
}
