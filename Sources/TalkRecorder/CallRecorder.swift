import Foundation
#if canImport(ScreenCaptureKit)
import ScreenCaptureKit
#endif
import TalkCore
import TalkEngine

/// Запись созвона: две дорожки, пауза, отметки; после остановки - m4a и сразу в очередь на расшифровку.
/// Уровни и время уходят событиями recorder раз в 100 мс.
public actor CallRecorder {
    private let engine: Engine
    private let root: URL
    private var capture: Capture?
    private var dir: URL?
    private var session: Session?
    private var status = RecorderStatus()
    private var ticker: Task<Void, Never>?
    private var ticks = 0
    private var silent = 0
    /// Модели из настроек: запись созвона расшифровывается так же, как добавленные файлы.
    private let models: @Sendable () -> [String]

    public init(engine: Engine, root: URL = Paths.recordings, models: @escaping @Sendable () -> [String] = { Settings().models }) {
        self.engine = engine
        self.root = root
        self.models = models
    }

    public var current: RecorderStatus { status }

    /// Приложения, чей звук можно писать отдельно: название и bundle id.
    public func apps() async throws -> [(name: String, bundleID: String)] {
        #if os(macOS)
        try await Capture.apps().map { ($0.applicationName, $0.bundleIdentifier) }
        #else
        []
        #endif
    }

    /// label - чей созвон, когда звук пишется весь (Windows): попадает в название записи.
    public func start(app: String?, label: String? = nil) async throws {
        guard capture == nil else { throw RecorderError.busy }
        let started = Date()
        let dir = root.appendingPathComponent(Session.name(started), isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        set(RecorderStatus(state: .starting))
        let cap: Capture
        let name: String
        do {
            cap = try Capture(dir: dir) { [weak self] message in
                Task { await self?.failed(message) }
            }
            let captured = try await cap.start(app: app)
            name = captured.isEmpty ? label ?? "" : captured
        } catch {
            try? FileManager.default.removeItem(at: dir)
            let message = Self.explain(error)
            set(RecorderStatus(error: message))
            throw RecorderError.permission(message)
        }
        let s = Session(started: started, app: name, marks: [], saved: false)
        try s.save(dir)
        await engine.queue.hold(true)
        capture = cap
        self.dir = dir
        session = s
        set(RecorderStatus(state: .recording, app: name))
        ticks = 0
        ticker = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(100))
                await self?.tick()
            }
        }
    }

    public func pause() throws {
        guard let capture, status.state == .recording else { throw RecorderError.notRecording }
        capture.setPaused(true)
        status.state = .paused
        publish()
    }

    public func resume() throws {
        guard let capture, status.state == .paused else { throw RecorderError.notRecording }
        capture.setPaused(false)
        status.state = .recording
        publish()
    }

    /// Отметка в текущем месте записи.
    public func mark(_ note: String) throws {
        guard let capture, let dir, var s = session else { throw RecorderError.notRecording }
        s.marks.append(Mark(at: capture.elapsed(), note: note.trimmingCharacters(in: .whitespacesAndNewlines), id: UUID().uuidString))
        try s.save(dir)
        session = s
    }

    /// Пометки идущей записи: что пользователь пишет по ходу созвона.
    public var notes: [Note] { session?.notes ?? [] }

    /// Флажок, поставленный по ошибке, убирается; подписанный становится пометкой на том же месте.
    public func removeMark(at: Double) throws {
        guard let dir, var s = session else { throw RecorderError.notRecording }
        s.marks.removeAll { $0.at == at }
        try s.save(dir)
        session = s
    }

    public func signMark(at: Double, text: String) throws {
        guard let dir, var s = session, let m = s.marks.first(where: { $0.at == at }) else { throw RecorderError.notRecording }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty else { return }
        s.marks.removeAll { $0.at == at }
        s.notes.append(Note(id: m.id ?? UUID().uuidString, at: at, text: t))
        try s.save(dir)
        session = s
    }
    public var marks: [Mark] { session?.marks ?? [] }

    /// Пометка в текущем месте записи; секунда - когда её начали писать (started), иначе сейчас.
    @discardableResult
    public func note(_ text: String, startedAt: Double? = nil) throws -> Note {
        guard let capture, let dir, var s = session else { throw RecorderError.notRecording }
        let n = Note(at: startedAt ?? capture.elapsed(), text: text.trimmingCharacters(in: .whitespacesAndNewlines))
        s.notes.append(n)
        try s.save(dir)
        session = s
        return n
    }

    /// Секунда записи прямо сейчас: от неё считается время пометки, которую начали набирать.
    public var elapsed: Double? { capture?.elapsed() }

    public func editNote(_ id: String, text: String) throws {
        guard let dir, var s = session, let i = s.notes.firstIndex(where: { $0.id == id }) else { return }
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { s.notes.remove(at: i) } else { s.notes[i].text = t }
        try s.save(dir)
        session = s
    }

    /// Перенос пометки на другую секунду; nil - без времени.
    public func moveNote(_ id: String, at: Double?) throws {
        guard let dir, var s = session, let i = s.notes.firstIndex(where: { $0.id == id }) else { return }
        s.notes[i].at = at
        try s.save(dir)
        session = s
    }

    /// Останавливает, склеивает в m4a и ставит в очередь (или оставляет нерасшифрованной, если transcribe = false).
    /// Возвращает файл и запись; пустая запись не сохраняется.
    public func stop(transcribe: Bool = true) async throws -> (file: URL?, record: Record?) {
        guard let capture, let dir, let session else { throw RecorderError.notRecording }
        ticker?.cancel()
        ticker = nil
        status.state = .saving
        publish()
        await capture.stop()
        self.capture = nil
        self.dir = nil
        self.session = nil
        await engine.queue.hold(false)
        defer { set(RecorderStatus()) }
        return try await save(dir, session, transcribe: transcribe)
    }

    /// Доделывает записи, которые оборвались (приложение упало или Мак выключился): склеивает и ставит в очередь.
    @discardableResult
    public func recover() async -> [Record] {
        var out: [Record] = []
        for dir in Session.unfinished(in: root) where dir.lastPathComponent != self.dir?.lastPathComponent {
            let s = Session.load(dir) ?? Session(started: Self.date(dir) ?? Date(), app: "", marks: [], notes: [], saved: false)
            if let r = try? await save(dir, s).record { out.append(r) }
        }
        return out
    }

    private func save(_ dir: URL, _ s: Session, transcribe: Bool = true) async throws -> (file: URL?, record: Record?) {
        let out = dir.appendingPathComponent(Session.name(s.started) + ".m4a")
        guard let file = try await Mixer.mix(dir, to: out) else {
            try? FileManager.default.removeItem(at: dir)
            return (nil, nil)
        }
        let (rec, created) = try engine.store.create(Call(files: [file.path]), settings: Settings(models: models(), stereo: true, diarize: Worker.appleSilicon))
        let r = try engine.update(rec.id) { r in
            if created { r.title = s.title }
            r.recorded = s.started
            r.marks = s.marks
            r.notes = s.notes
        }
        var done = s
        done.saved = true
        try done.save(dir)
        for raw in ["mic.f32", "sys.f32"] {
            try? FileManager.default.removeItem(at: dir.appendingPathComponent(raw))
        }
        if created && !transcribe {
            try? await engine.queue.cancel(rec.id)
        } else {
            await engine.queue.poke()
        }
        return (file, r)
    }

    private func tick() {
        guard let capture else { return }
        let l = capture.levels()
        status.mic = l.mic
        status.system = l.sys
        status.elapsed = l.elapsed
        status.notes = session?.notes.count ?? 0
        status.marks = session?.marks.count ?? 0
        ticks += 1
        // Живой микрофон шумит хотя бы чуть-чуть; ровная тишина полминуты - пишется не то устройство.
        silent = status.state == .recording && l.mic < 0.002 ? silent + 1 : 0
        status.hint = silent >= 300 ? "Микрофон молчит уже \(silent / 10) с: проверьте, какой микрофон выбран в системе" : nil
        // Поток жив, а звука нет: без этого запись молча стоит на 0:00.
        if ticks == 30, l.elapsed == 0 {
            let d = capture.diagnostics()
            Log.error("запись", "за 3 с не пришло звука: \(d)")
            status.error = "Звук не приходит (\(d)). Проверьте разрешения на микрофон и запись звука в Конфиденциальности."
        }
        publish()
    }

    /// Поток остановился сам (отозвали разрешение, пропал звук): сохраняем что есть.
    private func failed(_ message: String) async {
        guard capture != nil else { return }
        status.error = message
        publish()
        if message.hasPrefix("частота") { return }
        _ = try? await stop()
        set(RecorderStatus(error: message))
    }

    private func set(_ s: RecorderStatus) {
        status = s
        publish()
    }

    private func publish() {
        engine.bus.publish(Event(kind: .recorder, recorder: status))
    }

    static func date(_ dir: URL) -> Date? {
        let parts = dir.lastPathComponent.split(whereSeparator: { $0 == "-" || $0 == "_" }).compactMap { Int($0) }
        guard parts.count == 6 else { return nil }
        return Calendar.current.date(from: DateComponents(year: parts[0], month: parts[1], day: parts[2],
                                                          hour: parts[3], minute: parts[4], second: parts[5]))
    }

    /// Понятный текст вместо системной ошибки ScreenCaptureKit, когда нет разрешения.
    static func explain(_ error: Error) -> String {
        #if os(macOS)
        let ns = error as NSError
        if ns.domain == SCStreamErrorDomain && ns.code == SCStreamError.userDeclined.rawValue {
            return "нет разрешения: Системные настройки -> Конфиденциальность и безопасность -> "
                + "Запись экрана и системного звука, включите SimpleTalk"
        }
        #endif
        return error.localizedDescription
    }
}
