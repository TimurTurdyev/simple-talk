import AppKit
import Foundation
import TalkAPI
import TalkEngine

/// Проверка новой версии по latest.json на simple-talk.ru. Только этот файл и только по просьбе:
/// пунктом меню или раз в день, если пользователь включил это в настройках.
enum Updates {
    // Другой адрес задается только при сборке пробной копии (UPDATE_MANIFEST в build-app.sh).
    static let manifest = (Bundle.main.object(forInfoDictionaryKey: "SimpleTalkUpdateManifest") as? String).flatMap(URL.init(string:))
        ?? URL(string: "https://simple-talk.ru/dl/simple-talk/latest.json")!
    static let page = URL(string: "https://simple-talk.ru")!

    struct Latest: Decodable {
        var version: String
        var notes: [String]?
        var url: URL?
        var sha256: String?
        var signature: String?
    }

    @MainActor private static var installing = false

    /// Новая версия, если она есть; nil - у вас последняя.
    static func check() async throws -> Latest? {
        var req = URLRequest(url: manifest, cachePolicy: .reloadIgnoringLocalCacheData, timeoutInterval: 15)
        req.setValue("SimpleTalk/\(TalkAPI.version)", forHTTPHeaderField: "User-Agent")
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
        let latest = try JSONDecoder().decode(Latest.self, from: data)
        return newer(latest.version, than: TalkAPI.version) ? latest : nil
    }

    /// Сравнение версий вида 0.3.10 и 0.4.0 по числам.
    static func newer(_ a: String, than b: String) -> Bool {
        let pa = a.split(separator: ".").map { Int($0) ?? 0 }, pb = b.split(separator: ".").map { Int($0) ?? 0 }
        for i in 0..<max(pa.count, pb.count) {
            let x = i < pa.count ? pa[i] : 0, y = i < pb.count ? pb[i] : 0
            if x != y { return x > y }
        }
        return false
    }

    /// Проверка по пункту меню: ответ показывается всегда.
    @MainActor
    static func checkNow(_ model: AppModel?) {
        Task {
            do {
                if let l = try await check() {
                    offer(l, model)
                } else {
                    model?.alert = "У вас последняя версия: \(TalkAPI.version)"
                }
            } catch {
                model?.alert = "Не удалось проверить обновления: \(error.localizedDescription)"
            }
        }
    }

    /// Фоновая проверка раз в сутки, если включена; молчит, когда новой версии нет.
    @MainActor
    static func daily(_ model: AppModel?) {
        let d = UserDefaults.standard
        guard d.bool(forKey: "checkUpdates") else { return }
        if let last = d.object(forKey: "updatesCheckedAt") as? Date, Date().timeIntervalSince(last) < 86400 { return }
        d.set(Date(), forKey: "updatesCheckedAt")
        Task {
            if let l = try? await check() { offer(l, model) }
        }
    }

    @MainActor
    private static func offer(_ l: Latest, _ model: AppModel?) {
        let a = NSAlert()
        a.messageText = "Вышла версия \(l.version)"
        a.informativeText = (l.notes ?? []).map { "- " + $0 }.joined(separator: "\n")
            + "\n\nОбновление скачается, приложение перезапустится само. Записи и настройки останутся."
        a.addButton(withTitle: "Обновить")
        a.addButton(withTitle: "Позже")
        a.addButton(withTitle: "Открыть страницу")
        switch a.runModal() {
        case .alertFirstButtonReturn: install(l, model)
        case .alertThirdButtonReturn: NSWorkspace.shared.open(page)
        default: break
        }
    }

    /// Скачать, проверить, подменить себя и открыться заново. Не посреди записи и расшифровки: выход их прервёт.
    @MainActor
    private static func install(_ l: Latest, _ model: AppModel?) {
        guard !installing else {
            tell("Обновление уже скачивается.")
            return
        }
        guard let url = l.url, let sha = l.sha256, let signature = l.signature else {
            tell("Не удалось обновиться: в описании версии \(l.version) нет ссылки, суммы или подписи архива.")
            return
        }
        if let busy = busy(model) {
            tell("Сейчас идёт \(busy). Обновите, когда она закончится: Simple Talk -> Проверить обновления.")
            return
        }
        installing = true
        Task {
            defer { installing = false }
            do {
                let (file, resp) = try await URLSession.shared.download(from: url)
                defer { try? FileManager.default.removeItem(at: file) }
                guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
                let app = Bundle.main.bundleURL
                try await Updater.install(zip: file, sha256: sha, signature: signature, version: l.version, over: app)
                // Пока качался архив, могли начать запись или загрузку: выход их прервал бы или завис.
                if let busy = busy(model) {
                    tell("Версия \(l.version) поставлена. Перезапустите Simple Talk, когда закончится \(busy).")
                    return
                }
                // Открыть новую версию, когда эта закроется: две сразу поделили бы порт телефона и сокет.
                // open запускает через LaunchServices без нашего окружения, папку данных передаем явно.
                let pid = ProcessInfo.processInfo.processIdentifier
                let data = ProcessInfo.processInfo.environment["SIMPLE_TALK_DATA"].map { ["--env", "SIMPLE_TALK_DATA=\($0)"] } ?? []
                try Exec.detach("sh", ["-c", "while kill -0 \(pid) 2>/dev/null; do sleep 0.3; done; open \"$@\"", "sh"] + data + [app.path])
                // Не из задачи: внутри блока главной очереди выход с terminateLater ждал бы shutdown вечно.
                RunLoop.main.perform { NSApp.terminate(nil) }
            } catch Updater.Failure.signature {
                tell("Не удалось обновиться: \(Updater.Failure.signature.localizedDescription).")
            } catch {
                tell("Не удалось обновиться: \(error.localizedDescription). Новая версия есть на странице simple-talk.ru.")
            }
        }
    }

    /// Что прервал бы перезапуск. Пока качаются модели, выход ждет загрузку и новая версия не открылась бы.
    @MainActor
    private static func busy(_ model: AppModel?) -> String? {
        if model?.call.recording == true { return "запись" }
        if model?.engine.queue.progress != nil { return "расшифровка" }
        if model?.installing == true || model?.helper.downloading != nil { return "загрузка моделей" }
        return nil
    }

    /// Ответ на "Обновить" отдельным окном: главное окно может быть закрыто.
    @MainActor
    private static func tell(_ text: String) {
        let a = NSAlert()
        a.messageText = text
        a.runModal()
    }
}
