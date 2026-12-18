import Foundation
import Observation
import ServiceManagement
import TalkAPI
import TalkEngine

/// Откуда приходят записи сами: папки под наблюдением и приём с телефона по сети и кабелю.
@MainActor @Observable
final class SourcesModel {
    @ObservationIgnored unowned let app: AppModel
    let watcher: FolderWatcher
    let chatWatcher: ChatWatcher
    let phone: PhoneInbox
    private(set) var watched: [URL] = []
    /// Переписки из выгрузок Telegram; ждущие ответа - с decision ask.
    private(set) var chats: [ChatInfo] = []
    private(set) var chatWatchOn = true
    private(set) var phoneOn = UserDefaults.standard.bool(forKey: "phoneInbox")
    private(set) var phoneCode: String?
    private(set) var phoneDevices: [PhoneInbox.Device] = []
    /// Приём с телефона: идёт или чем кончился последний заход.
    private(set) var phoneSync: PhoneSync?
    private(set) var phonePort: UInt16?

    init(app: AppModel, watcher: FolderWatcher, chatWatcher: ChatWatcher, phone: PhoneInbox) {
        self.app = app
        self.watcher = watcher
        self.chatWatcher = chatWatcher
        self.phone = phone
    }

    func start() async {
        await watcher.add(phone.inbox, importExisting: true)
        await watcher.start()
        reloadChats()
        chatWatchOn = await chatWatcher.enabled
        await chatWatcher.start()
        await refreshWatched()
        if phoneOn { await startPhone() }
        refreshPhones()
    }

    func shutdown() async {
        await watcher.stop()
        await chatWatcher.stop()
        await phone.stop()
    }

    func handle(_ s: PhoneSync) {
        phoneSync = s
    }

    // MARK: папки

    func watch(_ folder: URL, importExisting: Bool) {
        Task {
            await watcher.add(folder, importExisting: importExisting)
            await refreshWatched()
        }
    }

    func unwatch(_ folder: URL) {
        Task {
            await watcher.remove(folder)
            await refreshWatched()
        }
    }

    /// Папка приёма с телефона под наблюдением всегда, в списке её не показываем.
    private func refreshWatched() async {
        watched = await watcher.watched.filter { $0 != phone.inbox.standardizedFileURL }
    }

    // MARK: переписки

    var waitingChats: [ChatInfo] { chats.filter { $0.decision == .ask } }

    func reloadChats() {
        chats = app.engine.chats.all
    }

    func setChatWatch(_ on: Bool) {
        chatWatchOn = on
        Task {
            await chatWatcher.setEnabled(on)
            if on { await chatWatcher.scan() }
        }
    }

    /// Ответ по чату вместе с тем, что выбрали в окне: имена отправителей, тема, папка для агента.
    func decide(_ key: String, _ decision: ChatInfo.Decision, names: [String: String] = [:], topic: String?? = nil, folder: String?? = nil) {
        let engine = app.engine, settings = app.defaults
        Task {
            do {
                try engine.setChat(key, folder: folder, topic: topic, names: names)
                if engine.chats.get(key)?.decision != decision { try await engine.decideChat(key, decision, settings: settings) }
            } catch {
                app.fail(error)
            }
            reloadChats()
        }
    }

    // MARK: телефон

    func setPhone(_ on: Bool) {
        UserDefaults.standard.set(on, forKey: "phoneInbox")
        phoneOn = on
        Task {
            if on {
                await startPhone()
            } else {
                await phone.stop()
                phonePort = nil
                phoneCode = nil
            }
        }
    }

    private func startPhone() async {
        do {
            try await phone.start()
            phonePort = await phone.waitReady()
        } catch {
            app.alert = "Приём с телефона не запустился: \(error.localizedDescription)"
            phoneOn = false
        }
    }

    func newPhoneCode() {
        Task { phoneCode = await phone.newCode() }
    }

    func forget(_ device: PhoneInbox.Device) {
        Task {
            await phone.forget(device)
            phoneDevices = await phone.devices
        }
    }

    func refreshPhones() {
        Task {
            phoneDevices = await phone.devices
            // Первый сопряжённый телефон: дальше всё должно работать само, в том числе после перезагрузки.
            if !phoneDevices.isEmpty, !UserDefaults.standard.bool(forKey: "loginAsked") {
                UserDefaults.standard.set(true, forKey: "loginAsked")
                if !launchAtLogin { setLaunchAtLogin(true) }
            }
        }
    }

    // MARK: запуск при входе

    /// Запуск при входе в систему: без него после перезагрузки Мака телефону некуда отправлять записи.
    var launchAtLogin: Bool {
        SMAppService.mainApp.status == .enabled
    }

    func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
        } catch {
            app.alert = "Не удалось \(on ? "включить" : "выключить") запуск при входе: \(error.localizedDescription)"
        }
    }
}
