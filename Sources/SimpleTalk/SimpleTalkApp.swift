import AppKit
import SwiftUI
import UserNotifications
import TalkCore
import TalkEngine

@main
struct SimpleTalkApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Simple Talk", id: "main") {
            Group {
                if let model = delegate.model {
                    MainView()
                        .environment(model)
                        .tint(Theme.ink)
                } else {
                    ContentUnavailableView("Не удалось открыть хранилище", systemImage: "exclamationmark.triangle",
                                           description: Text(delegate.startError ?? ""))
                }
            }
            .frame(minWidth: 860, minHeight: 540)
        }
        .defaultSize(width: 1180, height: 760)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Новая задача") {
                    delegate.model?.newTask()
                    NSApp.activate()
                }
                .keyboardShortcut("n")
            }
            CommandGroup(after: .newItem) {
                Button("Открыть записи...") { delegate.model?.openFiles() }
                    .keyboardShortcut("o")
                Button("Перейти...") { delegate.model?.quickOpen = true }
                    .keyboardShortcut("k")
            }
            CommandMenu("Запись") {
                Button(delegate.model?.call.rec.state == .idle ? "Начать запись созвона" : "Остановить запись") {
                    delegate.model?.call.toggleRecording()
                }
                .keyboardShortcut("r", modifiers: [.command, .option])
                Button("Флажок") { delegate.model?.call.mark() }
                    .keyboardShortcut("m", modifiers: [.command, .option])
                    .disabled(delegate.model?.call.rec.state == .idle)
            }
            CommandGroup(after: .appSettings) {
                Button("Проверить обновления...") { Updates.checkNow(delegate.model) }
                Button("Установить команду simple-talk") { delegate.model?.installCLI() }
            }
        }

        Settings {
            if let model = delegate.model {
                SettingsView().environment(model)
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, ObservableObject, UNUserNotificationCenterDelegate {
    private(set) var model: AppModel?
    private(set) var startError: String?
    private var hotKey: HotKey?
    private var notesKey: HotKey?
    private var sidePanel: SidePanel?
    private var stopping = false

    override init() {
        super.init()
        do {
            model = try AppModel()
        } catch {
            startError = error.localizedDescription
        }
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        guard let model else { return }
        UNUserNotificationCenter.current().delegate = self
        // Оформление можно закрепить: -appearance light|dark в аргументах или в настройках.
        switch UserDefaults.standard.string(forKey: "appearance") {
        case "light": NSApp.appearance = NSAppearance(named: .aqua)
        case "dark": NSApp.appearance = NSAppearance(named: .darkAqua)
        default: break
        }
        Task { await model.start() }
        sidePanel = SidePanel(model: model)
        Updates.daily(model)
        hotKey = HotKey(keyCode: 15, modifiers: [.command, .option, .control]) { [weak model] in
            Task { @MainActor in model?.call.toggleRecording() }
        }
        // ⌃⌥⌘N - плавающий блокнот пометок поверх созвона.
        notesKey = HotKey(keyCode: 45, modifiers: [.command, .option, .control]) { [weak model] in
            Task { @MainActor in model?.notesPanel?.toggle() }
        }
    }

    /// Клик по уведомлению открывает раздел, о котором оно.
    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let open = response.notification.request.content.userInfo["open"] as? String
        await MainActor.run {
            model?.selection = open
            NSApp.activate()
        }
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async
        -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    /// Закрытое окно не закрывает приложение: запись и очередь живут в строке меню.
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
        false
    }

    /// Перед выходом сохраняем идущую запись и останавливаем очередь.
    func applicationShouldTerminate(_ sender: NSApplication) -> NSApplication.TerminateReply {
        guard let model, !stopping else { return .terminateNow }
        stopping = true
        Task {
            await model.shutdown()
            sender.reply(toApplicationShouldTerminate: true)
        }
        return .terminateLater
    }

    /// Звуковые файлы и simple-talk://rec/start?app=Телемост, rec/stop, rec/toggle, rec/pause, rec/mark?note=..., rec/notes, rec/panel, week, open?id=..., ask?q=...; для Shortcuts и Raycast.
    func application(_ application: NSApplication, open urls: [URL]) {
        guard let model else { return }
        // Файлы из Finder ("Открыть с помощью") и брошенные на иконку в Dock.
        let files = urls.filter(\.isFileURL)
        if !files.isEmpty {
            model.add(files)
            NSApp.activate()
        }
        for url in urls where url.scheme == "simple-talk" {
            let c = URLComponents(url: url, resolvingAgainstBaseURL: false)
            let q = { (name: String) in c?.queryItems?.first { $0.name == name }?.value }
            switch (url.host() ?? "") + url.path() {
            case "rec/start": model.call.startRecording(app: q("app"))
            case "rec/stop": model.call.stopRecording()
            case "rec/toggle": model.call.toggleRecording()
            case "rec/pause", "rec/resume": model.call.togglePause()
            case "rec/mark": model.call.mark(q("note") ?? "")
            case "rec/notes": model.notesPanel?.toggle()
            case "rec/panel": sidePanel?.toggle()
            case "week":
                model.selection = Nav.week
                model.helper.makeWeek(fresh: q("fresh") != nil)
                NSApp.activate()
            case "ask":
                model.selection = Nav.ask
                model.helper.ask(q("q") ?? "")
                NSApp.activate()
            case "open":
                if let section = q("section") {
                    model.selection = ["people": Nav.people, "week": Nav.week, "ask": Nav.ask, "promises": Nav.promises, "tasks": Nav.promises,
                                       "calendar": Nav.calendar, "overview": Nav.overview, "live": Nav.live, "topics": Nav.topics,
                                       "trash": Nav.trash][section]
                } else if let person = q("person") {
                    model.selection = Nav.person(person)
                } else if let topic = q("topic") {
                    model.selection = Nav.topic(topic)
                } else if let task = q("task") {
                    model.selection = Nav.task(task)
                } else {
                    model.selection = q("id")
                }
                NSApp.activate()
            default: model.alert = "Не знаю такой команды: \(url.absoluteString)"
            }
        }
    }
}
