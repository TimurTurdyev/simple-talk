import Foundation
import TalkAPI
import TalkCore
import TalkEngine
import TalkRecorder
#if os(Windows)
import WinSDK
#endif

// talk-win          - программа: движок, API на 127.0.0.1 и окно с веб-интерфейсом
// talk-win serve    - то же без окна, адрес для входа печатается
// talk-win serve --parent <pid> - движок окна на Qt: выходит, когда процесс окна закрылся
// talk-win <файлы>  - расшифровать файлы на месте, без API (проверка движка)

// Без консоли (сборка для людей) stderr не открыт: запись не должна ронять программу.
func err(_ s: String) { try? FileHandle.standardError.write(contentsOf: Data((s + "\n").utf8)) }

let args = Array(CommandLine.arguments.dropFirst())
LocalTime.fix()

func transcribe(_ paths: [String]) async throws {
    let models = ProcessInfo.processInfo.environment["TALK_MODELS"].map { $0.split(separator: ",").map(String.init) } ?? ["v3_e2e_rnnt"]
    let calls = Call.group(try Engine.collect(paths).map { URL(fileURLWithPath: $0).standardizedFileURL.path })
    err("uv: \(Exec.find("uv")?.path ?? "нет"), ffmpeg: \(Exec.find("ffmpeg")?.path ?? "нет"), данные: \(Paths.data.path)")
    let worker = Worker()
    worker.refresh()
    let tr = Transcriber(worker: worker)
    if !tr.ready {
        err("ставлю модели")
        let t0 = Date()
        try await tr.install { err($0) }
        err("модели за \(Int(Date().timeIntervalSince(t0))) с")
    }
    for call in calls {
        let t0 = Date()
        let s = Settings(models: models, diarize: ProcessInfo.processInfo.environment["TALK_DIARIZE"] == "1")
        let t = try await tr.transcribe(call, s) { p in
            try? FileHandle.standardError.write(contentsOf: Data((p.total > 0 ? "\r\(p.stage) \(p.done)/\(p.total)   " : "\r\(p.stage)...   ").utf8))
        }
        let out = call.out + ".md"
        try Format.md.render(t).save(to: URL(fileURLWithPath: out))
        err("\n\(out): \(String(format: "%.1f", Date().timeIntervalSince(t0))) с")
    }
}

let windowProfile = Paths.data.appendingPathComponent("window")

/// Окно программы - Edge в режиме приложения со своим профилем: без вкладок и адресной строки,
/// и процесс живёт ровно пока открыто окно. Без расширений и синхронизации: иначе Edge входит
/// в учётную запись Windows, ставит в профиль её расширения, и те открывают рядом свои страницы.
func window(_ url: String) throws -> Process? {
    let env = ProcessInfo.processInfo.environment
    let edge = [env["ProgramFiles(x86)"], env["ProgramFiles"], env["LOCALAPPDATA"]].compactMap { $0 }
        .map { "\($0)\\Microsoft\\Edge\\Application\\msedge.exe" }
        .first { FileManager.default.fileExists(atPath: $0) }
    guard let edge else {
        err("нет Microsoft Edge: откройте в браузере \(url)")
        return nil
    }
    let p = Process()
    p.executableURL = URL(fileURLWithPath: edge)
    p.arguments = ["--app=\(url)", "--user-data-dir=\(windowProfile.path)",
                   "--no-first-run", "--no-default-browser-check", "--disable-background-mode",
                   "--disable-extensions", "--disable-sync"] + windowPlace()
    try p.run()
    return p
}

/// Открыто ли хоть одно окно: Edge держит lockfile в профиле, пока работает, и не даёт его удалить.
/// Запущенный процесс не годится - Edge отдаёт окно уже открытой копии с тем же профилем и выходит.
func windowOpen() -> Bool {
    let lock = windowProfile.appendingPathComponent("lockfile")
    guard FileManager.default.fileExists(atPath: lock.path) else { return false }
    // Удалился - значит, остался от Edge, выключенного вместе с компьютером.
    return (try? FileManager.default.removeItem(at: lock)) == nil
}

/// Окно - по рабочей области экрана без панели задач: при масштабе 200-250% фиксированные 1280x860 вылезают за экран.
/// Программа без учёта масштаба, поэтому Windows отдаёт область в тех же единицах, что ждёт --window-size.
func windowPlace() -> [String] {
    #if os(Windows)
    var area = RECT()
    guard SystemParametersInfoW(UINT(SPI_GETWORKAREA), 0, &area, 0) != false else { return ["--window-size=1280,860"] }
    let w = Int(area.right - area.left), h = Int(area.bottom - area.top)
    let width = min(1280, w * 9 / 10), height = min(860, h * 9 / 10)
    let x = Int(area.left) + (w - width) / 2, y = Int(area.top) + (h - height) / 2
    return ["--window-size=\(width),\(height)", "--window-position=\(x),\(y)"]
    #else
    return ["--window-size=1280,860"]
    #endif
}

/// Жив ли процесс окна, запустившего движок. Ручка держится открытой, чтобы номер не достался другому процессу.
final class Parent: @unchecked Sendable {
    #if os(Windows)
    private let handle: HANDLE?

    init(_ pid: Int32) {
        handle = OpenProcess(DWORD(SYNCHRONIZE), false, DWORD(pid))
    }

    var alive: Bool {
        guard let handle else { return false }
        return WaitForSingleObject(handle, 0) == DWORD(WAIT_TIMEOUT)
    }
    #else
    private let pid: Int32

    init(_ pid: Int32) {
        self.pid = pid
    }

    var alive: Bool { kill(pid, 0) == 0 || errno == EPERM }
    #endif
}

#if os(Windows)
/// Запись созвона для окна на Windows: созвон, замеченный по микрофону, пишется с его названием и кончается вместе с ним.
struct WatchedRecorder: RecorderControl {
    let bridge: RecorderBridge
    let calls: CallWatch
    let options: EngineOptions

    func start(app: String?) async throws { try await calls.record(app) }

    /// Выключено "расшифровывать сразу" - запись ждёт в списке, пока её не расшифруют вручную.
    func stop(transcribe: Bool) async throws -> RecStopResponse {
        try await bridge.stop(transcribe: transcribe && options.current.transcribeNow)
    }

    func pause() async throws { try await bridge.pause() }
    func resume() async throws { try await bridge.resume() }
    func mark(_ note: String) async throws { try await bridge.mark(note) }
    func note(_ text: String) async throws { try await bridge.note(text) }
    func status() async -> RecorderStatus { await bridge.status() }
    func apps() async throws -> [AudioApp] { try await bridge.apps() }
    var detects: Bool { true }
}
#endif

func host(open: Bool, parent: Parent? = nil) async throws {
    // Второй запуск только открывает окно уже работающей программы.
    if let addr = LocalAddress.read(), (try? await addr.client.get(ServerStatus.self, "/status")) != nil {
        let url = "http://127.0.0.1:\(addr.port)/login?t=\(addr.token)"
        if open { _ = try window(url) } else { print(url) }
        return
    }
    let engine = try Engine()
    engine.transcriber.worker.refresh()
    let options = EngineOptions()
    engine.me.value = options.current.selfName
    // Модель текста - сервер GGUF дочерним процессом; без помощника "Спросить" ищет по смыслу.
    let llm = LLMServer(binaries: LLMServer.binaries())
    engine.transcriber.llm.value = llm
    let model: @Sendable () -> String = { options.current.assistant ? options.current.llm : "" }
    let helper = HelperSetup(model: model)
    let assistant = Assistant(engine: engine, llm: llm, searchOnly: { !options.current.assistant },
                              autoSummary: { options.current.summaryNow }, model: model)
    // Записи с телефона ложатся во входящую папку, её разбирает тот же наблюдатель папок, что и на Маке.
    let phone = PhoneInbox(engine: engine, assistant: assistant) { options.current.record }
    let watcher = FolderWatcher(engine: engine) { options.current.record }
    let vault = VaultSync(engine: engine) { options.current.vaultFolder }
    let chats = ChatWatcher(engine: engine) { options.current.record }
    let recorder = CallRecorder(engine: engine) { options.current.models }
    #if os(Windows)
    let calls = CallWatch(recorder: recorder, bus: engine.bus, mode: { options.current.autoRecord },
                          transcribeNow: { options.current.transcribeNow }, users: MicUsers.current)
    let control: RecorderControl? = WatchedRecorder(bridge: RecorderBridge(recorder: recorder), calls: calls, options: options)
    #else
    // Записи созвона на Linux пока нет: без неё окно не показывает кнопку.
    let control: RecorderControl? = nil
    #endif
    let api = API(engine: engine, recorder: control, assistant: assistant, phone: phone, options: options, watcher: watcher, vault: vault,
                  chats: chats, helper: helper)
    let token = LocalAddress.newToken()
    let web = WebUI.source.map(WebUI.init)
    if web == nil { err("нет папки web: окно будет пустым, API работает") }
    let handler: APIServer.Handler = web.map { $0.wrap(api.handle) } ?? api.handle
    let port = UInt16(ProcessInfo.processInfo.environment["SIMPLE_TALK_PORT"] ?? "") ?? 0
    let server = APIServer(port: port, token: token, spool: Paths.data.appendingPathComponent("spool"), handler: handler)
    try server.start()
    let addr = LocalAddress(port: server.port, token: token)
    try addr.write()
    defer { try? FileManager.default.removeItem(at: LocalAddress.file) }
    try await engine.queue.start()
    await watcher.add(phone.inbox, importExisting: true)
    await watcher.start()
    await chats.start()
    // Сеть слушаем, только когда телефон уже подключали: иначе брандмауэр спросит о доступе при первом же запуске.
    if await !phone.devices.isEmpty {
        do {
            try await phone.start()
        } catch {
            err("приём с телефона не запустился: \(error.localizedDescription)")
        }
    }
    #if os(Windows)
    await calls.start()
    #endif
    await vault.poke(after: .zero)
    let events = engine.bus.subscribe()
    Task {
        for await e in events {
            if [.record, .deleted, .todos].contains(e.kind) { await vault.poke() }
            guard let id = e.id else { continue }
            if e.kind == .record, e.status == .done { await assistant.enqueue(id) }
            if e.kind == .deleted { await assistant.forget(id) }
        }
    }
    Task.detached(priority: .utility) {
        // Запись созвона оборвалась (выключили компьютер, упало окно) - склеиваем то, что успело записаться.
        await recorder.recover()
        engine.refreshGuesses()
        engine.fillWords()
        _ = engine.fillTopicPeople()
        await engine.purgeTrash()
        if options.current.assistant { await helper.prepare() }
        await assistant.catchUp()
    }
    let url = "http://127.0.0.1:\(server.port)/login?t=\(token)"
    err("данные: \(Paths.data.path)")
    if open, let p = try window(url) {
        // Пока Edge не занял профиль, смотрим на сам процесс, дальше - на профиль.
        var opened = false
        while true {
            try await Task.sleep(for: .seconds(1))
            if windowOpen() { opened = true } else if opened || !p.isRunning { break }
        }
    } else if let parent {
        // Движок окна на Qt: закрывается вместе с окном, даже если окно упало.
        print(url)
        while parent.alive { try await Task.sleep(for: .seconds(1)) }
    } else {
        print(url)
        while true { try await Task.sleep(for: .seconds(3600)) }
    }
    #if os(Windows)
    await calls.stop()
    #endif
    if await recorder.current.state != .idle { _ = try? await recorder.stop() }
    await phone.stop()
    await watcher.stop()
    await chats.stop()
    await assistant.shutdown()
    await llm.shutdown()
    await engine.queue.stop()
    server.stop()
}

switch args.first {
case nil: try await host(open: true)
case "serve":
    let pid = args.firstIndex(of: "--parent").flatMap { $0 + 1 < args.count ? Int32(args[$0 + 1]) : nil }
    try await host(open: false, parent: pid.map(Parent.init))
default: try await transcribe(args)
}
