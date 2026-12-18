import Foundation
import TalkCore
import TalkEngine

/// Маршруты API поверх движка. Описание протокола - docs/api.md.
public struct API: Sendable {
    let engine: Engine
    let recorder: RecorderControl?
    let assistant: Assistant?
    let heartbeat: Duration
    /// Куда класть файлы, загруженные через /records/upload: у веб-интерфейса нет путей к файлам пользователя.
    let imports: URL
    /// Приём с телефона, если им управляет веб-интерфейс; на Маке - настройки приложения.
    let phone: PhoneInbox?
    /// Настройки окна на Windows и Linux; на Маке их держит приложение, и /settings нет.
    let options: EngineOptions?
    /// Папки под наблюдением и выгрузка в Obsidian - тоже только без приложения Мака.
    let watcher: FolderWatcher?
    let vault: VaultSync?
    let chats: ChatWatcher?
    /// Загрузка модели и сервера помощника вне Мака; на Маке их качает приложение.
    let helper: HelperSetup?
    let setup = Setup()

    public init(engine: Engine, recorder: RecorderControl? = nil, assistant: Assistant? = nil, heartbeat: Duration = .seconds(15),
                imports: URL = Paths.data.appendingPathComponent("imports", isDirectory: true), phone: PhoneInbox? = nil,
                options: EngineOptions? = nil, watcher: FolderWatcher? = nil, vault: VaultSync? = nil, chats: ChatWatcher? = nil,
                helper: HelperSetup? = nil) {
        self.engine = engine
        self.options = options
        self.helper = helper
        self.recorder = recorder
        self.assistant = assistant
        self.heartbeat = heartbeat
        self.imports = imports
        self.phone = phone
        self.watcher = watcher
        self.vault = vault
        self.chats = chats
    }

    /// Как расшифровывать записи, добавленные без своих настроек.
    var defaults: Settings { options?.current.record ?? Settings() }

    public func handle(_ req: HTTPRequest) async -> HTTPResponse {
        do {
            return try await route(req)
        } catch let e as HTTPError {
            return APIServer.error(e)
        } catch let e as StoreError {
            if case .notFound = e { return APIServer.error(HTTPError(404, e.localizedDescription)) }
            return APIServer.error(HTTPError(400, e.localizedDescription))
        } catch let e as QueueError {
            return APIServer.error(HTTPError(409, e.localizedDescription))
        } catch is DecodingError {
            return APIServer.error(HTTPError(400, "не разобрал JSON запроса"))
        } catch {
            return APIServer.error(HTTPError(500, error.localizedDescription))
        }
    }

    private func route(_ req: HTTPRequest) async throws -> HTTPResponse {
        let m = Matcher(req)
        if m("GET", "status") {
            let state = await helper?.state
            return try json(ServerStatus(version: version, ready: engine.transcriber.ready, missingTools: engine.transcriber.missingTools,
                                         appleSilicon: Worker.appleSilicon, recorder: recorder != nil, detects: recorder?.detects ?? false,
                                         llm: state?.ready, helper: state?.text))
        }
        if m("GET", "setup") {
            return try json(await setup.state(engine.transcriber))
        }
        if m("POST", "setup") {
            await setup.start(engine.transcriber)
            return try json(await setup.state(engine.transcriber), status: 202)
        }
        if m("GET", "phones") {
            return try json(await phones(code: nil))
        }
        if m("POST", "phones/code") {
            let p = try phoneInbox()
            if await !p.running { try await p.start() }
            return try json(await phones(code: await p.newCode()))
        }
        if let id = m("DELETE", "phones/:id") {
            let p = try phoneInbox()
            guard let d = await p.devices.first(where: { $0.id == id }) else { throw HTTPError(404, "нет такого телефона") }
            await p.forget(d)
            return HTTPResponse(status: 204)
        }
        if m("GET", "records") {
            let q = req.query["search"] ?? ""
            let current = engine.queue.progress
            let search = q.trimmingCharacters(in: .whitespaces).isEmpty ? nil : engine.store.searchFixing(q)
            let list = engine.store.cards().filter { search?.ids.contains($0.id) ?? true }
                .map { RecordSummary($0, progress: current?.id == $0.id ? current?.progress : nil) }
            var resp = try json(list)
            // Нашлось только после исправления опечатки: исправленный запрос - заголовком, тело списка прежнее.
            if let fixed = search?.fixed { resp.headers["X-Search-Fixed"] = fixed.addingPercentEncoding(withAllowedCharacters: .alphanumerics) }
            return resp
        }
        if m("POST", "records") {
            let body = try decode(AddRequest.self, req)
            guard !body.paths.isEmpty else { throw HTTPError(400, "нужны пути к файлам") }
            let recs = try await engine.add(body.paths, settings: body.settings ?? defaults)
            return try json(recs.map { RecordSummary($0) }, status: 201)
        }
        if m("POST", "records/upload") {
            guard let file = req.file else { throw HTTPError(400, "файл приходит телом application/octet-stream") }
            let name = URL(fileURLWithPath: req.query["name"] ?? "").lastPathComponent
            guard audioExtensions.contains((name as NSString).pathExtension.lowercased()) else {
                throw HTTPError(400, "не звуковой файл: \(name)")
            }
            let dir = imports.appendingPathComponent(UUID().uuidString.prefix(8).lowercased(), isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let to = dir.appendingPathComponent(name)
            try FileManager.default.moveItem(at: file, to: to)
            let body = req.query["settings"].flatMap { try? Wire.decoder.decode(Settings.self, from: Data($0.utf8)) }
            let recs = try await engine.add([to.path], settings: body ?? defaults)
            return try json(recs.map { RecordSummary($0) }, status: 201)
        }
        if let id = m("GET", "records/:id/audio") {
            let r = try engine.store.get(id)
            let part = Int(req.query["part"] ?? "") ?? 1
            guard part >= 1, part <= r.files.count else { throw HTTPError(404, "у записи нет части \(part)") }
            return try HTTPResponse.file(URL(fileURLWithPath: r.files[part - 1]), range: req.headers["range"])
        }
        if let id = m("GET", "records/:id") {
            return try json(RecordDetail(engine.store.get(id)))
        }
        if let id = m("PATCH", "records/:id") {
            let body = try decode(PatchRequest.self, req)
            var r = try engine.update(id) { r in
                if let t = body.title?.trimmingCharacters(in: .whitespaces), !t.isEmpty { r.title = t }
            }
            for (voice, name) in body.names ?? [:] {
                r = try engine.rename(id, voice: voice, to: name)
            }
            return try json(RecordDetail(r))
        }
        // Как "Удалить везде" в приложении: в корзину на 30 дней, удаление уходит и на телефон;
        // forever=1 - стереть сразу, как "Стереть сейчас" в корзине.
        if let id = m("DELETE", "records/:id") {
            if req.query["forever"] == "1" {
                _ = try engine.store.get(id)
                await engine.purge(id)
            } else {
                try await engine.trash(id)
            }
            return HTTPResponse(status: 204)
        }
        if let id = m("POST", "records/:id/restore") {
            return try json(RecordSummary(engine.restore(id)))
        }
        if m("GET", "trash") {
            return try json(engine.store.trash().map { RecordSummary($0) })
        }
        // Убрать только с этого компьютера: телефон запись оставляет, а сюда она больше не придёт.
        if let id = m("POST", "records/:id/forget") {
            try await engine.forgetHere(id)
            return HTTPResponse(status: 204)
        }
        if let id = m("POST", "records/:id/swap") {
            let body = try decode(SwapRequest.self, req)
            return try json(RecordDetail(engine.swapNames(id, body.a, body.b)))
        }
        if let id = m("GET", "records/:id/misnamed") {
            guard let x = engine.misnamed(try engine.store.get(id)) else { return HTTPResponse(status: 204) }
            return try json(Misnamed(voice: x.voice, other: x.other, source: x.source))
        }
        if let id = m("POST", "records/:id/reject") {
            let body = try decode(VoiceRequest.self, req)
            return try json(RecordDetail(engine.rejectGuess(id, voice: body.voice)))
        }
        if let id = m("POST", "records/:id/people") {
            let body = try decode(PeopleRequest.self, req)
            return try json(RecordDetail(engine.setPeople(id, add: body.add ?? [], remove: body.remove ?? [])))
        }
        if let id = m("GET", "records/:id/participants") {
            guard let card = engine.store.card(id) else { throw HTTPError(404, "нет записи \(id)") }
            return try json(engine.participants(card).map { ParticipantInfo(name: $0.name, numbers: $0.numbers) })
        }
        if let id = m("PUT", "records/:id/topic") {
            let body = try decode(TopicRequest.self, req)
            if let name = body.name?.trimmingCharacters(in: .whitespaces), !name.isEmpty {
                _ = try engine.newTopic(name, for: id)
                return try json(RecordDetail(engine.store.get(id)))
            }
            return try json(RecordDetail(engine.setTopic(id, topic: body.topic)))
        }
        if let id = m("GET", "records/:id/suggested-topic") {
            guard let card = engine.store.card(id) else { throw HTTPError(404, "нет записи \(id)") }
            guard let t = engine.suggestedTopic(card) else { return HTTPResponse(status: 204) }
            return try json(t)
        }
        if let id = m("POST", "records/:id/edit") {
            let body = try decode(EditRequest.self, req)
            let r = try engine.edit(id, from: body.from, to: body.to, text: body.text, speaker: body.speaker)
            return try json(RecordDetail(r))
        }
        if let id = m("POST", "records/:id/retry") {
            let body = req.body.isEmpty ? RetryRequest() : try decode(RetryRequest.self, req)
            try await engine.queue.add(id, settings: body.settings)
            return try json(RecordSummary(engine.store.get(id)))
        }
        if let id = m("POST", "records/:id/cancel") {
            try await engine.queue.cancel(id)
            return try json(RecordSummary(engine.store.get(id)))
        }
        if let id = m("POST", "records/:id/summary") {
            let body = try decode(SummaryRequest.self, req)
            let llm = body.llm?.isEmpty == false ? body.llm! : (options.map { $0.current.assistant ? $0.current.llm : "" } ?? "")
            guard !llm.isEmpty else { throw HTTPError(409, "помощник выключен") }
            return try json(RecordDetail(await engine.summarize(id, llm: llm)))
        }
        if let id = m("POST", "records/:id/notes") {
            let body = try decode(NoteRequest.self, req)
            return try json(RecordDetail(engine.addNote(id, text: body.text, at: body.at)))
        }
        if let p = m.params("PATCH", "records/:id/notes/:note") {
            let (id, note) = (p[0], p[1])
            let body = try decode(NoteEditRequest.self, req)
            var r = try engine.store.get(id)
            if let text = body.text { r = try engine.editNote(id, note: note, text: text) }
            if body.move == true { r = try engine.moveNote(id, note: note, at: body.at) }
            return try json(RecordDetail(r))
        }
        // Флажок без подписи: убрать или подписать - тогда он становится пометкой.
        if let p = m.params("DELETE", "records/:id/marks/:at") {
            let (id, at) = (p[0], p[1])
            guard let t = Double(at) else { throw HTTPError(400, "секунда флажка - число") }
            return try json(RecordDetail(engine.removeMark(id, at: t)))
        }
        if let p = m.params("POST", "records/:id/marks/:at/sign") {
            let (id, at) = (p[0], p[1])
            guard let t = Double(at) else { throw HTTPError(400, "секунда флажка - число") }
            let body = try decode(TextRequest.self, req)
            return try json(RecordDetail(engine.signMark(id, at: t, text: body.text)))
        }
        if let id = m("POST", "records/:id/promises") {
            let body = try decode(PromiseRequest.self, req)
            return try json(RecordDetail(engine.addPromise(id, who: body.who, what: body.what, due: body.due ?? "", at: body.at ?? 0)))
        }
        if let p = m.params("PATCH", "records/:id/promises/:promise") {
            let (id, promise) = (p[0], p[1])
            let b = try decode(PromisePatch.self, req)
            return try json(RecordDetail(engine.setPromise(id, promise: promise, done: b.done, state: b.state, due: b.due, what: b.what, body: b.body)))
        }
        if m("GET", "settings") {
            guard let options else { throw HTTPError(404, "на Маке настройки - в приложении") }
            return try json(options.current)
        }
        if m("PATCH", "settings") {
            guard let options else { throw HTTPError(404, "на Маке настройки - в приложении") }
            let body = try decode(SettingsPatch.self, req)
            var s = options.current
            if let name = body.selfName { s.selfName = name.trimmingCharacters(in: .whitespacesAndNewlines) }
            if let d = body.diarize { s.diarize = d }
            if let models = body.models {
                guard EngineSettings.modelChoices.contains(models) else { throw HTTPError(400, "нет такого набора моделей") }
                s.models = models
            }
            if let now = body.transcribeNow { s.transcribeNow = now }
            if let mode = body.autoRecord {
                guard EngineSettings.autoRecordModes.contains(mode) else { throw HTTPError(400, "autoRecord - ask, auto или off") }
                s.autoRecord = mode
            }
            if let path = body.vault {
                let p = path.trimmingCharacters(in: .whitespacesAndNewlines)
                guard p.isEmpty || Self.isFolder(p) else { throw HTTPError(422, "нет такой папки: \(p)") }
                s.vault = p
            }
            if let on = body.assistant { s.assistant = on }
            if let llm = body.llm {
                guard EngineSettings.llmChoices.contains(llm) else { throw HTTPError(400, "нет такой модели помощника") }
                s.llm = llm
            }
            if let now = body.summaryNow { s.summaryNow = now }
            try options.set(s)
            engine.me.value = s.selfName
            // Имя хозяина тоже на страницах людей.
            await vault?.poke(after: .zero)
            if s.assistant {
                await helper?.prepare()
                await assistant?.catchUp()
            }
            return try json(s)
        }
        if m("GET", "voices") {
            let list = engine.voices.all.map { VoiceInfo(name: $0.name, count: $0.count) }
            return try json(list.sorted { $0.name.lowercased() < $1.name.lowercased() })
        }
        if m("GET", "folders") {
            return try json(await folders())
        }
        if m("POST", "folders") {
            let w = try folderWatcher()
            let b = try decode(FolderRequest.self, req)
            let p = b.path.trimmingCharacters(in: .whitespacesAndNewlines)
            guard Self.isFolder(p) else { throw HTTPError(422, "нет такой папки: \(p)") }
            await w.add(URL(fileURLWithPath: p, isDirectory: true), importExisting: b.importExisting ?? false)
            return try json(await folders(), status: 201)
        }
        if m("DELETE", "folders") {
            let w = try folderWatcher()
            guard let p = req.query["path"], !p.isEmpty else { throw HTTPError(400, "нужен path") }
            await w.remove(URL(fileURLWithPath: p, isDirectory: true))
            return HTTPResponse(status: 204)
        }
        if m("GET", "usage") {
            let cards = engine.store.cards()
            let seconds = cards.filter(\.done).reduce(0) { $0 + ($1.duration ?? 0) }
            let (models, other) = await Task.detached(priority: .utility) {
                (DiskUsage.size(Models.dir), DiskUsage.size(Paths.data, skipping: Models.dir))
            }.value
            let log = FileManager.default.fileExists(atPath: Log.file.path) ? Self.native(Log.file) : nil
            return try json(UsageInfo(data: Self.native(Paths.data), log: log, models: models, other: other, records: cards.count,
                                      seconds: seconds, people: engine.people().count))
        }
        if m("GET", "chats") {
            return try json(await chatsState())
        }
        if m("PUT", "chats/watch") {
            let w = try chatWatcher()
            let on = try decode(WatchRequest.self, req).on
            await w.setEnabled(on)
            // Выгрузки, пришедшие, пока слежение было выключено, разбираются в фоне.
            if on { Task { await w.scan() } }
            return try json(await chatsState())
        }
        if let key = m("PATCH", "chats/:key") {
            _ = try chatWatcher()
            guard let info = engine.chats.get(key) else { throw HTTPError(404, "нет такого чата") }
            let b = try decode(ChatPatch.self, req)
            try engine.setChat(key, folder: b.folder.map { $0.isEmpty ? nil : $0 }, topic: b.topic.map { $0.isEmpty ? nil : $0 },
                               names: b.names ?? [:])
            if let d = b.decision, d != info.decision { try await engine.decideChat(key, d, settings: defaults) }
            guard let now = engine.chats.get(key) else { throw HTTPError(404, "нет такого чата") }
            return try json(chatSummary(now))
        }
        if m("GET", "vault") {
            return try json(await vaultSync().state)
        }
        if m("POST", "vault/sync") {
            let v = try vaultSync()
            await v.run()
            return try json(await v.state)
        }
        if m("GET", "people") {
            return try json(engine.people())
        }
        if m("POST", "people/rename") {
            let body = try decode(RenameRequest.self, req)
            try engine.renamePerson(body.from, to: body.to)
            return HTTPResponse(status: 204)
        }
        // Имя номера телефона: подписывает звонки с ним везде.
        if m("POST", "numbers") {
            let body = try decode(NumberRequest.self, req)
            engine.nameNumber(body.number, body.name)
            return HTTPResponse(status: 204)
        }
        if m("GET", "topics") {
            return try json(req.query["all"] == "1" ? engine.topics.all.filter { !$0.deleted } : engine.topics.open)
        }
        if m("POST", "topics") {
            let body = try decode(TextRequest.self, req)
            let name = body.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !name.isEmpty else { throw HTTPError(400, "нужно название темы") }
            return try json(engine.newTopic(name), status: 201)
        }
        // Имя, архив, люди или удаление - правка темы целиком: позднее время побеждает и на телефоне.
        if let id = m("PATCH", "topics/:id") {
            let body = try decode(TopicPatch.self, req)
            guard var t = engine.topics.get(id) else { throw HTTPError(404, "нет темы \(id)") }
            if let name = body.name?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty { t.name = name }
            if let a = body.archived { t.archived = a }
            if let people = body.people { t.people = people }
            t.updated_ms = max(Engine.ms(Date()), t.updated_ms + 1)
            return try json(engine.putTopic(t))
        }
        if let id = m("DELETE", "topics/:id") {
            guard var t = engine.topics.get(id) else { throw HTTPError(404, "нет темы \(id)") }
            t.deleted = true
            t.updated_ms = max(Engine.ms(Date()), t.updated_ms + 1)
            _ = try engine.putTopic(t)
            return HTTPResponse(status: 204)
        }
        if let id = m("POST", "topics/:id/merge") {
            let body = try decode(MergeRequest.self, req)
            guard let t = try engine.mergeTopic(id, into: body.into) else { throw HTTPError(404, "нет темы \(body.into)") }
            return try json(t)
        }
        if m("GET", "todos/parse") {
            let p = DueDate.split(req.query["text"] ?? "", from: Date())
            return try json(DueSplit(title: p.title, dueOn: p.due.map(Todo.day.string), phrase: p.phrase))
        }
        if m("GET", "todos") {
            return try json(engine.todos.live)
        }
        if m("POST", "todos") {
            let b = try decode(TodoRequest.self, req)
            var t = Todo(title: (b.title ?? "").trimmingCharacters(in: .whitespaces), body: b.body ?? "", items: b.items ?? [],
                         dueOn: b.dueOn.flatMap { $0.isEmpty ? nil : $0 }, dueTime: b.dueTime.flatMap { $0.isEmpty ? nil : $0 },
                         record: b.record, at: b.at)
            t.topic = b.topic
            t.person = b.person
            t.pinned = b.pinned ?? false
            engine.todos.create(t)
            return try json(engine.todos.get(t.id) ?? t, status: 201)
        }
        if let id = m("PATCH", "todos/:id") {
            let b = try decode(TodoRequest.self, req)
            guard engine.todos.get(id) != nil else { throw HTTPError(404, "нет задачи \(id)") }
            var fields: [Todo.Field] = []
            if b.title != nil { fields.append(.title) }
            if b.body != nil { fields.append(.body) }
            if b.items != nil { fields.append(.items) }
            if b.dueOn != nil || b.dueTime != nil { fields.append(.due) }
            if b.done != nil { fields.append(.done) }
            if b.pinned != nil { fields.append(.pinned) }
            if b.topic != nil { fields.append(.topic) }
            if b.person != nil { fields.append(.person) }
            engine.todos.edit(id, fields) { t in
                if let v = b.title { t.title = v }
                if let v = b.body { t.body = v }
                if let v = b.items { t.items = v }
                if let v = b.dueOn { t.dueOn = v.isEmpty ? nil : v }
                if let v = b.dueTime { t.dueTime = v.isEmpty ? nil : v }
                if let v = b.done { t.done = v }
                if let v = b.pinned { t.pinned = v }
                if let v = b.topic { t.topic = v.isEmpty ? nil : v }
                if let v = b.person { t.person = v.name.isEmpty ? nil : v }
            }
            return try json(engine.todos.get(id))
        }
        if let id = m("DELETE", "todos/:id") {
            engine.todos.remove(id)
            return HTTPResponse(status: 204)
        }
        if m("GET", "words") {
            return try json(engine.words.active)
        }
        if m("POST", "words") {
            let b = try decode(WordRequest.self, req)
            let w = b.word.trimmingCharacters(in: .whitespaces)
            guard !w.isEmpty else { throw HTTPError(400, "нужно слово") }
            engine.words.add(word: w, kind: b.kind ?? (w.first?.isUppercase == true ? "name" : "term"))
            return try json(engine.words.active, status: 201)
        }
        if let key = m("DELETE", "words/:key") {
            engine.words.remove(key)
            return HTTPResponse(status: 204)
        }
        if let name = m("DELETE", "voices/:name") {
            engine.voices.forget(name)
            return HTTPResponse(status: 204)
        }
        if let id = m("POST", "records/:id/relocate") {
            let body = try decode(RelocateRequest.self, req)
            return try json(RecordSummary(engine.store.relocate(id, to: body.files)))
        }
        if let id = m("GET", "records/:id/export") {
            let name = req.query["format"] ?? "md"
            guard let format = Format(rawValue: name) else {
                throw HTTPError(400, "формат \(name) не знаю, есть: \(Format.allCases.map(\.rawValue).joined(separator: ", "))")
            }
            let r = try engine.store.get(id)
            guard r.result != nil else { throw HTTPError(409, "запись ещё не расшифрована") }
            return HTTPResponse(headers: ["Content-Type": format.contentType], body: try format.render(r.view))
        }
        if m("GET", "queue") {
            let current = engine.queue.progress
            let queued = engine.store.cards().filter { $0.status == .queued }
                .sorted { ($0.queuedAt ?? $0.created) < ($1.queuedAt ?? $1.created) }.map(\.id)
            return try json(QueueState(current: current?.id, progress: current?.progress, queued: queued))
        }
        if m("POST", "ask") {
            guard let assistant, await assistant.enabled else { throw HTTPError(503, "помощник выключен: включите его в настройках приложения") }
            let body = try decode(AskRequest.self, req)
            return try json(await assistant.ask(body.question))
        }
        if m("GET", "promises") {
            let open = req.query["open"] == "1"
            let list = engine.store.cards().flatMap { r in
                (r.promises ?? []).filter { !open || !$0.done }.map { PromiseItem(record: r.id, title: r.title, date: r.recorded, promise: $0) }
            }
            return try json(list)
        }
        if m("GET", "events") {
            return events()
        }
        if m("GET", "rec") {
            return try json(await rec().status())
        }
        if m("GET", "rec/apps") {
            return try json(await rec().apps())
        }
        if let action = m("POST", "rec/:action") {
            let r = try rec()
            switch action {
            case "start": try await r.start(app: (req.body.isEmpty ? RecStartRequest() : try decode(RecStartRequest.self, req)).app)
            case "stop":
                let q = req.body.isEmpty ? RecStopRequest() : try decode(RecStopRequest.self, req)
                return try json(await r.stop(transcribe: q.transcribe ?? true))
            case "pause": try await r.pause()
            case "resume": try await r.resume()
            case "mark": try await r.mark((req.body.isEmpty ? MarkRequest() : try decode(MarkRequest.self, req)).note ?? "")
            case "note": try await r.note(try decode(NoteRequest.self, req).text)
            default: throw HTTPError(404, "нет такой команды записи: \(action)")
            }
            return try json(await r.status())
        }
        throw HTTPError(404, "нет такого адреса: \(req.method) \(req.path)")
    }

    private func phoneInbox() throws -> PhoneInbox {
        guard let phone else { throw HTTPError(503, "приёмом с телефона управляют настройки приложения") }
        return phone
    }

    private func phones(code: String?) async throws -> PhonesState {
        let p = try phoneInbox()
        return PhonesState(running: await p.running, port: await p.port, code: code, devices: await p.devices)
    }

    private func folderWatcher() throws -> FolderWatcher {
        guard let watcher else { throw HTTPError(404, "на Маке папки - в настройках приложения") }
        return watcher
    }

    private func chatWatcher() throws -> ChatWatcher {
        guard let chats else { throw HTTPError(404, "на Маке переписки - в настройках приложения") }
        return chats
    }

    private func chatsState() async throws -> ChatsState {
        let w = try chatWatcher()
        return ChatsState(watching: await w.enabled, folder: Self.native(ChatWatcher.folder), chats: engine.chats.all.map(chatSummary))
    }

    private func chatSummary(_ c: ChatInfo) -> ChatSummary {
        let file = engine.chats.textFile(c.id)
        let text = c.decision == .yes && FileManager.default.fileExists(atPath: file.path) ? Self.native(file) : nil
        return ChatSummary(c, text: text)
    }

    private func vaultSync() throws -> VaultSync {
        guard let vault else { throw HTTPError(404, "на Маке выгрузка - в настройках приложения") }
        return vault
    }

    /// Папка приёма с телефона под наблюдением всегда, в списке её нет.
    private func folders() async throws -> [String] {
        let inbox = phone?.inbox.standardizedFileURL.path
        return try await folderWatcher().watched.filter { $0.standardizedFileURL.path != inbox }.map(Self.native)
    }

    static func isFolder(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return !path.isEmpty && FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
    }

    /// Путь как его пишет система: на Windows C:\Users\..., а не /C:/Users/....
    static func native(_ url: URL) -> String {
        url.withUnsafeFileSystemRepresentation { $0.map { String(cString: $0) } } ?? url.path
    }

    private func rec() throws -> RecorderControl {
        guard let recorder else { throw HTTPError(503, "запись созвона работает только в приложении SimpleTalk") }
        return recorder
    }

    /// Поток событий SSE; комментарий раз в heartbeat держит соединение и показывает, что клиент ещё здесь.
    private func events() -> HTTPResponse {
        let sub = engine.bus.subscribe()
        let (stream, cont) = AsyncStream<Data>.makeStream()
        let pump = Task {
            for await e in sub {
                if let data = try? Wire.encoder.encode(e) {
                    cont.yield(Data("event: \(e.kind.rawValue)\ndata: ".utf8) + data + Data("\n\n".utf8))
                }
            }
            cont.finish()
        }
        let beat = Task { [heartbeat] in
            while !Task.isCancelled {
                try? await Task.sleep(for: heartbeat)
                cont.yield(Data(": ping\n\n".utf8))
            }
        }
        cont.onTermination = { _ in
            pump.cancel()
            beat.cancel()
        }
        cont.yield(Data(": ok\n\n".utf8))
        return HTTPResponse(headers: ["Content-Type": "text/event-stream", "Cache-Control": "no-cache"], stream: stream)
    }

    private func json(_ value: some Encodable, status: Int = 200) throws -> HTTPResponse {
        HTTPResponse(status: status, headers: ["Content-Type": "application/json"], body: try Wire.encoder.encode(value))
    }

    private func decode<T: Decodable>(_ type: T.Type, _ req: HTTPRequest) throws -> T {
        try Wire.decoder.decode(type, from: req.body)
    }
}

/// Сопоставляет метод и путь с шаблоном вида "records/:id/edit"; возвращает значение параметра.
struct Matcher {
    let method: String
    let parts: [Substring]

    init(_ req: HTTPRequest) {
        method = req.method
        parts = req.path.split(separator: "/")
    }

    func callAsFunction(_ method: String, _ pattern: String) -> Bool {
        params(method, pattern) != nil
    }

    func callAsFunction(_ method: String, _ pattern: String) -> String? {
        params(method, pattern)?.first
    }

    /// Части пути на местах ":имя", по порядку; nil - адрес не тот.
    func params(_ method: String, _ pattern: String) -> [String]? {
        let p = pattern.split(separator: "/")
        guard method == self.method, p.count == parts.count else { return nil }
        var out: [String] = []
        for (a, b) in zip(p, parts) {
            if a.hasPrefix(":") {
                out.append(String(b).removingPercentEncoding ?? String(b))
            } else if a != b {
                return nil
            }
        }
        return out
    }
}

extension Format {
    var contentType: String {
        switch self {
        case .md: return "text/markdown; charset=utf-8"
        case .txt: return "text/plain; charset=utf-8"
        case .srt: return "application/x-subrip; charset=utf-8"
        case .vtt: return "text/vtt; charset=utf-8"
        case .json: return "application/json"
        case .docx: return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
        }
    }
}
