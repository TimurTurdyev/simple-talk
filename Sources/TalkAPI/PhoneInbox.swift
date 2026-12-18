#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
#if canImport(Network)
import Network
#endif
#if canImport(os)
import os
#endif
import TalkCore
import TalkEngine

/// Приём записей с телефона по домашней сети (протокол - docs/phone-sync.md обёртки).
/// Файлы ложатся во входящую папку, дальше их берёт FolderWatcher, как любую другую наблюдаемую папку.
public actor PhoneInbox {
    /// Звонки, которые сейчас идут на телефонах: call_id -> что о них известно.
    private var calls: [String: PhoneCall] = [:]
    private let assistant: Assistant?
    /// Вопросы с телефона: id, на которые помощник ещё отвечает, и готовые ответы.
    private var asking: Set<String> = []
    private var answers: [String: Result<Data, Error>] = [:]
    public struct Device: Codable, Sendable, Identifiable {
        public var name: String
        public var tokenHash: String
        public var paired: Date
        /// Последний запрос с телефона и шёл ли он по кабелю (adb reverse приходит с localhost).
        public var seen: Date?
        public var cable: Bool?
        public var id: String { tokenHash }
    }

    struct State: Codable {
        var devices: [Device] = []
        /// Постоянный id этого Мака: по нему телефон узнаёт свой Мак, даже если его переименовали.
        var id: String = UUID().uuidString.lowercased()
    }

    private let engine: Engine
    public nonisolated let inbox: URL
    private let stateFile: URL
    /// Настройки расшифровки, как у наблюдателя папок: с ними запись заводится по просьбе телефона.
    private let settings: @Sendable () -> Settings
    private var state = State()
    /// Остановить приём: закрыть слушающий сокет и снять объявление в сети.
    private var listener: (@Sendable () -> Void)?
    private var code: (value: String, until: Date, misses: Int)?
    public private(set) var port: UInt16?
    private var sync = PhoneSync()
    private var syncIdle: Task<Void, Never>?

    public init(engine: Engine, inbox: URL = Paths.data.appendingPathComponent("inbox", isDirectory: true),
                stateFile: URL = Paths.data.appendingPathComponent("phones.json"), assistant: Assistant? = nil,
                settings: @escaping @Sendable () -> Settings = { Settings() }) {
        self.engine = engine
        self.assistant = assistant
        self.settings = settings
        self.inbox = inbox
        self.stateFile = stateFile
        if let data = try? Data(contentsOf: stateFile), let s = try? JSONDecoder.iso.decode(State.self, from: data) {
            state = s
        } else {
            // id Мака должен пережить перезапуск с первого же раза.
            try? JSONEncoder.iso.encode(state).write(to: stateFile, options: .atomic)
        }
    }

    public var devices: [Device] { state.devices }
    public var running: Bool { listener != nil }

    /// Постоянный порт: по нему телефон находит Мак и через кабель (adb reverse), и по сети без mDNS.
    public static let defaultPort: UInt16 = 47812

    #if canImport(Network)
    public static let socketsOnly = false
    public static var computerName: String { Host.current().localizedName ?? "Mac" }
    #else
    public static let socketsOnly = true
    /// Foundation на Windows вместо имени компьютера отдаёт "localhost".
    public static var computerName: String {
        let host = ProcessInfo.processInfo.hostName
        guard host == "localhost" else { return host }
        let env = ProcessInfo.processInfo.environment
        return env["COMPUTERNAME"] ?? env["HOSTNAME"] ?? host
    }
    #endif

    /// Начинает слушать сеть и объявляет себя через Bonjour (на Windows - через DNS-SD системы). port 0 - выбрать свободный;
    /// loopback - только 127.0.0.1 и без объявления (для проверок). sockets - свой сокет вместо Network.framework.
    public func start(port: UInt16 = PhoneInbox.defaultPort, name: String = PhoneInbox.computerName, loopback: Bool = false,
                      sockets: Bool = PhoneInbox.socketsOnly) throws {
        guard listener == nil else { return }
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        if sockets {
            try startSockets(port: port, name: name, loopback: loopback)
        } else {
            #if canImport(Network)
            try startNW(port: port, name: name, loopback: loopback)
            #endif
        }
        startUSB()
    }

    /// Постоянный порт занят - слушаем любой свободный: по сети телефон найдёт компьютер через mDNS.
    private func startSockets(port: UInt16, name: String, loopback: Bool) throws {
        let s: Socket, got: UInt16
        do {
            (s, got) = try Socket.listen(port: port, anyAddress: !loopback)
        } catch where port != 0 {
            (s, got) = try Socket.listen(port: 0, anyAddress: !loopback)
        }
        let advert = loopback ? nil : DNSSD.register(name: name, type: "_simpletalk._tcp", port: got,
                                                      txt: ["v": "1", "name": name, "id": state.id])
        listener = {
            advert?.stop()
            s.shutdown()
            s.close()
        }
        self.port = got
        let thread = Thread { [weak self] in
            while let c = s.accept() {
                Task { await self?.serve(SocketLink(c)) }
            }
        }
        thread.name = "simple-talk.phone"
        thread.start()
    }

    #if canImport(Network)
    private func startNW(port: UInt16, name: String, loopback: Bool) throws {
        let params = NWParameters.tcp
        params.includePeerToPeer = false
        if loopback {
            params.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: port) ?? .any)
        }
        let l = try loopback ? NWListener(using: params) : NWListener(using: params, on: NWEndpoint.Port(rawValue: port) ?? .any)
        if !loopback {
            l.service = NWListener.Service(name: name, type: "_simpletalk._tcp",
                                           txtRecord: NWTXTRecord(["v": "1", "name": name, "id": state.id]))
        }
        let ready = AsyncStream<UInt16?>.makeStream()
        l.stateUpdateHandler = { s in
            switch s {
            case .ready: ready.continuation.yield(l.port?.rawValue)
            case .failed, .cancelled: ready.continuation.yield(nil)
            default: break
            }
        }
        l.newConnectionHandler = { [weak self] c in
            Task { await self?.serve(NWLink(c)) }
        }
        l.start(queue: .global())
        listener = { l.cancel() }
        Task { [weak self] in
            for await p in ready.stream {
                await self?.started(p, wanted: port, name: name, loopback: loopback)
                break
            }
        }
    }

    /// Постоянный порт занят - слушаем любой свободный: по сети телефон найдёт Мак через mDNS.
    private func started(_ p: UInt16?, wanted: UInt16, name: String, loopback: Bool) {
        if p == nil && wanted != 0 {
            listener?()
            listener = nil
            try? startNW(port: 0, name: name, loopback: loopback)
            return
        }
        port = p
    }
    #endif

    /// Ждёт, пока сервер займёт порт (для проверок и показа в настройках).
    public func waitReady() async -> UInt16? {
        for _ in 0..<100 {
            if let port { return port }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return port
    }

    public func stop() {
        listener?()
        listener = nil
        port = nil
        usb?.cancel()
        usb = nil
    }

    // MARK: кабель

    private var usb: Task<Void, Never>?
    public private(set) var usbDevices: [String] = []
    /// Когда по кабелю последний раз что-то пришло: для строки состояния в настройках.
    public private(set) var usbPulled: (count: Int, at: Date)?

    static let log = Logger(subsystem: "com.timurturdyev.SimpleTalk", category: "phone")

    static let recorderService = "dev.timurt.simplerecord/.recording.service.RecordingService"
    /// Метка телефона "отправка на Мак выключена": тогда и по кабелю с него ничего не берём.
    static let sendOffMark = "/sdcard/Android/data/dev.timurt.simplerecord/files/simple-talk-off"

    /// Телефон на кабеле с отладкой по USB: Мак сам забирает новые записи через adb pull в ту же входящую папку,
    /// что и по Wi-Fi. Ещё ставится adb reverse, чтобы телефон мог достучаться до Мака по 127.0.0.1:47812.
    private func startUSB() {
        guard usb == nil, Exec.has("adb") else { return }
        usb = Task { [weak self] in
            while !Task.isCancelled {
                await self?.bridgeUSB()
                try? await Task.sleep(for: .seconds(15))
            }
        }
    }

    private func bridgeUSB() async {
        guard let out = try? await Exec.run("adb", ["devices"]) else { return }
        var devices: [String] = []
        for line in String(decoding: out, as: UTF8.self).split(separator: "\n").dropFirst() {
            let f = line.split(whereSeparator: \.isWhitespace).map(String.init)
            // Только телефоны на кабеле: эмуляторы и подключения по сети (с ":" в имени) пропускаем.
            if f.count == 2, f[1] == "device", !f[0].hasPrefix("emulator-"), !f[0].contains(":") {
                devices.append(f[0])
            }
        }
        usbDevices = devices
        for d in devices {
            if let port {
                _ = try? await Exec.run("adb", ["-s", d, "reverse", "tcp:\(Self.defaultPort)", "tcp:\(port)"])
            }
            await pull(from: d)
        }
    }

    /// Забирает законченные записи Simple Record; с телефона ничего не удаляет.
    func pull(from device: String) async {
        let shell = { (cmd: String) async -> String? in
            (try? await Exec.run("adb", ["-s", device, "shell", cmd])).map { String(decoding: $0, as: UTF8.self) }
        }
        // Идёт звонок - файл ещё пишется, приходим позже.
        if let services = await shell("dumpsys activity services \(Self.recorderService)"), services.contains("ServiceRecord") { return }
        if let off = await shell("test -e \(Self.sendOffMark) && echo off"), off.contains("off") { return }
        guard let now = await shell("date +%s").flatMap({ Double($0.trimmingCharacters(in: .whitespacesAndNewlines)) }),
              let list = await shell("find /sdcard/ -maxdepth 3 -name '[0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9]_[0-9][0-9]-[0-9][0-9]-[0-9][0-9]_*.ogg' "
                  + "-not -path '*/Android/*' -exec stat -c '%s %Y %n' {} +")
        else { return }
        var count = 0
        let ready = Self.ready(list, now: now)
        Self.log.info("кабель \(device, privacy: .public): найдено \(list.split(separator: "\n").count), готово \(ready.count)")
        for file in ready {
            let name = (file.path as NSString).lastPathComponent
            let target = inbox.appendingPathComponent(name)
            if let have = Self.size(target), have == file.size { continue }
            let tmp = inbox.appendingPathComponent("." + name + ".part")
            touch("телефон по кабелю")
            sync.file = name
            sync.total = file.size
            publish()
            do {
                try await Exec.run("adb", ["-s", device, "pull", file.path, tmp.path])
                guard Self.size(tmp) == file.size else {
                    try? FileManager.default.removeItem(at: tmp)
                    continue
                }
                try? FileManager.default.removeItem(at: target)
                try FileManager.default.moveItem(at: tmp, to: target)
                count += 1
                sync.received += 1
            } catch {
                sync.error = "\(name): \(error.localizedDescription)"
                Self.log.error("кабель: не забрал \(file.path, privacy: .public): \(error.localizedDescription, privacy: .public)")
                try? FileManager.default.removeItem(at: tmp)
            }
        }
        if count > 0 { usbPulled = (count, Date()) }
        finishSync()
    }

    struct PhoneFile: Equatable {
        var path: String
        var size: Int
    }

    /// Файлы из вывода stat "размер время путь", которые можно брать: не скрытые и не тронутые последнюю минуту.
    static func ready(_ list: String, now: Double, quiet: Double = 60) -> [PhoneFile] {
        list.split(separator: "\n").compactMap { line in
            let f = line.split(separator: " ", maxSplits: 2).map(String.init)
            guard f.count == 3, let size = Int(f[0]), let mtime = Double(f[1]), size > 0 else { return nil }
            let name = (f[2] as NSString).lastPathComponent
            guard !name.hasPrefix("."), now - mtime >= quiet, (try? safeName(name)) != nil else { return nil }
            return PhoneFile(path: f[2], size: size)
        }
    }

    /// Новый код сопряжения на 10 минут.
    public func newCode() -> String {
        let c = String(format: "%06d", Int.random(in: 0..<1_000_000))
        code = (c, Date().addingTimeInterval(600), 0)
        return c
    }

    public func forget(_ device: Device) {
        state.devices.removeAll { $0.tokenHash == device.tokenHash }
        save()
    }

    // MARK: HTTP

    private func serve(_ c: any PhoneLink) async {
        defer { c.close() }
        var buf = Data()
        // Голова запроса.
        var head: (String, Int)?
        while head == nil {
            guard let chunk = await Self.receive(c), !chunk.isEmpty else { return }
            buf += chunk
            head = HTTPRequest.splitHead(buf)
            if head == nil && buf.count > 64 << 10 { return }
        }
        let (text, bodyStart) = head!
        var lines = text.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count == 3 else { return await Self.send(c, HTTPResponse(status: 400)) }
        let headers = HTTPRequest.parseHeaders(lines)
        let method = String(first[0])
        let url = URLComponents(string: String(first[1]))
        let path = url?.path ?? String(first[1])
        let query = Dictionary((url?.queryItems ?? []).map { ($0.name, $0.value ?? "") }, uniquingKeysWith: { a, _ in a })
        guard let length = try? HTTPRequest.contentLength(headers) else { return await Self.send(c, HTTPResponse(status: 400)) }
        let initial = buf.subdata(in: bodyStart..<buf.count)

        let resp: HTTPResponse
        do {
            resp = try await route(method, path, query, headers, length, initial, c)
        } catch let e as HTTPError {
            resp = APIServer.error(e)
        } catch {
            resp = APIServer.error(HTTPError(500, error.localizedDescription))
        }
        await Self.send(c, resp)
    }

    private func route(_ method: String, _ path: String, _ query: [String: String], _ headers: [String: String], _ length: Int,
                       _ initial: Data, _ c: any PhoneLink) async throws -> HTTPResponse {
        let parts = path.split(separator: "/").map(String.init)
        if method == "POST", parts == ["pair"] {
            let body = try await Self.readBody(c, initial, length, limit: 4096)
            return try pair(body)
        }
        // Без токена: телефон, не услышав Мак по mDNS, опрашивает свою подсеть и узнаёт его по id, как в TXT.
        if parts == ["hello"], method == "GET" {
            return try Self.json(["mac": Self.computerName, "id": state.id, "v": "1"])
        }
        guard let device = authorized(headers["authorization"]) else { throw HTTPError(401, "телефон не сопряжён") }
        noteSeen(device, cable: c.cable)
        if method == "POST", parts == ["sync", "begin"] {
            struct Req: Decodable { var files: Int? }
            let req = try? JSONDecoder().decode(Req.self, from: try await Self.readBody(c, initial, length, limit: 4096))
            touch(device.name)
            sync.expected = req?.files ?? 0
            publish()
            return HTTPResponse(status: 204)
        }
        if method == "POST", parts == ["sync", "end"] {
            _ = try await Self.readBody(c, initial, length, limit: 4096)
            finishSync()
            return HTTPResponse(status: 204)
        }
        if parts == ["status"], method == "GET" {
            // llm: "yes" - на Маке есть модель текста, выжимку и проверку задач можно просить с телефона.
            let llm = await assistant?.writes == true ? "yes" : "no"
            return try Self.json(["mac": Self.computerName, "id": state.id, "v": "1", "llm": llm])
        }
        if parts == ["pair"], method == "DELETE" {
            forget(device)
            return HTTPResponse(status: 204)
        }
        if parts.count == 2, parts[0] == "call", ["start", "end"].contains(parts[1]), method == "POST" {
            // Звонок на телефоне: окно на Маке открывается сразу, ждать нельзя - телефон ждёт ответа 2 с.
            let body = try await Self.readBody(c, initial, length, limit: 16 << 10)
            guard var call = try? JSONDecoder().decode(PhoneCall.self, from: body) else { throw HTTPError(400, "звонок не разобрать") }
            if let known = calls[call.call_id] {
                var merged = known
                merged.merge(call)
                call = merged
            }
            calls[call.call_id] = parts[1] == "end" ? nil : call
            if parts[1] == "end", call.ended_ms == nil { call.ended_ms = Int(Date().timeIntervalSince1970 * 1000) }
            engine.bus.publish(Event(kind: .call, call: call))
            return HTTPResponse(status: 204)
        }
        if parts == ["ask"], method == "POST" {
            struct Req: Decodable { var question: String }
            let body = try await Self.readBody(c, initial, length, limit: 16 << 10)
            guard let req = try? JSONDecoder().decode(Req.self, from: body), !req.question.isEmpty else { throw HTTPError(400, "вопрос не разобрать") }
            guard let assistant, await assistant.enabled else { throw HTTPError(503, "помощник на Маке выключен") }
            let id = UUID().uuidString
            let engine = engine, inbox = inbox
            asking.insert(id)
            Task {
                do {
                    let data = try Self.answer(await assistant.ask(req.question), engine: engine, inbox: inbox)
                    self.answered(id, .success(data))
                } catch {
                    self.answered(id, .failure(error))
                }
            }
            // Короткий ответ - сразу, долгий - по id: телефон спросит ещё раз.
            for _ in 0..<20 {
                if let resp = try asked(id) { return resp }
                try await Task.sleep(for: .milliseconds(500))
            }
            return HTTPResponse(status: 202, headers: ["Content-Type": "application/json"], body: try JSONEncoder().encode(["id": id]))
        }
        if parts.count == 2, parts[0] == "ask", method == "GET" {
            guard asking.contains(parts[1]) || answers[parts[1]] != nil else { throw HTTPError(404, "такого вопроса нет") }
            return try asked(parts[1])
                ?? HTTPResponse(status: 202, headers: ["Content-Type": "application/json"], body: try JSONEncoder().encode(["id": parts[1]]))
        }
        if parts == ["promises"], method == "GET" {
            return try promises(since: Int(query["since"] ?? "") ?? 0)
        }
        if parts.count == 3, parts[0] == "promises", method == "POST" {
            // Отметка "сделано", решение, срок или текст с телефона; более старое, чем на Маке, не перебивает.
            let body = try await Self.readBody(c, initial, length, limit: 16384)
            guard let req = try? JSONDecoder().decode(PromiseEdit.self, from: body),
                  req.done != nil || req.state != nil || req.due != nil || req.what != nil || req.body != nil
            else { throw HTTPError(400, "отметку не разобрать") }
            if let s = req.state, !["suggested", "accepted", "rejected"].contains(s) { throw HTTPError(400, "state: suggested, accepted или rejected") }
            if let d = req.due, !d.isEmpty, Promise.dayFormat.date(from: d) == nil { throw HTTPError(400, "due_date: YYYY-MM-DD или null") }
            if let w = req.what, w.isEmpty { throw HTTPError(400, "what пустой") }
            guard engine.store.card(parts[1]) != nil else { throw HTTPError(404, "нет такой записи") }
            try engine.setPromise(parts[1], promise: parts[2], done: req.done, state: req.state, due: req.due, what: req.what,
                                  body: req.body, at: Date(timeIntervalSince1970: Double(req.updated_ms) / 1000))
            return HTTPResponse(status: 204)
        }
        if parts == ["dictionary"] {
            // Телефон шлёт весь свой словарь, Мак сливает со своим и отдаёт итог; GET - только итог.
            struct Words: Codable { var words: [WordEntry] }
            if method == "PUT" {
                let body = try await Self.readBody(c, initial, length, limit: 4 << 20)
                guard let req = try? JSONDecoder().decode(Words.self, from: body) else { throw HTTPError(400, "словарь не разобрать") }
                return HTTPResponse(headers: ["Content-Type": "application/json"],
                                    body: try JSONEncoder().encode(Words(words: engine.words.merge(req.words))))
            }
            guard method == "GET" else { throw HTTPError(405, "только GET и PUT") }
            return HTTPResponse(headers: ["Content-Type": "application/json"], body: try JSONEncoder().encode(Words(words: engine.words.all)))
        }
        if parts.first == "topics" {
            return try await topics(parts, method: method, query: query, c, initial, length)
        }
        if parts.first == "tasks" {
            return try await tasks(parts, method: method, query: query, c, initial, length)
        }
        if parts == ["records"], method == "GET" {
            return try records(since: Int(query["since"] ?? "") ?? 0)
        }
        if parts.count == 3, parts[0] == "records" {
            guard let rec = try? engine.store.get(parts[1]) else { throw HTTPError(404, "нет такой записи") }
            switch (method, parts[2]) {
            case ("GET", "phone"):
                return try phoneRecord(rec, work: await assistant?.work(rec.id))
            case ("POST", "review"), ("POST", "summary"):
                // То же, что кнопки "Проверить внимательнее" и "Написать" в записи на Маке; итог - обычной синхронизацией.
                guard let assistant, await assistant.request(parts[2], for: rec.id) else { throw HTTPError(409, "модели текста на Маке нет") }
                return HTTPResponse(status: 202, headers: ["Content-Type": "application/json"], body: try JSONEncoder().encode(["queued": true]))
            case ("GET", "audio"):
                return try audio(rec, part: Int(query["part"] ?? "") ?? 1, range: headers["range"])
            case ("POST", "people"):
                struct Req: Decodable { var add: [String]?; var remove: [String]?; var updated_ms: Int }
                let body = try await Self.readBody(c, initial, length, limit: 64 << 10)
                guard let req = try? JSONDecoder().decode(Req.self, from: body) else { throw HTTPError(400, "участников не разобрать") }
                try engine.setPeople(rec.id, add: req.add ?? [], remove: req.remove ?? [],
                                     at: Date(timeIntervalSince1970: Double(req.updated_ms) / 1000))
                return HTTPResponse(status: 204)
            case ("POST", "delete"):
                // everywhere - в корзину и на Маке; here - телефон убрал у себя, Мак ничего не делает.
                struct Req: Decodable { var scope: String?; var updated_ms: Int }
                let body = try await Self.readBody(c, initial, length, limit: 4096)
                guard let req = try? JSONDecoder().decode(Req.self, from: body) else { throw HTTPError(400, "удаление не разобрать") }
                if (req.scope ?? "everywhere") == "everywhere" {
                    try await engine.trash(rec.id, at: Date(timeIntervalSince1970: Double(req.updated_ms) / 1000))
                }
                return HTTPResponse(status: 204)
            case ("POST", "topic"):
                // Неизвестная или удалённая тема - без темы: телефон был без связи, а тему уже слили.
                struct Req: Decodable { var topic: String?; var updated_ms: Int }
                struct Res: Encodable { var topic: String? }
                let body = try await Self.readBody(c, initial, length, limit: 4096)
                guard let req = try? JSONDecoder().decode(Req.self, from: body) else { throw HTTPError(400, "тему не разобрать") }
                let r = try engine.setTopic(rec.id, topic: req.topic, at: Date(timeIntervalSince1970: Double(req.updated_ms) / 1000))
                if r.topic != nil && r.topic != rec.topic { await assistant?.topicChanged(rec.id) }
                return HTTPResponse(headers: ["Content-Type": "application/json"], body: try JSONEncoder().encode(Res(topic: r.topic)))
            case ("POST", "restore"):
                struct Req: Decodable { var updated_ms: Int }
                let body = try await Self.readBody(c, initial, length, limit: 4096)
                guard let req = try? JSONDecoder().decode(Req.self, from: body) else { throw HTTPError(400, "возврат не разобрать") }
                try engine.restore(rec.id, at: Date(timeIntervalSince1970: Double(req.updated_ms) / 1000))
                return HTTPResponse(status: 204)
            default:
                throw HTTPError(404, "нет такого адреса")
            }
        }
        guard parts.first == "files", parts.count >= 2 else { throw HTTPError(404, "нет такого адреса") }
        let name = try Self.safeName(parts[1])
        let file = inbox.appendingPathComponent(name)
        switch (method, parts.count) {
        case ("HEAD", 2):
            touch(device.name)
            guard let size = Self.size(file) else { return HTTPResponse(status: 404) }
            return HTTPResponse(headers: ["Content-Length": String(size)])
        case ("PUT", 2):
            touch(device.name)
            do {
                let resp = try await upload(c, file, headers, length, initial)
                if resp.status == 201 { sync.received += 1 }
                sync.file = ""
                publish()
                return resp
            } catch {
                sync.error = "\(file.lastPathComponent): \((error as? HTTPError)?.message ?? error.localizedDescription)"
                sync.file = ""
                publish()
                throw error
            }
        case ("GET", 3) where parts[2] == "transcript":
            return try transcript(file)
        case ("GET", 3) where parts[2] == "card":
            guard Self.size(file) != nil else { throw HTTPError(404, "такого файла Мак не получал") }
            guard let rec = engine.record(forInbox: file) else {
                return HTTPResponse(status: 202, headers: ["Content-Type": "application/json"],
                                    body: try JSONEncoder().encode(["status": "queued"]))
            }
            let card = PhoneCard(rec, contact: rec.meta.flatMap { engine.contacts.name($0.number) }, selfName: engine.me.value)
            return HTTPResponse(headers: ["Content-Type": "application/json"], body: try JSONEncoder().encode(card))
        case ("POST", 3) where parts[2] == "again":
            _ = try await Self.readBody(c, initial, length, limit: 4096)
            return try await again(file)
        case ("POST", 3) where parts[2] == "meta":
            // Описание может прийти раньше файла (голос заметки): ляжет рядом и применится, когда файл заведут.
            let body = try await Self.readBody(c, initial, length, limit: 256 << 10)
            guard (try? JSONDecoder().decode(PhoneMeta.self, from: body)) != nil else { throw HTTPError(400, "описание не разобрать") }
            try body.write(to: PhoneMeta.file(for: file), options: .atomic)
            engine.applyPhoneMeta(for: file.path)
            return HTTPResponse(status: 204)
        default:
            throw HTTPError(404, "нет такого адреса")
        }
    }

    private func answered(_ id: String, _ result: Result<Data, Error>) {
        asking.remove(id)
        answers[id] = result
    }

    /// Готовый ответ на вопрос или nil, пока помощник думает; отданный ответ забывается.
    private func asked(_ id: String) throws -> HTTPResponse? {
        guard let result = answers.removeValue(forKey: id) else { return nil }
        return HTTPResponse(headers: ["Content-Type": "application/json"], body: try result.get())
    }

    /// Ответ помощника для телефона: у источника из звонка с телефона - файл и секунда, чтобы "Послушать".
    static func answer(_ a: Assistant.Answer, engine: Engine, inbox: URL) throws -> Data {
        struct Item: Encodable {
            var record: String
            var file: String?
            var kind: String
            var title: String
            var date_ms: Int
            var at_ms: Int
            var quote: String
            var cited: Bool
        }
        struct Answer: Encodable { var answer: String; var sources: [Item] }
        let items = a.sources.enumerated().map { i, s in
            let card = engine.store.card(s.record)
            let file = card?.files.first.map(URL.init(fileURLWithPath:)).flatMap { f in
                f.deletingLastPathComponent().standardizedFileURL == inbox.standardizedFileURL ? f.lastPathComponent : nil
            }
            return Item(record: s.record, file: file, kind: card?.meta?.isCall == true ? "call" : "meeting", title: s.title,
                        date_ms: Int(s.date.timeIntervalSince1970 * 1000), at_ms: Int(s.passage.start * 1000), quote: s.passage.text,
                        cited: a.cited.contains(i + 1))
        }
        return try JSONEncoder().encode(Answer(answer: a.text, sources: items))
    }

    /// Обещания всех записей, изменённых после since: список записи целиком заменяет прежний на телефоне.
    private func promises(since: Int) throws -> HTTPResponse {
        struct Item: Encodable {
            var record: String
            /// Имя файла в папке приёма - для звонков с телефона; у встреч и созвонов Мака nil.
            var file: String?
            var kind: String
            var title: String
            var date_ms: Int
            var promises: [PhoneCard.Promise]
        }
        struct Answer: Encodable { var now: Int; var records: [Item] }
        let now = Int(Date().timeIntervalSince1970 * 1000)
        let from = Date(timeIntervalSince1970: Double(since) / 1000)
        var out: [Item] = []
        for card in engine.store.cards() where since == 0 ? !(card.promises ?? []).isEmpty : (engine.store.changed(card.id) ?? .distantPast) > from {
            guard let r = try? engine.store.get(card.id) else { continue }
            let pc = PhoneCard(r, contact: r.meta.flatMap { engine.contacts.name($0.number) }, selfName: engine.me.value)
            let file = r.files.first.map(URL.init(fileURLWithPath:)).flatMap { f in
                f.deletingLastPathComponent().standardizedFileURL == inbox.standardizedFileURL ? f.lastPathComponent : nil
            }
            out.append(Item(record: r.id, file: file, kind: r.meta?.isCall == true ? "call" : "meeting", title: r.title,
                            date_ms: Int(r.recorded.timeIntervalSince1970 * 1000), promises: pc.promises))
        }
        return HTTPResponse(headers: ["Content-Type": "application/json"], body: try JSONEncoder().encode(Answer(now: now, records: out)))
    }

    // MARK: записи для телефона

    private struct PhonePerson: Encodable {
        /// Пусто, если человек известен только номером.
        var name: String
        var numbers: [String]
    }

    /// Участники записи с номерами: телефон сопоставляет человека по любому номеру, без номеров - по имени.
    private func phonePeople(_ card: RecordCard) -> [PhonePerson] {
        engine.participants(card).map { PhonePerson(name: $0.name, numbers: $0.numbers) }
    }

    /// Имя файла в папке приёма, если запись прислал телефон: по нему он не покажет свой звонок дважды.
    private func inboxName(_ files: [String]) -> String? {
        files.first.map(URL.init(fileURLWithPath:)).flatMap { f in
            f.deletingLastPathComponent().standardizedFileURL == inbox.standardizedFileURL ? f.lastPathComponent : nil
        }
    }

    /// GET /tasks?since, PUT /tasks/<id>: свои задачи общие с телефоном, слияние по полям, удалённые остаются с пометкой.
    private func tasks(_ parts: [String], method: String, query: [String: String], _ c: any PhoneLink, _ initial: Data,
                       _ length: Int) async throws -> HTTPResponse {
        let json = ["Content-Type": "application/json"]
        switch (method, parts.count) {
        case ("GET", 1):
            struct Answer: Encodable { var now: Int; var tasks: [PhoneTask] }
            let since = Int(query["since"] ?? "") ?? 0
            let list = engine.todos.all.filter { since == 0 || $0.updated_ms > since }.map(PhoneTask.init)
            return HTTPResponse(headers: json, body: try JSONEncoder().encode(Answer(now: Engine.ms(Date()), tasks: list)))
        case ("PUT", 2):
            let body = try await Self.readBody(c, initial, length, limit: 1 << 20)
            guard var t = try? JSONDecoder().decode(PhoneTask.self, from: body), !parts[1].isEmpty else { throw HTTPError(400, "задачу не разобрать") }
            t.id = parts[1]
            if let d = t.due_date, Todo.day.date(from: d) == nil { throw HTTPError(400, "due_date: YYYY-MM-DD или null") }
            if let h = t.due_time, h.range(of: #"^([01]\d|2[0-3]):[0-5]\d$"#, options: .regularExpression) == nil {
                throw HTTPError(400, "due_time: HH:MM или null")
            }
            let merged = engine.todos.put(t.todo)
            engine.bus.publish(Event(kind: .todos))
            return HTTPResponse(headers: json, body: try JSONEncoder().encode(PhoneTask(merged)))
        default:
            throw HTTPError(405, "GET /tasks?since или PUT /tasks/<id>")
        }
    }

    /// GET /topics?since, PUT /topics/<id>, POST /topics/<id>/merge: темы общие с телефоном, слияние как у словаря.
    private func topics(_ parts: [String], method: String, query: [String: String], _ c: any PhoneLink, _ initial: Data,
                        _ length: Int) async throws -> HTTPResponse {
        let json = ["Content-Type": "application/json"]
        switch (method, parts.count) {
        case ("GET", 1):
            struct Answer: Encodable { var now: Int; var items: [Topic] }
            let since = Int(query["since"] ?? "") ?? 0
            let items = engine.topics.all.filter { since == 0 || $0.changed_ms > since }
            return HTTPResponse(headers: json, body: try JSONEncoder().encode(Answer(now: Int(Date().timeIntervalSince1970 * 1000), items: items)))
        case ("PUT", 2):
            let body = try await Self.readBody(c, initial, length, limit: 256 << 10)
            guard let t = try? JSONDecoder().decode(Topic.self, from: body), t.id == parts[1] else { throw HTTPError(400, "тему не разобрать") }
            return HTTPResponse(headers: json, body: try JSONEncoder().encode(try engine.putTopic(t)))
        case ("POST", 3) where parts[2] == "merge":
            struct Req: Decodable { var into: String; var updated_ms: Int }
            let body = try await Self.readBody(c, initial, length, limit: 4096)
            guard let req = try? JSONDecoder().decode(Req.self, from: body) else { throw HTTPError(400, "слияние не разобрать") }
            guard let t = try engine.mergeTopic(parts[1], into: req.into, at: Date(timeIntervalSince1970: Double(req.updated_ms) / 1000)) else {
                throw HTTPError(404, "нет такой темы")
            }
            return HTTPResponse(headers: json, body: try JSONEncoder().encode(t))
        default:
            throw HTTPError(404, "нет такого адреса")
        }
    }

    private func records(since: Int) throws -> HTTPResponse {
        struct Item: Encodable {
            var id: String
            var title: String
            var file: String?
            var kind: String
            var status: String
            var recorded_ms: Int
            var updated_ms: Int
            var duration: Double?
            var people: [PhonePerson]
            var deleted: Bool
            /// У удалённых: everywhere - телефон тоже кладёт свою копию в корзину.
            var scope: String?
            var topic: String?
            /// Тема, которую Мак предлагает записи без темы; сама не ставится.
            var topic_suggested: String?
        }
        struct Answer: Encodable { var now: Int; var records: [Item] }
        let from = Date(timeIntervalSince1970: Double(since) / 1000)
        var out: [Item] = []
        // Предложение темы меняется и без правки самой записи: тогда запись тоже уходит, со временем смены.
        let suggestions = engine.suggestions()
        for card in engine.store.cards() {
            let changed = max(engine.store.changed(card.id) ?? card.created, suggestions[card.id]?.changed ?? .distantPast)
            guard since == 0 || changed > from else { continue }
            out.append(Item(id: card.id, title: card.title, file: inboxName(card.files), kind: card.meta?.isCall == true ? "call" : "meeting",
                            status: card.status.rawValue, recorded_ms: Int(card.recorded.timeIntervalSince1970 * 1000),
                            updated_ms: Int(changed.timeIntervalSince1970 * 1000), duration: card.duration,
                            people: phonePeople(card), deleted: false, scope: nil,
                            topic: card.topic, topic_suggested: suggestions[card.id]?.topic))
        }
        // Корзина и стёртое насовсем для телефона одно и то же: убрать у себя. Вернувшаяся из корзины запись
        // приходит обычной строкой с новым updated_ms.
        for card in engine.store.trash() where since == 0 || (card.trashed ?? .distantPast) > from {
            out.append(Item(id: card.id, title: card.title, file: inboxName(card.files), kind: card.meta?.isCall == true ? "call" : "meeting",
                            status: "deleted", recorded_ms: Int(card.recorded.timeIntervalSince1970 * 1000),
                            updated_ms: Int((card.trashed ?? Date()).timeIntervalSince1970 * 1000), duration: nil, people: [], deleted: true,
                            scope: "everywhere", topic: nil, topic_suggested: nil))
        }
        // Убранное только с Мака телефону не удаление: у него запись остаётся.
        let blocked = engine.store.blocked()
        for (id, when) in engine.store.deletions() where since > 0 && when > from && !blocked.contains(id) {
            out.append(Item(id: id, title: "", file: nil, kind: "", status: "deleted", recorded_ms: 0,
                            updated_ms: Int(when.timeIntervalSince1970 * 1000), duration: nil, people: [], deleted: true, scope: "everywhere",
                            topic: nil, topic_suggested: nil))
        }
        let answer = Answer(now: Int(Date().timeIntervalSince1970 * 1000), records: out.sorted { $0.recorded_ms > $1.recorded_ms })
        return HTTPResponse(headers: ["Content-Type": "application/json"], body: try JSONEncoder().encode(answer))
    }

    /// Запись целиком, как её показывает телефон: текст с именами и правками, выжимка, обещания, пометки, звук по запросу.
    private func phoneRecord(_ rec: Record, work: [String: String]?) throws -> HTTPResponse {
        struct Seg: Encodable { var start: Double; var end: Double; var speaker: String; var text: String }
        struct Audio: Encodable { var size: Int; var type: String }
        struct Full: Encodable {
            var id: String
            var title: String
            var file: String?
            var kind: String
            var status: String
            var recorded_ms: Int
            var duration: Double?
            var people: [PhonePerson]
            var summary: String
            var segments: [Seg]
            var promises: [PhoneCard.Promise]
            var notes: [PhoneCard.Note]
            /// По части звонка: звук тянется по /audio?part=N, N с единицы.
            var audio: [Audio]
            var topic: String?
            var topic_suggested: String?
            /// Идущие по просьбе шаги: {"review": "running", "summary": "running"}; нет поля - ничего не идёт.
            var work: [String: String]?
        }
        guard let card = engine.store.card(rec.id) else { throw HTTPError(404, "нет такой записи") }
        let pc = PhoneCard(rec, contact: rec.meta.flatMap { engine.contacts.name($0.number) }, selfName: engine.me.value)
        let view = rec.view
        let parts = rec.files.map(URL.init(fileURLWithPath:)).compactMap { f in Self.size(f).map { Audio(size: $0, type: HTTPResponse.mime(f)) } }
        let full = Full(id: rec.id, title: rec.title, file: inboxName(rec.files), kind: rec.meta?.isCall == true ? "call" : "meeting",
                        status: rec.status.rawValue,
                        recorded_ms: Int(rec.recorded.timeIntervalSince1970 * 1000), duration: view.duration,
                        people: phonePeople(card), summary: pc.summary,
                        segments: view.segments.map { Seg(start: $0.start, end: $0.end, speaker: $0.speaker, text: $0.text) },
                        promises: pc.promises, notes: pc.notes,
                        audio: parts, topic: card.topic, topic_suggested: engine.suggestedTopic(card)?.id, work: work)
        return HTTPResponse(headers: ["Content-Type": "application/json"], body: try JSONEncoder().encode(full))
    }

    /// Звук записи как лежит, по частям звонка, с Range: телефон тянет кусками и играет потоком.
    private func audio(_ rec: Record, part: Int, range: String?) throws -> HTTPResponse {
        guard part >= 1, part <= rec.files.count else { throw HTTPError(404, "у записи нет части \(part)") }
        let file = URL(fileURLWithPath: rec.files[part - 1])
        guard Self.size(file) != nil else { throw HTTPError(404, "звука этой записи на Маке нет") }
        return try HTTPResponse.file(file, range: range)
    }

    private func pair(_ body: Data) throws -> HTTPResponse {
        struct Req: Decodable { var code: String; var device: String? }
        let req = try JSONDecoder().decode(Req.self, from: body)
        guard let current = code, current.until > Date() else { throw HTTPError(403, "код неверный или устарел") }
        guard req.code == current.value else {
            // Шесть цифр перебираются из той же сети за минуты: после пяти промахов код сгорает.
            code = current.misses >= 4 ? nil : (current.value, current.until, current.misses + 1)
            throw HTTPError(403, "код неверный или устарел")
        }
        code = nil
        let token = LocalAddress.newToken()
        state.devices.append(Device(name: req.device ?? "телефон", tokenHash: Self.hash(token), paired: Date()))
        save()
        return try Self.json(["token": token, "mac": Self.computerName, "id": state.id])
    }

    /// На диск не чаще раза в минуту: телефон ходит часто.
    private func noteSeen(_ device: Device, cable: Bool) {
        guard let i = state.devices.firstIndex(where: { $0.tokenHash == device.tokenHash }) else { return }
        let now = Date()
        guard state.devices[i].cable != cable || state.devices[i].seen.map({ now.timeIntervalSince($0) > 60 }) ?? true else { return }
        state.devices[i].seen = now
        state.devices[i].cable = cable
        save()
    }

    private func authorized(_ header: String?) -> Device? {
        guard let header, header.hasPrefix("Bearer ") else { return nil }
        let h = Self.hash(String(header.dropFirst(7)))
        return state.devices.first { $0.tokenHash == h }
    }

    static func json(_ value: [String: String]) throws -> HTTPResponse {
        HTTPResponse(headers: ["Content-Type": "application/json"], body: try JSONEncoder().encode(value))
    }

    /// Тело пишется сразу в файл: записи бывают на сотни мегабайт.
    private func upload(_ c: any PhoneLink, _ file: URL, _ headers: [String: String], _ length: Int, _ initial: Data) async throws -> HTTPResponse {
        guard headers["content-length"] != nil, length > 0 else { throw HTTPError(411, "нужен Content-Length") }
        let reply = { (status: Int) throws -> HTTPResponse in
            HTTPResponse(status: status, headers: ["Content-Type": "application/json"],
                         body: try JSONEncoder().encode(PutReply(name: file.lastPathComponent, size: length)))
        }
        if let have = Self.size(file) {
            guard have == length else { throw HTTPError(409, "с таким именем лежит файл другого размера") }
            _ = try await Self.readBody(c, initial, length, to: nil)
            return try reply(200)
        }
        let tmp = inbox.appendingPathComponent("." + file.lastPathComponent + ".part")
        FileManager.default.createFile(atPath: tmp.path, contents: nil)
        let fh = try FileHandle(forWritingTo: tmp)
        var sha = SHA256()
        sync.file = file.lastPathComponent
        sync.total = length
        sync.bytes = 0
        publish()
        // Ход файла идёт с потока сети, мимо актора: снимок состояния и счётчик байт.
        let snapshot = sync, bus = engine.bus
        var got = 0
        var shown = Date()
        do {
            _ = try await Self.readBody(c, initial, length, to: { chunk in
                try fh.write(contentsOf: chunk)
                sha.update(data: chunk)
                got += chunk.count
                if Date().timeIntervalSince(shown) > 0.25 {
                    shown = Date()
                    var s = snapshot
                    s.bytes = got
                    bus.publish(Event(kind: .phone, phone: s))
                }
            })
            try fh.close()
        } catch {
            try? fh.close()
            try? FileManager.default.removeItem(at: tmp)
            throw error
        }
        if let want = headers["x-content-sha256"]?.lowercased(),
           want != sha.finalize().map({ String(format: "%02x", $0) }).joined() {
            try? FileManager.default.removeItem(at: tmp)
            throw HTTPError(422, "контрольная сумма не совпала")
        }
        try FileManager.default.moveItem(at: tmp, to: file)
        return try reply(201)
    }

    /// Телефон пришёл: начинаем заход приёма. Заход кончается по /sync/end или через 20 с тишины.
    private func touch(_ device: String) {
        if !sync.active {
            sync = PhoneSync(device: device, active: true)
            publish()
        }
        syncIdle?.cancel()
        syncIdle = Task { [weak self] in
            try? await Task.sleep(for: .seconds(20))
            guard !Task.isCancelled else { return }
            await self?.finishSync()
        }
    }

    private func finishSync() {
        guard sync.active else { return }
        syncIdle?.cancel()
        sync.active = false
        sync.file = ""
        sync.finished = Date()
        publish()
    }

    private func publish() {
        engine.bus.publish(Event(kind: .phone, phone: sync))
    }

    struct PutReply: Encodable {
        var name: String
        var size: Int
    }

    /// Отправка заново с телефона: звук в папке приема снова становится живой записью. Части звонка берутся все,
    /// что лежат; again - Мак что-то сделал (завел, вернул из корзины, поставил в очередь), а не просто нашел запись.
    private func again(_ file: URL) async throws -> HTTPResponse {
        struct Res: Encodable { var id: String; var status: String; var again: Bool }
        guard Self.size(file) != nil else { throw HTTPError(404, "такого файла Мак не получал") }
        let path = file.standardizedFileURL.path
        let names = (try? FileManager.default.contentsOfDirectory(atPath: inbox.path)) ?? []
        let audio = names.filter { !$0.hasPrefix(".") && audioExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
            .map { inbox.appendingPathComponent($0).standardizedFileURL.path }
        guard let call = Call.group(audio).first(where: { $0.files.contains(path) }) else { throw HTTPError(404, "такого файла Мак не получал") }
        let before = engine.record(forInbox: file)
        let revived = before.map { $0.trashed != nil || $0.status == .failed || $0.status == .canceled } ?? true
        guard let r = try await engine.add(call.files, settings: settings(), again: true).first else {
            throw HTTPError(500, "запись не завелась")
        }
        return HTTPResponse(headers: ["Content-Type": "application/json"],
                            body: try JSONEncoder().encode(Res(id: r.id, status: r.status.rawValue, again: revived)))
    }

    private func transcript(_ file: URL) throws -> HTTPResponse {
        guard Self.size(file) != nil else { throw HTTPError(404, "такого файла Мак не получал") }
        let found = engine.record(forInbox: file)
        guard let rec = found, rec.status == .done else {
            let status = found?.status.rawValue ?? "queued"
            return HTTPResponse(status: 202, headers: ["Content-Type": "application/json"],
                                body: try JSONEncoder().encode(["status": status]))
        }
        return HTTPResponse(headers: ["Content-Type": "application/json"], body: try Format.json.render(rec.view))
    }

    private func save() {
        try? JSONEncoder.iso.encode(state).write(to: stateFile, options: .atomic)
        try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: stateFile.path)
    }

    // MARK: помощники

    static func hash(_ s: String) -> String {
        SHA256.hash(data: Data(s.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    static func size(_ file: URL) -> Int? {
        (try? FileManager.default.attributesOfItem(atPath: file.path)[.size] as? Int) ?? nil
    }

    /// Имя файла без путей и скрытых имён: с телефона приходит только имя.
    static func safeName(_ raw: String) throws -> String {
        let name = raw.removingPercentEncoding ?? raw
        guard !name.isEmpty, !name.hasPrefix("."), !name.contains("/"), !name.contains("\\"), name.count < 256,
              audioExtensions.contains((name as NSString).pathExtension.lowercased())
        else { throw HTTPError(400, "плохое имя файла") }
        return name
    }

    static func receive(_ c: any PhoneLink) async -> Data? {
        await c.receive()
    }

    /// Читает тело длиной length: целиком (limit) или кусками в sink.
    static func readBody(_ c: any PhoneLink, _ initial: Data, _ length: Int, limit: Int) async throws -> Data {
        guard length <= limit else { throw HTTPError(413, "слишком большое тело") }
        var out = Data()
        _ = try await readBody(c, initial, length) { out += $0 }
        return out
    }

    static func readBody(_ c: any PhoneLink, _ initial: Data, _ length: Int, to sink: ((Data) throws -> Void)?) async throws -> Int {
        var got = 0
        var chunk = initial.prefix(length)
        while true {
            if !chunk.isEmpty {
                try sink?(chunk)
                got += chunk.count
            }
            if got >= length { return got }
            guard let next = await receive(c) else { throw HTTPError(400, "соединение оборвалось") }
            chunk = next.prefix(length - got)
        }
    }

    static func send(_ c: any PhoneLink, _ r: HTTPResponse) async {
        await c.send(r.head() + r.body)
    }
}

/// Правка обещания с телефона. Поля нет - не трогается; "due_date": null - срок сняли, это "".
struct PromiseEdit: Decodable {
    var done: Bool?
    var state: String?
    var due: String?
    var what: String?
    /// Свой текст под делом; "" - стёрли.
    var body: String?
    var updated_ms: Int

    enum CodingKeys: String, CodingKey { case done, state, due_date, what, body, updated_ms }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        done = try c.decodeIfPresent(Bool.self, forKey: .done)
        state = try c.decodeIfPresent(String.self, forKey: .state)
        if c.contains(.due_date) { due = try c.decodeNil(forKey: .due_date) ? "" : try c.decode(String.self, forKey: .due_date) }
        what = try c.decodeIfPresent(String.self, forKey: .what)?.trimmingCharacters(in: .whitespacesAndNewlines)
        body = try c.decodeIfPresent(String.self, forKey: .body)
        updated_ms = try c.decode(Int.self, forKey: .updated_ms)
    }
}
