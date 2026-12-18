import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import Testing
import TalkCore
import TalkEngine
@testable import TalkAPI

@Suite struct APITests {
    /// Путь сокета короткий: у sockaddr_un предел около 104 байт, а временная папка macOS длинная.
    func socketPath() -> String {
        "/tmp/st-\(UUID().uuidString.prefix(8)).sock"
    }

    /// На Маке - Unix-сокет, на Windows - 127.0.0.1 с токеном.
    func serve(_ handler: @escaping APIServer.Handler) throws -> (APIServer, APIClient) {
        #if os(Windows)
        let server = APIServer(token: "t0ken", handler: handler)
        try server.start()
        return (server, APIClient(port: server.port, token: "t0ken"))
        #else
        let path = socketPath()
        let server = APIServer(path: path, handler: handler)
        try server.start()
        return (server, APIClient(path: path))
        #endif
    }

    @Test func addFileEventsResultEditExport() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("talk-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let file = dir.appendingPathComponent("созвон.m4a")
        try Data("звук".utf8).write(to: file)

        let engine = Engine(store: try Store(dir: dir.appendingPathComponent("records"))) { r, progress in
            progress(JobProgress(stage: "распознаю", done: 1, total: 1))
            return Transcript(duration: 4, models: r.settings.models, segments: [
                Seg(start: 0, end: 1, speaker: "SPEAKER_0", text: "алло"),
                Seg(start: 1.5, end: 2, speaker: "SPEAKER_0", text: "слышно"),
                Seg(start: 3, end: 4, speaker: "SPEAKER_1", text: "да"),
            ])
        }
        try await engine.queue.start()
        let (server, client) = try serve(API(engine: engine).handle)
        defer { server.stop() }
        #expect(throws: ServerError.self, "второй сервер на том же адресе не стартует") {
            switch server.endpoint {
            case .unix(let path): try APIServer(path: path) { _ in HTTPResponse() }.start()
            case .loopback(_, let token): try APIServer(port: server.port, token: token) { _ in HTTPResponse() }.start()
            }
        }

        var events = try await client.events().makeAsyncIterator()
        let added = try Wire.decoder.decode([RecordSummary].self, from: await client.send("POST", "/records", body: AddRequest(paths: [dir.path])))
        let id = try #require(added.first?.id)
        #expect(added.count == 1 && added[0].title == "созвон")

        var kinds: [Event.Kind] = []
        while let e = try await events.next() {
            kinds.append(e.kind)
            if e.kind == .record && e.status == .done { break }
        }
        #expect(kinds.contains(.progress), "ход работы приходит событиями: \(kinds)")

        _ = try await client.send("PATCH", "/records/\(id)", body: PatchRequest(names: ["SPEAKER_0": "Олег"]))
        let edited = try Wire.decoder.decode(RecordDetail.self,
                                             from: await client.send("POST", "/records/\(id)/edit", body: EditRequest(from: 0, to: 1, text: "Алло, слышно?")))
        #expect(edited.replies.map(\.text) == ["Алло, слышно?", "да"])
        #expect(edited.replies[0].speaker == "Олег")

        let md = String(decoding: try await client.send("GET", "/records/\(id)/export", query: ["format": "md"]), as: UTF8.self)
        #expect(md.contains("Олег: Алло, слышно?"))
        let found = try await client.get([RecordSummary].self, "/records", query: ["search": "СЛЫШНО"])
        #expect(found.map(\.id) == [id])

        await #expect(throws: APIError.self) { try await client.send("GET", "/records/нет") }
        do {
            _ = try await client.send("POST", "/rec/start")
            Issue.record("без приложения запись недоступна")
        } catch let e as APIError {
            #expect(e.status == 503)
        }
        await engine.queue.stop()
    }

    /// Веб-интерфейс на 127.0.0.1: свой Host и токен - в заголовке или в куке со ссылки /login.
    @Test func loopbackLetsInOnlyOwnHostWithToken() {
        func req(_ path: String, host: String? = "127.0.0.1:4000", auth: String? = nil, cookie: String? = nil, t: String? = nil) -> Int {
            var r = HTTPRequest(method: "GET", path: path, query: t.map { ["t": $0] } ?? [:])
            r.headers["host"] = host
            r.headers["authorization"] = auth
            r.headers["cookie"] = cookie
            return APIServer.admit(r, port: 4000, token: "secret")?.status ?? 200
        }
        #expect(req("/status", auth: "Bearer secret") == 200)
        #expect(req("/status", host: "localhost:4000", cookie: "a=1; st=secret") == 200)
        #expect(req("/status") == 401)
        #expect(req("/status", auth: "Bearer secreT") == 401)
        #expect(req("/status", cookie: "st=secret2") == 401)
        #expect(req("/status", host: "evil.example:4000", auth: "Bearer secret") == 403, "подмена имени через DNS")
        #expect(req("/status", host: nil, auth: "Bearer secret") == 403)
        #expect(req("/login", t: "secret") == 303)
        #expect(req("/login", t: "nope") == 401)
        var login = HTTPRequest(method: "GET", path: "/login", query: ["t": "secret"])
        login.headers["host"] = "127.0.0.1:4000"
        let cookie = APIServer.admit(login, port: 4000, token: "secret")?.headers["Set-Cookie"] ?? ""
        #expect(cookie.contains("st=secret") && cookie.contains("HttpOnly") && cookie.contains("SameSite=Strict"))
    }

    /// Файл приходит телом и ложится на диск по кускам, не в память; обработчик получает путь.
    @Test func uploadIsSpooledToFile() async throws {
        let spool = FileManager.default.temporaryDirectory.appendingPathComponent("spool-" + UUID().uuidString)
        let got = Shared(Data())
        let server = APIServer(token: "k", spool: spool) { req in
            got.value = req.file.flatMap { try? Data(contentsOf: $0) } ?? Data("нет файла".utf8)
            return HTTPResponse(status: 201)
        }
        try server.start()
        defer { server.stop() }
        let s = try Socket.connect(port: server.port)
        defer { s.close() }
        let body = Data((0..<300_000).map { UInt8($0 % 251) })
        var head = "POST /records/upload?name=a.m4a HTTP/1.1\r\nHost: 127.0.0.1:\(server.port)\r\nAuthorization: Bearer k\r\n"
        head += "Content-Type: application/octet-stream\r\nContent-Length: \(body.count)\r\n\r\n"
        try await s.write(Data(head.utf8) + body.prefix(1000))
        try await s.write(body.dropFirst(1000))
        var buf = Data()
        while true {
            let chunk = try await s.read()
            if chunk.isEmpty { break }
            buf += chunk
        }
        #expect(String(decoding: buf, as: UTF8.self).hasPrefix("HTTP/1.1 201"))
        #expect(got.value == body)
        #expect(((try? FileManager.default.contentsOfDirectory(atPath: spool.path)) ?? []).isEmpty, "после ответа файл убран")
    }

    #if !os(Windows)
    @Test func staleSocketIsReplaced() throws {
        let path = socketPath()
        FileManager.default.createFile(atPath: path, contents: Data())
        let server = APIServer(path: path) { _ in HTTPResponse() }
        try server.start()
        server.stop()
        #expect(!FileManager.default.fileExists(atPath: path))
    }
    #endif

    @Test func parsesRequestInPieces() throws {
        let raw = Data("POST /records/abc/edit?x=1 HTTP/1.1\r\nContent-Length: 4\r\nContent-Type: application/json\r\n\r\n{\"a\"".utf8)
        #expect(try HTTPRequest.parse(raw.prefix(20)) == nil, "заголовок не дошёл")
        #expect(try HTTPRequest.parse(raw.dropLast(1)) == nil, "тело не дошло")
        let req = try #require(try HTTPRequest.parse(raw))
        #expect(req.method == "POST" && req.path == "/records/abc/edit" && req.query == ["x": "1"])
        #expect(String(decoding: req.body, as: UTF8.self) == "{\"a\"")
    }

    @Test func negativeLengthIsRejectedNotCrashed() {
        #expect(throws: HTTPError.self) { try HTTPRequest.parse(Data("POST /x HTTP/1.1\r\nContent-Length: -1\r\n\r\nabc".utf8)) }
    }
}

@Suite struct PhoneInboxTests {
    func call(_ port: UInt16, _ method: String, _ path: String, token: String? = nil, body: Data? = nil,
              headers: [String: String] = [:]) async throws -> (Int, Data, [AnyHashable: Any]) {
        var req = URLRequest(url: URL(string: "http://127.0.0.1:\(port)\(path)")!)
        req.httpMethod = method
        req.httpBody = body
        if let token { req.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization") }
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await URLSession.shared.data(for: req)
        let http = resp as! HTTPURLResponse
        return (http.statusCode, data, http.allHeaderFields)
    }

    /// На Маке - оба способа приёма: Network.framework, как в приложении, и свой сокет, как на Windows.
    @Test(arguments: PhoneInbox.socketsOnly ? [true] : [false, true])
    func pairUploadRepeatReject(sockets: Bool) async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("inbox-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let engine = Engine(store: try Store(dir: dir.appendingPathComponent("records"))) { _, _ in Transcript() }
        let inbox = PhoneInbox(engine: engine, inbox: dir.appendingPathComponent("inbox"), stateFile: dir.appendingPathComponent("phones.json"))
        try await inbox.start(port: 0, loopback: true, sockets: sockets)
        defer { Task { await inbox.stop() } }
        let port = try #require(await inbox.waitReady())

        #expect(try await call(port, "POST", "/pair", body: Data(#"{"code":"000000"}"#.utf8)).0 == 403)
        let burnt = await inbox.newCode()
        for _ in 0..<5 { _ = try await call(port, "POST", "/pair", body: Data(#"{"code":"x"}"#.utf8)) }
        #expect(try await call(port, "POST", "/pair", body: Data(#"{"code":"\#(burnt)"}"#.utf8)).0 == 403, "после пяти промахов код сгорает")
        let code = await inbox.newCode()
        let (status, data, _) = try await call(port, "POST", "/pair", body: Data(#"{"code":"\#(code)","device":"OnePlus"}"#.utf8))
        #expect(status == 200)
        let token = try #require(try JSONDecoder().decode([String: String].self, from: data)["token"])
        #expect(try await call(port, "POST", "/pair", body: Data(#"{"code":"\#(code)"}"#.utf8)).0 == 403, "код одноразовый")

        let name = "2026-10-19_16-10-24_out_%2B7999.ogg"
        let audio = Data((0..<200_000).map { UInt8($0 % 251) })
        #expect(try await call(port, "PUT", "/files/\(name)", body: audio).0 == 401, "без токена нельзя")
        #expect(try await call(port, "HEAD", "/files/\(name)", token: token).0 == 404)
        #expect(try await call(port, "PUT", "/files/\(name)", token: token, body: audio,
                               headers: ["X-Content-SHA256": String(repeating: "0", count: 64)]).0 == 422)
        #expect(try await call(port, "PUT", "/files/\(name)", token: token, body: audio).0 == 201)
        #expect(try await call(port, "PUT", "/files/\(name)", token: token, body: audio).0 == 200, "повтор безопасен")
        #expect(try await call(port, "PUT", "/files/\(name)", token: token, body: Data(audio.prefix(10))).0 == 409)
        let head = try await call(port, "HEAD", "/files/\(name)", token: token)
        #expect(head.0 == 200 && head.2["Content-Length"] as? String == "200000")
        #expect(try await call(port, "PUT", "/files/..%2Fevil.ogg", token: token, body: audio).0 == 400)
        #expect(try await call(port, "GET", "/files/\(name)/transcript", token: token).0 == 202)

        let saved = dir.appendingPathComponent("inbox/2026-10-19_16-10-24_out_+7999.ogg")
        #expect(try Data(contentsOf: saved) == audio)
        #expect(await inbox.devices.map(\.name) == ["OnePlus"])
        #expect(try await call(port, "GET", "/status", token: token).0 == 200)

        // Звонок на телефоне: второе сообщение о том же звонке дополняет первое.
        let events = engine.bus.subscribe()
        #expect(try await call(port, "POST", "/call/start", token: token,
                               body: Data(#"{"call_id":"c1","number":"+7999","direction":"in","started_ms":1}"#.utf8)).0 == 204)
        #expect(try await call(port, "POST", "/call/start", token: token,
                               body: Data(#"{"call_id":"c1","number":"+7999","direction":"in","started_ms":1,"file":"a.ogg","recording_ms":2}"#.utf8)).0 == 204)
        #expect(try await call(port, "POST", "/call/end", token: token,
                               body: Data(#"{"call_id":"c1","ended_ms":9,"files":["a.ogg"]}"#.utf8)).0 == 204)
        var seen: [PhoneCall] = []
        for await e in events where e.kind == .call {
            if let c = e.call { seen.append(c) }
            if seen.count == 3 { break }
        }
        #expect(seen.last?.file == "a.ogg" && seen.last?.recording_ms == 2 && seen.last?.ended_ms == 9 && seen.last?.number == "+7999")

        // Телефон 0.4.0 еще ходит за делами: ни ошибки на экране, ни 401, от которого он забыл бы сопряжение.
        let wav = dir.appendingPathComponent("rec.m4a")
        try Data(audio.reversed()).write(to: wav)
        let rec = try engine.store.create(Call(files: [wav.path]), settings: Settings()).record
        let legacy = RawJSON.array([.object(["id": .string("p1"), "who": .string("я"), "what": .string("прислать счет")])])
        try engine.update(rec.id) { r in
            r.status = .done
            r.result = Transcript(duration: 5, summary: "## Коротко\nПро счет.\n## Пересказ\n- [0:01] Говорили.\n## Не решили\n- сроки")
            r.promises = legacy
        }
        #expect(try await call(port, "GET", "/promises", token: token).0 == 404)
        #expect(try await call(port, "POST", "/promises/\(rec.id)/p1", token: token, body: Data(#"{"done":true,"updated_ms":1}"#.utf8)).0 == 204)
        #expect(try await call(port, "POST", "/records/\(rec.id)/review", token: token).0 == 204)
        let (cardStatus, cardData, _) = try await call(port, "GET", "/records/\(rec.id)/phone", token: token)
        let card = try #require(try JSONSerialization.jsonObject(with: cardData) as? [String: Any])
        #expect(cardStatus == 200 && card["promises"] == nil && card["summary"] as? String == "## Коротко\nПро счет.")
        #expect(try engine.store.get(rec.id).promises == legacy, "дела прежних версий в файле записи не тронуты")
        let voice = try #require(try await engine.add([saved.path], settings: Settings()).first)
        #expect(try await call(port, "POST", "/files/\(name)/meta", token: token, body: Data(#"{"task":"mac:\#(rec.id):p1"}"#.utf8)).0 == 204)
        let kept = try engine.store.get(voice.id)
        #expect(kept.task == nil && kept.trashed == nil, "голос к делу из разговора - обычная запись")

        #expect(try await call(port, "DELETE", "/pair", token: token).0 == 204)
        #expect(try await call(port, "GET", "/status", token: token).0 == 401, "после отвязки токен не действует")
    }

    /// Ручная отправка заново: убранное с Мака и лежащее в корзине снова живая запись, живую повтор не трогает.
    @Test func sendAgainRevivesRemovedRecord() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("again-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let engine = Engine(store: try Store(dir: dir.appendingPathComponent("records"))) { _, _ in Transcript() }
        let inbox = PhoneInbox(engine: engine, inbox: dir.appendingPathComponent("inbox"), stateFile: dir.appendingPathComponent("phones.json"))
        try await inbox.start(port: 0, loopback: true, sockets: PhoneInbox.socketsOnly)
        defer { Task { await inbox.stop() } }
        let port = try #require(await inbox.waitReady())
        let code = await inbox.newCode()
        let paired = try await call(port, "POST", "/pair", body: Data(#"{"code":"\#(code)"}"#.utf8))
        let token = try #require(try JSONDecoder().decode([String: String].self, from: paired.1)["token"])
        struct Again: Decodable { var id: String; var again: Bool }
        let again = { () async throws -> Again in
            let (status, data, _) = try await call(port, "POST", "/files/2026-12-07_15-06-24_out_%2B7999.ogg/again", token: token)
            try #require(status == 200)
            return try JSONDecoder().decode(Again.self, from: data)
        }

        #expect(try await call(port, "POST", "/files/2026-12-07_15-06-24_out_%2B7999.ogg/again", token: token).0 == 404,
                "файла нет - телефон шлет его PUT")
        #expect(try await call(port, "PUT", "/files/2026-12-07_15-06-24_out_%2B7999.ogg", token: token,
                               body: Data((0..<100_000).map { UInt8($0 % 251) })).0 == 201)
        let first = try await again()
        #expect(first.again)
        let still = try await again()
        #expect(still.id == first.id && !still.again)

        try await engine.forgetHere(first.id)
        let back = try await again()
        #expect(back.id == first.id && back.again && !engine.store.blocked().contains(first.id))
        #expect(engine.store.deletions()[first.id] == nil, "иначе телефон получит запись еще и как удаленную")

        _ = try await engine.trash(first.id)
        #expect(try await again().again && engine.store.card(first.id)?.trashed == nil)
    }
}

@Suite struct USBPullTests {
    @Test func takesOnlyFinishedVisibleFiles() {
        let list = """
        120000 1000 /sdcard/Calls/2026-10-19_16-10-24_out_+7999.ogg
        5000 1990 /sdcard/Calls/2026-10-19_16-20-00_in_+7000.ogg
        800 1000 /sdcard/Recordings/Simple Record/.pending-2026-10-19_16-30-00_in_+7000.ogg
        0 900 /sdcard/Calls/2026-10-19_15-00-00_in_+7000_incomplete.ogg
        64000 900 /sdcard/Recordings/Simple Record/2026-10-19_14-00-00_in_Мама_part2.ogg
        """
        let got = PhoneInbox.ready(list, now: 2000)
        #expect(got.map(\.path) == ["/sdcard/Calls/2026-10-19_16-10-24_out_+7999.ogg",
                                    "/sdcard/Recordings/Simple Record/2026-10-19_14-00-00_in_Мама_part2.ogg"],
                "свежий файл, скрытый .pending- и пустой не берём; пробел в пути не мешает")
    }
}

/// Живой телефон на кабеле: SIMPLE_TALK_PHONE=<серийный номер> swift test --filter livePull. Файлы - во временную папку.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SIMPLE_TALK_PHONE"] != nil))
func livePull() async throws {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pull-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    let engine = Engine(store: try Store(dir: dir.appendingPathComponent("records"))) { _, _ in Transcript() }
    let inbox = PhoneInbox(engine: engine, inbox: dir.appendingPathComponent("inbox"), stateFile: dir.appendingPathComponent("p.json"))
    try FileManager.default.createDirectory(at: inbox.inbox, withIntermediateDirectories: true)
    await inbox.pull(from: ProcessInfo.processInfo.environment["SIMPLE_TALK_PHONE"]!)
    let got = try FileManager.default.contentsOfDirectory(atPath: inbox.inbox.path)
    print("забрано:", got.count, got.prefix(3))
    #expect(!got.isEmpty)
}

@Suite struct RangeTests {
    @Test func byteRangeForms() throws {
        #expect(try HTTPResponse.byteRange(nil, size: 100) == nil)
        #expect(try HTTPResponse.byteRange("bytes=0-9", size: 100) == 0..<10)
        #expect(try HTTPResponse.byteRange("bytes=90-", size: 100) == 90..<100)
        #expect(try HTTPResponse.byteRange("bytes=-30", size: 100) == 70..<100)
        #expect(try HTTPResponse.byteRange("bytes=50-500", size: 100) == 50..<100, "конец за файлом обрезается")
        #expect(throws: HTTPError.self) { try HTTPResponse.byteRange("bytes=100-", size: 100) }
        #expect(throws: HTTPError.self) { try HTTPResponse.byteRange("items=1-2", size: 100) }
    }
}
