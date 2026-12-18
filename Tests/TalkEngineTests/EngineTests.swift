import Foundation
import Testing
import TalkCore
@testable import TalkEngine

func tempDir() throws -> URL {
    let d = FileManager.default.temporaryDirectory.appendingPathComponent("talk-" + UUID().uuidString)
    try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
    return d
}

func audio(_ dir: URL, _ name: String) throws -> String {
    let f = dir.appendingPathComponent(name)
    try Data(name.utf8).write(to: f)
    return f.path
}

@Suite struct StoreTests {
    @Test func catalogFollowsFilesAndFindsWords() throws {
        let dir = try tempDir()
        let recs = dir.appendingPathComponent("records")
        let store = try Store(dir: recs)
        let a = try store.create(Call(files: [try audio(dir, "склад.wav")]), settings: Settings()).record
        let b = try store.create(Call(files: [try audio(dir, "второй.wav")]), settings: Settings()).record
        try store.update(a.id) { r in
            r.setResult(Transcript(summary: "Договорились о поставке", segments: [Seg(start: 0, end: 4, speaker: "S0", text: "Привезём в среду на Складскую")]))
            r.status = .done
        }
        try store.update(b.id) { $0.names = ["S0": "Фёдор"] }
        #expect(store.search("складск") == [a.id], "слово находится по началу")
        #expect(store.search("ПОСТАВКЕ") == [a.id], "регистр не важен, выжимка тоже ищется")
        #expect(store.search("фёдор") == [b.id], "ё и е одно и то же, имена голосов ищутся")
        #expect(store.search("среду складскую") == [a.id] && store.search("среду фёдор").isEmpty, "нужны все слова")
        #expect(store.search("поставка складская") == [a.id], "другая форма слова находится по основе")
        #expect(store.search("среда скла") == [a.id], "последнее слово - по началу, пока его дописывают")
        #expect(store.card(a.id)?.words == 5 && store.card(a.id)?.talk.first?.seconds == 4)
        #expect(store.searchFixing("пставке") == ([a.id], "поставке"), "пропущенная буква")
        #expect(store.searchFixing("пставке сладскую") == ([a.id], "поставке складскую"), "по опечатке в каждом слове")
        #expect(store.searchFixing("федтор").fixed == "федор", "лишняя буква в имени")
        #expect(store.searchFixing("поставке").fixed == nil, "без опечатки ничего не правим")
        #expect(store.searchFixing("самолёт").ids.isEmpty, "непохожее слово не подменяется")

        // Файл поменяли мимо хранилища (другая версия приложения, синхронизация): при открытии каталог догоняет.
        var edited = try store.get(b.id)
        edited.title = "Переименован снаружи"
        try JSONEncoder.pretty.encode(edited).write(to: recs.appendingPathComponent(b.id + ".json"))
        try FileManager.default.removeItem(at: recs.appendingPathComponent(a.id + ".json"))
        let reopened = try Store(dir: recs)
        #expect(reopened.cards().map(\.title) == ["Переименован снаружи"])
        #expect(reopened.search("складск").isEmpty, "удалённая запись ушла и из поиска")
    }

    @Test func editsSurviveReload() throws {
        let dir = try tempDir()
        let file = try audio(dir, "звонок.wav")
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let (rec, created) = try store.create(Call(files: [file]), settings: Settings())
        #expect(created && rec.title == "звонок")
        #expect(try store.create(Call(files: [file]), settings: Settings()).created == false, "тот же звук - та же запись")

        try store.update(rec.id) { r in
            r.setResult(Transcript(segments: [
                Seg(start: 0, end: 1, speaker: "S0", text: "алло"),
                Seg(start: 1, end: 2, speaker: "S0", text: "слышно", unsure: ["слышно"]),
                Seg(start: 3, end: 4, speaker: "S1", text: "да"),
            ]))
            r.status = .done
        }
        try store.update(rec.id) { r in
            r.names = ["S0": "Олег", "S1": "Глеб"]
            try r.edit(from: 0, to: 1, text: "Алло, слышно?", speaker: nil)
        }
        try store.update(rec.id) { try $0.edit(from: 2, to: 2, text: nil, speaker: "S0") }

        let got = try Store(dir: dir.appendingPathComponent("records")).get(rec.id)
        let md = String(decoding: try Format.md.render(got.view), as: UTF8.self)
        #expect(md.contains("Олег: Алло, слышно? да"), "правленая реплика склеилась со следующей:\n\(md)")
        #expect(!md.contains("[?]") && !md.contains("Глеб"))
        #expect(got.result?.segments[0].text == "алло", "исходный результат не меняется")

        var again = got
        again.setResult(Transcript(segments: [Seg(start: 0, end: 1, speaker: "S1", text: "новое")]))
        #expect(again.edits.isEmpty && again.names["S1"] == "Глеб", "новый результат: правки сбрасываются, имена остаются")
    }

    @Test func opensAfterDeleteAndBlock() throws {
        let dir = try tempDir()
        let recs = dir.appendingPathComponent("records")
        let store = try Store(dir: recs)
        let a = try store.create(Call(files: [try audio(dir, "удалить.wav")]), settings: Settings()).record
        let b = try store.create(Call(files: [try audio(dir, "оставить.wav")]), settings: Settings()).record
        try store.delete(a.id)
        store.block(a.id)
        let reopened = try Store(dir: recs)
        #expect(reopened.cards().map(\.id) == [b.id])
        #expect(reopened.deletions()[a.id] != nil && reopened.blocked() == [a.id])
    }

    @Test func relocateChecksHash() throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let file = try audio(dir, "a.ogg")
        let rec = try store.create(Call(files: [file]), settings: Settings()).record
        let moved = dir.appendingPathComponent("b.ogg").path
        try FileManager.default.moveItem(atPath: file, toPath: moved)
        #expect(try store.get(rec.id).missing == [file])
        #expect(throws: StoreError.otherAudio) { try store.relocate(rec.id, to: [try audio(dir, "чужой.ogg")]) }
        #expect(try store.relocate(rec.id, to: [moved]).missing.isEmpty)
    }
}

@Suite struct QueueTests {
    func wait(_ store: Store, _ id: String, _ want: Status) async throws -> Record {
        for _ in 0..<400 {
            let r = try store.get(id)
            if r.status == want { return r }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("\(id): ждали \(want), а \(try store.get(id).status)")
        return try store.get(id)
    }

    @Test func runsInOrderCancelsRetries() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let add = { (name: String) in try store.create(Call(files: [try audio(dir, name)]), settings: Settings()).record.id }
        let slow = try add("slow")
        try await Task.sleep(for: .milliseconds(2))
        let bad = try add("bad")
        try await Task.sleep(for: .milliseconds(2))
        let good = try add("good")

        let started = AsyncStream<String>.makeStream()
        let failNext = Shared(true)
        let q = JobQueue(store: store, bus: EventBus()) { r, progress in
            started.continuation.yield(r.id)
            progress(JobProgress(stage: "распознаю", done: 1, total: 2))
            if r.id == slow {
                try await Task.sleep(for: .seconds(30))
            }
            if r.id == bad, failNext.withLock({ v in defer { v = false }; return v }) {
                throw WorkerError.crashed("MemoryError: Unable to allocate 2.1 GiB")
            }
            return Transcript(segments: [Seg(start: 0, end: 1, text: r.id)])
        }
        try await q.start()
        var it = started.stream.makeAsyncIterator()
        #expect(await it.next() == slow, "первой идёт поставленная раньше")
        #expect(q.progress?.id == slow)

        try await q.cancel(slow)
        _ = try await wait(store, slow, .canceled)
        #expect(try await wait(store, bad, .failed).error?.hasPrefix("Не хватило памяти") == true, "человеку - причина своими словами")
        #expect(try await wait(store, good, .done).result?.segments.first?.text == good)

        try await q.add(bad)
        #expect(try await wait(store, bad, .done).error == nil, "после повтора ошибки нет")
        await #expect(throws: QueueError.self) { try await q.cancel(good) }
        await q.stop()
    }

    @Test func restoresInterrupted() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let id = try store.create(Call(files: [try audio(dir, "a")]), settings: Settings()).record.id
        try store.update(id) { $0.status = .running }
        let q = JobQueue(store: store, bus: EventBus()) { _, _ in
            try await Task.sleep(for: .seconds(30))
            return Transcript()
        }
        try await q.start()
        // running -> queued при старте -> снова running, когда очередь её взяла.
        _ = try await wait(store, id, .running)
        #expect(q.progress?.id == id, "оборванная расшифровка пошла заново")
        await q.stop()
    }

    @Test func transitions() {
        #expect(JobQueue.canMove(.queued, .running))
        #expect(JobQueue.canMove(.failed, .queued))
        #expect(!JobQueue.canMove(.done, .canceled))
        #expect(!JobQueue.canMove(.queued, .done))
    }
}

@Suite struct ExecTests {
    /// Оболочка системы: на Windows нет sh и sleep.
    #if os(Windows)
    static let shell = ("cmd", ["/c"])
    static let wait30 = "ping -n 30 127.0.0.1 >nul"
    static let failing = "1>&2 echo stage x& 1>&2 echo boom& exit 3"
    #else
    static let shell = ("sh", ["-c"])
    static let wait30 = "sleep 30"
    static let failing = "echo stage x >&2; echo boom >&2; exit 3"
    #endif

    @Test func cancelKillsProgram() async throws {
        let started = Date()
        let task = Task { try await Exec.run(Self.shell.0, Self.shell.1 + [Self.wait30]) }
        try await Task.sleep(for: .milliseconds(200))
        task.cancel()
        await #expect(throws: CancellationError.self) { try await task.value }
        #expect(Date().timeIntervalSince(started) < 5)
    }

    @Test func failureKeepsStderrTail() async throws {
        do {
            try await Exec.run(Self.shell.0, Self.shell.1 + [Self.failing]) { $0.hasPrefix("stage") }
            Issue.record("должна быть ошибка")
        } catch let e as ExecError {
            #expect(e == .failed(name: Self.shell.0, status: 3, tail: "boom"))
        }
    }
}

/// Настоящий wav: seconds секунд тишины 16 кГц.
func wav(_ dir: URL, _ name: String, seconds: Double = 2) throws -> String {
    let n = Int(16000 * seconds)
    var d = Data("RIFF".utf8)
    d.le32(UInt32(36 + n * 2)); d += Data("WAVEfmt ".utf8)
    d.le32(16); d.le16(1); d.le16(1); d.le32(16000); d.le32(32000); d.le16(2); d.le16(16)
    d += Data("data".utf8); d.le32(UInt32(n * 2)); d += Data(count: n * 2)
    let f = dir.appendingPathComponent(name)
    try d.write(to: f)
    return f.path
}

extension Data {
    mutating func le16(_ v: UInt16) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
    mutating func le32(_ v: UInt32) { Swift.withUnsafeBytes(of: v.littleEndian) { append(contentsOf: $0) } }
}

@Suite struct WatcherTests {
    func setDate(_ path: String, _ d: Date) throws {
        try FileManager.default.setAttributes([.modificationDate: d], ofItemAtPath: path)
    }

    @Test func takesQuietCallsWholeAndOnce() async throws {
        let dir = try tempDir()
        let inbox = dir.appendingPathComponent("inbox")
        try FileManager.default.createDirectory(at: inbox, withIntermediateDirectories: true)
        let old = try audio(inbox, "старое.m4a")
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let engine = Engine(store: store) { _, _ in Transcript() }
        let w = FolderWatcher(engine: engine, stateFile: dir.appendingPathComponent("watch.json"), quiet: 30) { Settings() }
        await w.add(inbox, importExisting: false)
        _ = old

        let now = Date()
        let p1 = try wav(inbox, "2026-10-19_16-10-24_out_+7999.wav")
        let p2 = try wav(inbox, "2026-10-19_16-10-24_out_+7999_part2.wav", seconds: 3)
        let memo = try wav(inbox, "диктофон.wav", seconds: 4)
        let broken = try audio(inbox, "2026-10-19_17-00-00_in_+7000_incomplete.ogg")
        try setDate(p1, now.addingTimeInterval(-120))
        try setDate(p2, now.addingTimeInterval(-5))
        try setDate(memo, now.addingTimeInterval(-60))
        try setDate(broken, now.addingTimeInterval(-60))

        let first = await w.scan(now: now)
        #expect(first.map(\.title) == ["диктофон"], "звонок ждёт, пока затихнет последняя часть; старое и пустое не берём")

        let second = await w.scan(now: now.addingTimeInterval(60))
        #expect(second.count == 1 && second[0].files.count == 2, "обе части звонка - одна запись")
        #expect(await w.scan(now: now.addingTimeInterval(120)).isEmpty, "второй раз не берём")

        let reopened = FolderWatcher(engine: engine, stateFile: dir.appendingPathComponent("watch.json"), quiet: 30) { Settings() }
        #expect(await reopened.scan(now: now.addingTimeInterval(180)).isEmpty, "просмотренное помнится после перезапуска")
        #expect(store.cards().count == 2)
    }
}

@Suite struct VoiceBookTests {
    @Test func callNoteWaitsForItsRecording() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let engine = Engine(store: store) { _, _ in Transcript(segments: []) }
        let name = "2026-10-22_10-00-00_in_+79000000007.ogg"
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let call = PhoneCall(call_id: "c1", number: "+79000000007", direction: "in", started_ms: 1_800_000_000_000, file: name,
                             recording_ms: 1_800_000_002_000)
        engine.addCallNote("спросить про сроки", call: call, at: start.addingTimeInterval(32))
        let r = try await engine.add([try audio(dir, name)], settings: Settings())[0]
        #expect(r.notes.map(\.text) == ["спросить про сроки"] && r.notes.first?.at == 30, "время - от начала записи")
        #expect(engine.callNotes.take(name).isEmpty, "заметка отдана один раз")
    }

    @Test func splitCallNamesContactAndLearnsBothVoices() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let engine = Engine(store: store) { _, _ in
            var t = Transcript(segments: [Seg(start: 0, end: 5, speaker: "я", text: "алло"),
                                          Seg(start: 5, end: 9, speaker: "собеседник", text: "привет")])
            t.voiceprints = ["я": [0, 1, 0, 0], "собеседник": [1, 0, 0, 0]]
            return t
        }
        engine.me.value = "Олег"
        engine.contacts.set("+79000000008", "Конфета")
        engine.contacts.set("+79000000009", "Офис")
        let conf = try audio(dir, "2026-10-22_11-00-00_in_+79000000009.ogg")
        try Data(#"{"parties": 2}"#.utf8).write(to: PhoneMeta.file(for: URL(fileURLWithPath: conf)))
        try await engine.queue.start()

        let one = try await engine.add([try audio(dir, "2026-10-22_01-14-31_out_+79000000008.ogg")], settings: Settings())[0]
        let done = try await QueueTests().wait(store, one.id, .done)
        #expect(done.names == ["собеседник": "Конфета"], "свой канал не узнаётся по голосам, правый - контакт")
        let book = Dictionary(uniqueKeysWithValues: engine.voices.all.map { ($0.name, $0) })
        #expect(book["Конфета"]?.calls?.count == 1 && book["Олег"]?.calls?.count == 1 && book["Олег"]?.prints.isEmpty == true,
                "голоса из звонка - отдельно от записанных микрофоном")

        let many = try await engine.add([conf], settings: Settings())[0]
        let conference = try await QueueTests().wait(store, many.id, .done)
        #expect(conference.names["собеседник"] != "Офис", "на той стороне несколько человек - имя контакта не ставим")
    }

    /// Имена голосов, названных до словаря, попадают в него при запуске; сам пользователь, родство и удалённое - нет.
    @Test func dictionaryCatchesUpNamesNamedBefore() throws {
        let engine = Engine(store: try Store(dir: try tempDir().appendingPathComponent("records")))
        engine.me.value = "Олег"
        engine.contacts.set("+79000000010", "Лева Котов")
        engine.voices.learn("Олег", [1, 0])
        engine.voices.learn("Конфета", [0, 1])
        engine.voices.learn("Злата Дочь", [1, 1])
        engine.voices.learn("Нина Андреевна", [0, 2])
        engine.words.add(word: "Конфета", kind: "name")
        engine.words.remove("конфета")
        engine.fillWords()
        #expect(Set(engine.words.active.map(\.word)) == ["Злата", "Нина", "Андреевна"], "контакт без голоса и \"Дочь\" - не в словарь")
    }

    /// "я" и "Я" (голос назвали руками) - один человек в книге голосов, а не два; старый файл с двумя сливается.
    @Test func voiceBookIgnoresCase() throws {
        let file = try tempDir().appendingPathComponent("voices.json")
        let book = VoiceBook(file: file)
        book.learn("я", [1, 0])
        book.learn("Я", [0, 1])
        book.learn("Борис", [1, 1], call: true)
        #expect(book.all.map(\.name) == ["я", "Борис"] && book.all[0].count == 2)
        let twice = [VoiceBook.Person(name: "Нина", prints: [[1]]), VoiceBook.Person(name: "нина", prints: [[2]], calls: [[3]])]
        try JSONEncoder().encode(twice).write(to: file)
        #expect(VoiceBook(file: file).all.map(\.count) == [3])
    }

    @Test func renamedVoiceIsRecognizedNextTime() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let ivan: [Float] = [1, 0, 0, 0], me: [Float] = [0, 1, 0, 0]
        let engine = Engine(store: store) { r, _ in
            var t = Transcript(segments: [Seg(start: 0, end: 5, speaker: "голос 1", text: "привет"),
                                          Seg(start: 5, end: 9, speaker: "голос 2", text: "здравствуй")])
            // Во второй записи голоса пришли в другом порядке.
            t.voiceprints = r.title == "второй" ? ["голос 1": me, "голос 2": [0.95, 0.1, 0, 0]] : ["голос 1": ivan, "голос 2": me]
            return t
        }
        try await engine.queue.start()
        let first = try await engine.add([try audio(dir, "первый.m4a")], settings: Settings())[0]
        _ = try await QueueTests().wait(store, first.id, .done)
        try engine.rename(first.id, voice: "голос 1", to: "Глеб")

        let second = try await engine.add([try audio(dir, "второй.m4a")], settings: Settings())[0]
        let done = try await QueueTests().wait(store, second.id, .done)
        #expect(done.names.isEmpty && done.guesses["голос 2"]?.name == "Глеб", "голос предлагается, а не подписывается сам")
        #expect(try store.get(first.id).recognized.isEmpty, "имя, данное человеком, не помечается узнанным")

        // Голос сменился и уже не похож - догадка снимается; имя, данное человеком, остаётся.
        try engine.update(second.id) { $0.voiceprints["голос 2"] = [0.5, 0.866, 0, 0] }
        engine.refreshGuesses()
        #expect(try store.get(second.id).guesses.isEmpty && store.get(first.id).names == ["голос 1": "Глеб"])
        try engine.update(second.id) { $0.voiceprints["голос 2"] = [0.95, 0.1, 0, 0] }

        // Назвали второй голос во второй записи - в первой ему сразу предлагается это имя.
        try engine.rename(second.id, voice: "голос 1", to: "Я")
        #expect(try store.get(first.id).names == ["голос 1": "Глеб"] && store.get(first.id).guesses["голос 2"]?.name == "Я")

        // "Не он" - больше не предлагается; "Да" - имя ставится, догадка уходит.
        engine.refreshGuesses()
        try engine.rejectGuess(first.id, voice: "голос 2")
        #expect(try store.get(first.id).guesses.isEmpty)
        engine.refreshGuesses()
        #expect(try store.get(first.id).guesses.isEmpty, "отвергнутое не возвращается при пересчёте")
        engine.refreshGuesses()
        #expect(try store.get(second.id).guesses["голос 2"]?.name == "Глеб")
        try engine.rename(second.id, voice: "голос 2", to: "Глеб")
        #expect(try store.get(second.id).guesses.isEmpty && store.get(second.id).names["голос 2"] == "Глеб")

        // Имя, которое голос получил сам до догадок, становится догадкой.
        try engine.update(second.id) { r in
            r.names["голос 2"] = "Глеб"
            r.recognized = ["голос 2"]
        }
        engine.refreshGuesses()
        let migrated = try store.get(second.id)
        #expect(migrated.names["голос 2"] == nil && migrated.recognized.isEmpty && migrated.guesses["голос 2"]?.name == "Глеб")
        await engine.queue.stop()
    }
}

/// Живой воркер с моделью поиска: SIMPLE_TALK_LIVE=1 swift test --filter liveEmbed. Без моделей не запускается.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SIMPLE_TALK_LIVE"] != nil))
func liveEmbed() async throws {
    struct Req: Encodable, Sendable { var texts: [String]; var kind: String }
    struct Res: Decodable, Sendable { var vectors: [[Float]] }
    let session = WorkerSession()
    let q: Res = try await session.call("embed", Req(texts: ["когда пришлют счёт за доставку"], kind: "query"))
    let p: Res = try await session.call("embed", Req(texts: [
        "Глеб: счёт на доставку отправлю вам в пятницу утром",
        "я: погода сегодня отличная, поедем на дачу",
    ], kind: "passage"))
    let near = Voices.similarity(q.vectors[0], p.vectors[0]), far = Voices.similarity(q.vectors[0], p.vectors[1])
    print("сходство: по делу \(near), мимо \(far)")
    #expect(near > far + 0.05)
    await session.shutdown()
}

/// Живой помощник на копии хранилища: SIMPLE_TALK_LIVE_ASSISTANT=<папка records> swift test --filter liveAssistant.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SIMPLE_TALK_LIVE_ASSISTANT"] != nil))
func liveAssistant() async throws {
    let src = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SIMPLE_TALK_LIVE_ASSISTANT"]!)
    let dir = try tempDir()
    let records = dir.appendingPathComponent("records")
    try FileManager.default.copyItem(at: src, to: records)
    let engine = Engine(store: try Store(dir: records)) { _, _ in Transcript() }
    let a = Assistant(engine: engine, dir: dir.appendingPathComponent("index")) { "mlx-community/Qwen3-14B-4bit" }
    let id = ProcessInfo.processInfo.environment["SIMPLE_TALK_RECORD"] ?? "b279794bf6d1"
    try engine.update(id) { $0.promises = nil }
    let started = Date()
    try await a.digest(id)
    print("разбор \(id): \(Int(Date().timeIntervalSince(started))) с")
    let r = try engine.store.get(id)
    print("обещания:", r.promises.map { "\($0.count)" } ?? "nil", "реплик:", Format.replies(r.view.segments).count)
    for p in r.promises ?? [] { print("обещание:", p.who, "-", p.what, "-", p.due, "-", Format.clock(p.at)) }
    struct Req: Encodable, Sendable { var model: String; var system: String; var prompt: String; var max_tokens: Int }
    struct Res: Decodable, Sendable { var text: String }
    let raw: Res = try await WorkerSession().call("llm", Req(model: "mlx-community/Qwen3-14B-4bit", system: Prompts.promisesSystem,
                                                              prompt: Prompts.promises(r.view.segments).first ?? "", max_tokens: 800))
    print("ответ модели:", raw.text)
    await a.shutdown()
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SIMPLE_TALK_LIVE_SESSION"] != nil))
func liveSessionBigThenLLM() async throws {
    struct E: Encodable, Sendable { var texts: [String]; var kind: String }
    struct ER: Decodable, Sendable { var vectors: [[Float]] }
    struct L: Encodable, Sendable { var model: String; var system: String; var prompt: String; var max_tokens: Int }
    struct LR: Decodable, Sendable { var text: String }
    let s = WorkerSession()
    let t0 = Date()
    let n = Int(ProcessInfo.processInfo.environment["SIMPLE_TALK_LIVE_SESSION"]!) ?? 40
    let e: ER = try await s.call("embed", E(texts: (0..<n).map { "отрывок \($0): " + String(repeating: "слово ", count: 100) }, kind: "passage"))
    print("embed \(e.vectors.count) за \(Int(Date().timeIntervalSince(t0))) с")
    let l: LR = try await s.call("llm", L(model: "mlx-community/Qwen3-14B-4bit", system: "Ответь одним словом.", prompt: "Столица Франции?", max_tokens: 20))
    print("llm '\(l.text)' за \(Int(Date().timeIntervalSince(t0))) с")
    await s.shutdown()
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SIMPLE_TALK_ASK"] != nil))
func liveAsk() async throws {
    let src = URL(fileURLWithPath: "\(NSHomeDirectory())/Library/Application Support/simple-talk/records")
    let dir = try tempDir()
    try FileManager.default.copyItem(at: src, to: dir.appendingPathComponent("records"))
    let engine = Engine(store: try Store(dir: dir.appendingPathComponent("records"))) { _, _ in Transcript() }
    let a = Assistant(engine: engine, dir: dir.appendingPathComponent("index")) { "mlx-community/Qwen3-14B-4bit" }
    let t0 = Date()
    for c in engine.store.cards() where c.done { try await a.reindex(try engine.store.get(c.id)) }
    print("индекс за \(Int(Date().timeIntervalSince(t0))) с")
    for q in ProcessInfo.processInfo.environment["SIMPLE_TALK_ASK"]!.split(separator: "|") {
        let t = Date()
        let ans = try await a.ask(String(q))
        print("\nвопрос: \(q) (\(Int(Date().timeIntervalSince(t))) с)\nответ: \(ans.text)")
        for n in ans.cited { print("  [\(n)] \(ans.sources[n - 1].title) \(Format.clock(ans.sources[n - 1].passage.start))") }
        for (i, s) in ans.sources.enumerated() {
            print("  найдено \(i + 1): \(s.title.prefix(15)) \(Format.clock(s.passage.start)) гарант=\(s.passage.text.lowercased().contains("гарант"))")
        }
    }
    await a.shutdown()
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SIMPLE_TALK_PROMISE_PROBE"] != nil))
func livePromiseProbe() async throws {
    struct Req: Encodable, Sendable { var model: String; var system: String; var prompt: String; var max_tokens: Int }
    struct Res: Decodable, Sendable { var text: String }
    let segs = [
        Seg(start: 10, end: 14, speaker: "я", text: "Хорошо, я тогда пришлю тебе счёт до пятницы."),
        Seg(start: 15, end: 20, speaker: "Глеб", text: "Отлично. А я в понедельник посмотрю договор и перезвоню."),
        Seg(start: 21, end: 26, speaker: "я", text: "И не забудь Марине сказать про доставку."),
        Seg(start: 27, end: 30, speaker: "Глеб", text: "Ага, скажу сегодня вечером. Погода, кстати, отличная."),
    ]
    let res: Res = try await WorkerSession().call("llm", Req(model: "mlx-community/Qwen3-14B-4bit", system: Prompts.promisesSystem,
                                                              prompt: Prompts.promises(segs)[0], max_tokens: 600))
    for p in Prompts.parsePromises(res.text, record: "x") { print("обещание:", p.who, "|", p.what, "|", p.due, "|", Format.clock(p.at)) }
}

@Suite struct PeopleTests {
    func rec(_ id: String, number: String? = nil, names: [String: String], promises: [Promise] = [], daysAgo: Double) -> Record {
        Record(id: id, title: id, files: [], hash: id, size: 0,
               meta: number.map { Meta(time: Date(), direction: "in", number: $0) },
               created: Date(), recorded: Date().addingTimeInterval(-daysAgo * 86400), settings: Settings(), status: .done,
               queuedAt: nil, error: nil, result: Transcript(duration: 600), names: names, edits: [:], marks: [],
               voiceprints: [:], recognized: [], promises: promises)
    }

    @Test func buildsPeopleFromVoicesAndNumbers() {
        let records = [
            rec("call", number: "+7999", names: ["голос 1": "Олег", "голос 2": "Глеб"], promises: [
                Promise(id: "p1", who: "я", what: "прислать счёт"),
                Promise(id: "p2", who: "Глеб", what: "перезвонить", due: "во вторник"),
            ], daysAgo: 1),
            rec("meet", names: ["голос 1": "Глеб Соколов", "голос 2": "Дарья"], daysAgo: 3),
            rec("anon", number: "+7000", names: [:], daysAgo: 5),
        ]
        let cards = records.map(RecordCard.init)
        let people = People.build(cards, contacts: [:], selfName: "Олег")
        #expect(people.map(\.name) == ["Глеб", "Глеб Соколов", "Дарья", "+7000"])
        let ivan = people[0]
        #expect(ivan.numbers == ["+7999"], "номер звонка с одним названным собеседником - его")
        #expect(ivan.mine.map(\.promise.what) == ["прислать счёт"] && ivan.theirs.map(\.promise.what) == ["перезвонить"])
        #expect(People.numberLinks(cards, selfName: "Олег") == ["+7999": "Глеб"])

        let linked = People.build(cards, contacts: ["+7000": "Дарья"], selfName: "Олег")
        #expect(linked.first { $0.name == "Дарья" }?.records == ["meet", "anon"], "номер из книжки присоединяет звонок к человеку")
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SIMPLE_TALK_LIVE_PEOPLE"] != nil))
func livePeople() async throws {
    let dir = try tempDir()
    try FileManager.default.copyItem(at: URL(fileURLWithPath: "\(NSHomeDirectory())/Library/Application Support/simple-talk/records"),
                                     to: dir.appendingPathComponent("records"))
    let engine = Engine(store: try Store(dir: dir.appendingPathComponent("records"))) { _, _ in Transcript() }
    let a = Assistant(engine: engine, dir: dir.appendingPathComponent("index")) { "mlx-community/Qwen3-14B-4bit" }
    let people = engine.people()
    print("люди:", people.map { "\($0.name) (\($0.records.count))" })
    if let p = people.first {
        let t = Date()
        let n = try await a.brief(p)
        print("\nподготовка \(p.name) за \(Int(Date().timeIntervalSince(t))) с:\n\(n.text)")
    }
    let t = Date()
    let w = try await a.week()
    print("\nнеделя за \(Int(Date().timeIntervalSince(t))) с:\n\(w.text)")
    await a.shutdown()
}

/// Отмена ожидания не убивает процесс воркера: SIMPLE_TALK_LIVE_CANCEL=1 swift test --filter liveCancel.
@Test(.enabled(if: ProcessInfo.processInfo.environment["SIMPLE_TALK_LIVE_CANCEL"] != nil))
func liveCancelKeepsWorker() async throws {
    struct E: Encodable, Sendable { var texts: [String]; var kind: String }
    struct ER: Decodable, Sendable { var vectors: [[Float]] }
    let s = WorkerSession()
    let _: ER = try await s.call("embed", E(texts: ["разогрев"], kind: "query"))
    let slow = Task { () -> ER in try await s.call("embed", E(texts: (0..<200).map { "отрывок \($0) " + String(repeating: "слово ", count: 80) }, kind: "passage")) }
    try await Task.sleep(for: .milliseconds(300))
    slow.cancel()
    await #expect(throws: CancellationError.self) { _ = try await slow.value }
    let t = Date()
    let after: ER = try await s.call("embed", E(texts: ["после отмены"], kind: "query"))
    let took = Date().timeIntervalSince(t)
    print("после отмены ответ за \(String(format: "%.1f", took)) с")
    #expect(after.vectors.count == 1)
    #expect(took < 20, "процесс не перезапускался")
    await s.shutdown()
}

@Suite struct RhythmTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    func ago(_ d: Double) -> Date { now.addingTimeInterval(-d * 86400) }

    @Test func weeklyThenSilent() throws {
        let r = try #require(Rhythm.of([ago(42), ago(35), ago(28), ago(21)], now: now))
        #expect(r.usualDays == 7 && r.usualText == "раз в неделю")
        #expect(r.overdue, "три недели тишины при обычной неделе - пора связаться")
    }

    @Test func inRhythmAndSameDayCountsOnce() throws {
        let r = try #require(Rhythm.of([ago(10), ago(10).addingTimeInterval(3600), ago(6), ago(3)], now: now))
        #expect(!r.overdue)
        #expect(Rhythm.of([ago(5), ago(5).addingTimeInterval(600), ago(1)], now: now) == nil, "два разных дня - ритма ещё нет")
    }

    @Test func dailyCallsNotOverdueOverWeekend() throws {
        let r = try #require(Rhythm.of([ago(6), ago(5), ago(4), ago(3)], now: now))
        #expect(r.usualText == "каждый день" && !r.overdue)
    }
}

@Test(.enabled(if: ProcessInfo.processInfo.environment["SIMPLE_TALK_LIVE_NOTES"] != nil))
func liveEnhanceNotes() async throws {
    let src = URL(fileURLWithPath: ProcessInfo.processInfo.environment["SIMPLE_TALK_LIVE_NOTES"]!)
    let dir = try tempDir()
    try FileManager.default.copyItem(at: src, to: dir.appendingPathComponent("records"))
    let engine = Engine(store: try Store(dir: dir.appendingPathComponent("records"))) { _, _ in Transcript() }
    let a = Assistant(engine: engine, dir: dir.appendingPathComponent("index")) { "mlx-community/Qwen3-14B-4bit" }
    let id = ProcessInfo.processInfo.environment["SIMPLE_TALK_RECORD"]!
    try engine.addNote(id, text: "цена?", at: 22)
    try engine.addNote(id, text: "сроки уточнить", at: 14)
    try engine.addNote(id, text: "погода", at: 40)
    try await a.enhanceNotes(id)
    for n in try engine.store.get(id).notes { print("пометка [\(n.at ?? 0)] \(n.text) -> \(n.enhanced ?? "nil")") }
    await a.shutdown()
}

@Suite struct VaultTests {
    func record(_ id: String, title: String, daysAgo: Double) -> Record {
        var r = PeopleTests().rec(id, names: ["голос 1": "Глеб Соколов", "голос 2": "Олег"], promises: [
            Promise(id: "p", who: "голос 2", what: "прислать счёт", due: "до пятницы", at: 9),
        ], daysAgo: daysAgo)
        r.title = title
        r.result = Transcript(duration: 48, summary: "## Коротко\nДоговорились о поставке.", segments: [
            Seg(start: 0, end: 4, speaker: "голос 1", text: "Привет."),
            Seg(start: 5, end: 9, speaker: "голос 2", text: "Пришлю счёт до пятницы."),
        ])
        r.notes = [Note(at: 7, text: "счёт", enhanced: "Счёт до пятницы [0:05]")]
        return r
    }

    @Test func pageLinksPeopleAndDueDate() {
        let md = Vault.markdown(record("a", title: "Созвон: поставка / октябрь", daysAgo: 1), selfName: "Олег")
        #expect(md.contains("people: [\"[[Глеб Соколов]]\"]"), "себя в людях нет")
        #expect(md.contains("- [ ] Я: прислать счёт (до пятницы) [due:: "))
        #expect(md.contains("### Коротко") && md.contains("  - Счёт до пятницы [0:05]"))
        #expect(md.contains("**0:05** **Олег:** Пришлю счёт до пятницы."))
        #expect(Vault.page(RecordCard(record("a", title: "Созвон: поставка / октябрь", daysAgo: 1))).hasSuffix("Созвон- поставка - октябрь"))
    }

    @Test func syncWritesOnlyChangesAndRemovesOwnStaleFiles() throws {
        let dir = try tempDir()
        let foreign = dir.appendingPathComponent("Моя заметка.md")
        try "своё".write(to: foreign, atomically: true, encoding: .utf8)
        let vault = Vault(folder: dir)
        var recs = [record("a", title: "Первый", daysAgo: 2), record("b", title: "Второй", daysAgo: 1)]
        let people = People.build(recs.map(RecordCard.init), contacts: [:], selfName: "Олег")
        // Версия записи - её название: тест меняет только его.
        func sync() throws -> (written: Int, removed: Int) {
            try vault.sync(cards: recs.map(RecordCard.init), stamp: { id in recs.first { $0.id == id }?.title },
                           load: { id in recs.first { $0.id == id } }, people: people, todos: [], selfName: "Олег")
        }
        let first = try sync()
        #expect(first.written == 4 && first.removed == 0, "индекс, два разговора, Глеб")
        #expect(try sync().written == 0, "ничего не поменялось - ничего не пишем")

        recs[1].title = "Второй, переименован"
        let again = try sync()
        #expect(again.removed == 1, "старый файл переименованного разговора убран")
        #expect(FileManager.default.fileExists(atPath: foreign.path), "чужие файлы не трогаем")
    }
}

@Test func clipForChatIsMonoAndTrimmedOnlyWhenAsked() {
    let whole = Clip.arguments(files: ["a.m4a", "b.m4a"], range: nil, format: .mp3, out: "o.mp3")
    let graph = whole[whole.firstIndex(of: "-filter_complex")! + 1]
    #expect(graph == "[0:a][1:a]concat=n=2:v=0:a=1,aformat=channel_layouts=mono:sample_rates=22050[o]")
    #expect(whole.contains("libmp3lame"))

    let part = Clip.arguments(files: ["a.m4a"], range: 1.5...10, format: .m4a, out: "o.m4a")
    #expect(part[part.firstIndex(of: "-filter_complex")! + 1].contains("atrim=start=1.50:end=10.00"))
    #expect(part.contains("aac") && part.last == "o.m4a")
}

@Test func phoneMetaFillsNameTitleAndMarksButMacWins() async throws {
    let dir = try tempDir()
    let engine = Engine(store: try Store(dir: dir.appendingPathComponent("records"))) { _, _ in Transcript() }
    let file = try audio(dir, "2026-10-20_21-48-00_in_+79000000001.ogg")
    let meta = PhoneMeta.file(for: URL(fileURLWithPath: file))
    try Data(#"{"contact": "Злата", "marks": [{"at_ms": 24000, "note": "цена"}, {"at_ms": 41000, "note": null}]}"#.utf8).write(to: meta)
    let r = try #require(try await engine.add([file], settings: Settings()).first)
    #expect(engine.contacts.name("+79000000001") == "Злата", "описание пришло раньше записи")
    #expect(r.marks == [Mark(at: 24, note: "цена"), Mark(at: 41)])

    engine.contacts.set("+79000000001", "Дочь")
    try Data(#"{"contact": "Злата Т.", "title": "Про школу"}"#.utf8).write(to: meta)
    engine.applyPhoneMeta(for: file)
    #expect(engine.contacts.name("+79000000001") == "Дочь", "имя, данное на Маке, не перетирается")
    #expect(try engine.store.get(r.id).title == "Про школу")

    try engine.update(r.id) { $0.title = "Своё название" }
    try Data(#"{"title": "С телефона"}"#.utf8).write(to: meta)
    engine.applyPhoneMeta(for: file)
    #expect(try engine.store.get(r.id).title == "Своё название", "переименованное на Маке остаётся")
}

@Test func phoneNotesMergeLastEditWinsAndDeletedStayDeleted() {
    let t0 = Date(timeIntervalSince1970: 1_760_000_000)
    let ms = { (d: Date) in Int(d.timeIntervalSince1970 * 1000) }
    let mine = Note(id: "a", at: 5, text: "цена?", enhanced: "4200 за модуль", created: t0)
    let incoming: [PhoneMeta.Note] = [
        .init(id: "a", at_ms: 5000, text: "старое", kind: "note", created_ms: ms(t0) - 1000, updated_ms: ms(t0) - 1000, deleted: nil),
        .init(id: "b", at_ms: 9000, text: "сроки", kind: "note", created_ms: ms(t0), updated_ms: nil, deleted: nil),
        .init(id: "c", at_ms: 1000, text: "лишнее", kind: "note", created_ms: ms(t0), updated_ms: nil, deleted: true),
        .init(id: "d", at_ms: 2000, text: "удалил на Маке", kind: "note", created_ms: ms(t0), updated_ms: nil, deleted: nil),
        .init(id: "m", at_ms: 3000, text: nil, kind: "mark", created_ms: ms(t0), updated_ms: nil, deleted: nil),
    ]
    var (notes, gone) = PhoneMeta.merge([mine], deleted: ["d"], incoming: incoming)
    #expect(notes.map(\.id) == ["a", "b"], "флажки идут в marks, удалённое не приходит")
    #expect(notes[0].text == "цена?" && notes[0].enhanced == "4200 за модуль", "старая правка с телефона не перетирает")
    #expect(gone.contains("c") && gone.contains("d"))

    let newer = PhoneMeta.Note(id: "a", at_ms: 5000, text: "цена 4300?", kind: "note", created_ms: ms(t0), updated_ms: ms(t0) + 60_000, deleted: nil)
    let back = PhoneMeta.Note(id: "c", at_ms: 1000, text: "лишнее", kind: "note", created_ms: ms(t0), updated_ms: ms(t0) + 60_000, deleted: nil)
    (notes, gone) = PhoneMeta.merge(notes, deleted: gone, incoming: [newer, back])
    #expect(notes.first { $0.id == "a" }?.text == "цена 4300?")
    #expect(notes.first { $0.id == "a" }?.enhanced == nil, "текст поменялся - дописанное устарело")
    #expect(!notes.contains { $0.id == "c" }, "удалённое не воскресает")
}

@Test func flagsFromPhoneSignAndRemoveOnMac() async throws {
    let dir = try tempDir()
    let engine = Engine(store: try Store(dir: dir.appendingPathComponent("records"))) { _, _ in Transcript() }
    let file = try audio(dir, "2026-10-21_10-00-00_in_+79000000001.ogg")
    let meta = PhoneMeta.file(for: URL(fileURLWithPath: file))
    try Data(#"{"notes": [{"id": "f1", "at_ms": 7000, "kind": "mark"}, {"id": "f2", "at_ms": 9000, "kind": "mark"}]}"#.utf8).write(to: meta)
    let r = try #require(try await engine.add([file], settings: Settings()).first)
    #expect(r.marks.map(\.id) == ["f1", "f2"])

    try engine.signMark(r.id, at: 7, text: "цена")
    try engine.removeMark(r.id, at: 9)
    engine.applyPhoneMeta(for: file)
    let after = try engine.store.get(r.id)
    #expect(after.notes.map(\.id) == ["f1"] && after.notes[0].text == "цена", "подписанный флажок - пометка с тем же id")
    #expect(after.marks.isEmpty, "убранный флажок не вернулся с тем же описанием")
}

@Test func meaningIndexKeepsRankingOnDiskAndMigratesOldFiles() throws {
    let dir = try tempDir()
    let passages = [Passage(start: 0, end: 5, text: "Склад на Складской улице, привезём в среду"),
                    Passage(start: 5, end: 9, text: "Цена модуля четыре двести")]
    let vectors: [[Float]] = [[0.9, 0.1, 0.0, 0.2], [0.0, 0.8, 0.5, 0.1]]
    // Старый вид: векторы числами прямо в JSON.
    struct Old: Encodable { var hash: String; var passages: [Passage]; var vectors: [[Float]] }
    try JSONEncoder().encode(Old(hash: "h1", passages: passages, vectors: vectors)).write(to: dir.appendingPathComponent("a.json"))

    let ix = MeaningIndex(dir: dir)
    #expect(ix.entries["a"]?.hash == "h1" && FileManager.default.fileExists(atPath: dir.appendingPathComponent("a.vec").path))
    let reopened = MeaningIndex(dir: dir)
    #expect(reopened.entries == ix.entries, "после перевода читается тот же индекс")
    #expect(reopened.passages("a") == passages)

    let hits = reopened.score([1, 0, 0, 0], stems: [])
    #expect(hits.map(\.index) == [0, 1])
    #expect(abs(hits[0].score - Voices.similarity([1, 0, 0, 0], vectors[0])) < 0.01, "int8 почти не сдвигает косинус")
    // Слово вопроса в отрывке поднимает его, даже если по смыслу он чуть дальше.
    let price = reopened.score([0.6, 0.55, 0.3, 0.1], stems: MeaningIndex.stemHashes("какая цена модуля"))
    #expect(price.first?.index == 1)
}

@Suite struct ParticipantsTests {
    @Test func peopleMergeLaterWinsAndTieRemoves() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let engine = Engine(store: store) { _, _ in Transcript(segments: []) }
        let r = try await engine.add([try audio(dir, "2026-10-23_10-00-00_in_+79000000011.ogg")], settings: Settings())[0]
        let t1 = Date(timeIntervalSince1970: 1_800_000_000), t0 = t1.addingTimeInterval(-60), t2 = t1.addingTimeInterval(60)
        try engine.setPeople(r.id, add: ["Борис"], at: t1)
        try engine.setPeople(r.id, remove: ["борис"], at: t0)
        #expect(store.card(r.id)?.people == ["Борис"], "старое удаление не перебивает")
        try engine.setPeople(r.id, remove: ["Борис"], at: t1)
        #expect(store.card(r.id)?.people == [], "при равном времени побеждает удаление")
        try engine.setPeople(r.id, add: ["Борис", "Игорь"], at: t2)
        #expect(store.card(r.id)?.people == ["Борис", "Игорь"])
    }
}

@Suite struct TrashTests {
    @Test func trashAndRestoreLaterWins() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let engine = Engine(store: store) { _, _ in Transcript(segments: []) }
        let r = try await engine.add([try audio(dir, "2026-10-23_11-00-00_in_+79000000012.ogg")], settings: Settings())[0]
        let t1 = Date(timeIntervalSince1970: 1_800_000_000), t0 = t1.addingTimeInterval(-60), t2 = t1.addingTimeInterval(60)
        try await engine.trash(r.id, at: t1)
        #expect(store.cards().isEmpty && store.trash().map(\.id) == [r.id])
        try engine.restore(r.id, at: t0)
        #expect(store.trash().count == 1, "старое возвращение не перебивает")
        try engine.restore(r.id, at: t2)
        #expect(store.trash().isEmpty && store.cards().map(\.id) == [r.id])
        try await engine.trash(r.id, at: t1)
        #expect(store.trash().isEmpty, "удаление старше возвращения не перебивает")
        try await engine.trash(r.id, at: t2)
        #expect(store.trash().count == 1, "при равном времени побеждает удаление")
    }

    @Test func forgottenAudioIsNotTakenAgain() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let engine = Engine(store: store) { _, _ in Transcript(segments: []) }
        let file = try audio(dir, "2026-10-23_12-00-00_in_+79000000013.ogg")
        let r = try await engine.add([file], settings: Settings())[0]
        try await engine.forgetHere(r.id)
        #expect(try await engine.add([file], settings: Settings()).isEmpty, "убранное с Мака не заводится снова")
        #expect(store.deletions()[r.id] != nil)
    }
}

@Suite struct TopicEngineTests {
    @Test func topicLaterWinsMergeMovesRecordsDeleteUnlinks() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let engine = Engine(store: store) { _, _ in Transcript(segments: []) }
        let a = try await engine.add([try audio(dir, "2026-10-23_12-00-00_in_+79000000014.m4a")], settings: Settings())[0]
        let b = try await engine.add([try audio(dir, "2026-10-23_12-10-00_in_+79000000015.m4a")], settings: Settings())[0]
        let t1 = Date(timeIntervalSince1970: 1_800_000_000), t0 = t1.addingTimeInterval(-60), t2 = t1.addingTimeInterval(60)
        let g = try engine.newTopic("Гарантия", for: a.id, at: t1)
        let s = try engine.newTopic("Сайт", for: b.id, at: t1)
        try engine.setTopic(a.id, topic: nil, at: t0)
        #expect(store.card(a.id)?.topic == g.id, "старое снятие темы не перебивает")
        try engine.setTopic(a.id, topic: "t-нет-такой", at: t2)
        #expect(store.card(a.id)?.topic == nil, "неизвестная тема - без темы")
        try engine.setTopic(a.id, topic: g.id, at: t2.addingTimeInterval(1))

        try engine.mergeTopic(s.id, into: g.id, at: t2.addingTimeInterval(2))
        #expect(store.card(b.id)?.topic == g.id && engine.topics.get(s.id)?.deleted == true, "записи слитой темы переходят")
        try engine.setTopic(b.id, topic: s.id, at: t2.addingTimeInterval(3))
        #expect(store.card(b.id)?.topic == nil, "в слитую тему запись не вернуть")

        var gone = try #require(engine.topics.get(g.id))
        gone.deleted = true
        gone.updated_ms = Engine.ms(t2.addingTimeInterval(4))
        try engine.putTopic(gone)
        #expect(store.card(a.id)?.topic == nil && store.cards().count == 2, "удалённая тема снимается, записи остаются")
    }
}

@Suite struct SuggestionChangeTests {
    /// Человек в теме появился без правки записи: у записи меняется предложение и время смены, а после
    /// перезапуска то же предложение новым не считается.
    @Test func suggestionChangeIsDatedAndSurvivesRestart() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let engine = Engine(store: store) { _, _ in Transcript(segments: []) }
        let r = try await engine.add([try audio(dir, "2026-10-24_21-11-56_in_+79000000016.m4a")], settings: Settings())[0]
        let t0 = Date(timeIntervalSince1970: 1_800_000_000), t1 = t0.addingTimeInterval(60), t2 = t0.addingTimeInterval(120)
        let s0 = try #require(engine.suggestions(now: t0)[r.id])
        #expect(s0.topic == nil && s0.changed == Date(timeIntervalSince1970: 0), "первый подсчёт: без предложения - старое")
        let topic = engine.topics.put(Topic(name: "Проверка", people: [Topic.Member(name: "Конфета", numbers: ["+79000000016"], updated_ms: 1)],
                                            updated_ms: 1))
        let s1 = try #require(engine.suggestions(now: t1)[r.id])
        #expect(s1.topic == topic.id && s1.changed == t1)
        #expect(engine.suggestions(now: t2)[r.id]?.changed == t1, "без перемен время не двигается")
        let again = Engine(store: try Store(dir: dir.appendingPathComponent("records"))) { _, _ in Transcript(segments: []) }
        #expect(again.suggestions(now: t2.addingTimeInterval(60))[r.id]?.changed == t1, "после перезапуска то же предложение не новое")
    }
}

@Suite struct TopicWordsTests {
    @Test func freshRecordGetsTopicByRareWords() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let engine = Engine(store: store) { _, _ in Transcript(segments: []) }
        func record(_ name: String, _ text: String) throws -> String {
            let r = try store.create(Call(files: [try audio(dir, name)]), settings: Settings()).record
            try store.update(r.id) { r in
                r.setResult(Transcript(segments: [Seg(start: 0, end: 30, speaker: "голос 1", text: text)]))
                r.status = .done
            }
            return r.id
        }
        let a = try record("a.m4a", "Калибровка, метрология, подменный фонд. Калибровка и метрология, подменный фонд гарантии.")
        let b = try record("b.m4a", "Гарантии: калибровка, метрология, подменный фонд. Подменный фонд и калибровка.")
        let c = try record("c.m4a", "Картошка, морковка, укроп. Картошка и морковка, укроп свежий.")
        let fresh = try record("d.m4a", "Калибровка и метрология, подменный фонд, калибровка гарантии.")
        let soup = try record("e.m4a", "Картошка, морковка, свежий укроп.")
        let g = try engine.newTopic("Гарантия", for: a)
        try engine.setTopic(b, topic: g.id)
        _ = c
        #expect(engine.suggestedTopic(try #require(store.card(fresh)))?.id == g.id, "те же редкие слова - та же тема")
        #expect(engine.suggestedTopic(try #require(store.card(soup))) == nil, "другой разговор темы не получает")
    }
}

@Suite struct TopicPeopleTests {
    /// Звонок, привязанный к теме, приносит в неё номер; убранного из темы вручную следующий звонок не возвращает.
    @Test func linkedCallBringsItsNumberButNotRemovedOne() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let engine = Engine(store: store) { _, _ in Transcript(segments: []) }
        let calls = try await engine.add([try audio(dir, "2026-10-20_16-34-32_out_+79000000003.m4a"),
                                          try audio(dir, "2026-10-20_17-13-37_out_+79000000003.m4a")], settings: Settings())
        let t = engine.topics.put(Topic(name: "Березка", updated_ms: 1))
        try engine.setTopic(calls[0].id, topic: t.id)
        let added = try #require(engine.topics.get(t.id)?.active.first)
        #expect(added.numbers == ["+79000000003"] && added.name.isEmpty)
        var removed = try #require(engine.topics.get(t.id))
        removed.people[0].deleted = true
        removed.people[0].updated_ms += 1
        engine.topics.put(removed)
        try engine.setTopic(calls[1].id, topic: t.id)
        #expect(engine.topics.get(t.id)?.active.isEmpty == true, "убранный вручную не воскресает")
    }

    /// Человек в двух темах: новой записи предлагается та, на чьи разговоры она похожа словами,
    /// даже если другая тема менялась позже.
    @Test func sharedPersonIsResolvedByWords() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let engine = Engine(store: store) { _, _ in Transcript(segments: []) }
        func record(_ name: String, _ text: String) throws -> String {
            let r = try store.create(Call(files: [try audio(dir, name)]), settings: Settings()).record
            try store.update(r.id) { r in
                r.setResult(Transcript(segments: [Seg(start: 0, end: 30, speaker: "голос 1", text: text)]))
                r.people = [Participant(name: "Глеб Кедров")]
                r.status = .done
            }
            return r.id
        }
        let guarantee = try record("a.m4a", "Калибровка, метрология, подменный фонд. Калибровка и метрология, подменный фонд гарантии.")
        let garden = try record("b.m4a", "Картошка, морковка, укроп. Картошка и морковка, укроп свежий.")
        _ = try record("c.m4a", "Погода, выходные, электричка. Погода хорошая, электричка вечером.")
        let fresh = try record("d.m4a", "Калибровка и метрология, подменный фонд, калибровка гарантии.")
        let g = try engine.newTopic("Гарантия", for: guarantee)
        let o = try engine.newTopic("Огород", for: garden, at: Date().addingTimeInterval(60))
        #expect(Topic.byPeople(engine.topics.all, for: [Topic.Member(name: "Глеб Кедров", updated_ms: 0)]).map(\.id) == [o.id, g.id])
        #expect(engine.suggestedTopic(try #require(store.card(fresh)))?.id == g.id, "решают слова, а не время правки")
    }
}

@Suite struct PromiseEditTests {
    /// Срок и текст правят с двух устройств: у каждого поля своё время, старая правка не перебивает новую,
    /// пустой срок снимает его, а поставленный руками день заменяет прозвучавшую фразу.
    @Test func fieldsMergeSeparately() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let engine = Engine(store: store) { _, _ in Transcript(segments: []) }
        let r = try store.create(Call(files: [try audio(dir, "a.m4a")]), settings: Settings()).record
        try store.update(r.id) { $0.promises = [Promise(id: "p", who: "я", what: "прислать счёт", due: "до пятницы")] }
        let t0 = Date(timeIntervalSince1970: 1_800_000_000), t1 = t0.addingTimeInterval(60), t2 = t0.addingTimeInterval(120)
        try engine.setPromise(r.id, promise: "p", due: "2027-01-15", at: t1)
        try engine.setPromise(r.id, promise: "p", what: "прислать счёт и акт", at: t2)
        try engine.setPromise(r.id, promise: "p", due: "2027-01-10", what: "старый текст", at: t0)
        var p = try #require(store.get(r.id).promises?.first)
        #expect(p.what == "прислать счёт и акт" && p.dueOn == "2027-01-15" && p.due.isEmpty, "старая правка ничего не перебила")
        #expect(p.dueWords == "15 января")
        let day = try #require(p.dueDate(said: t0))
        #expect(Calendar.current.dateComponents([.year, .month, .day], from: day) == DateComponents(year: 2027, month: 1, day: 15))
        try engine.setPromise(r.id, promise: "p", due: "", at: t2)
        p = try #require(store.get(r.id).promises?.first)
        #expect(p.dueDate(said: t0) == nil && p.dueWords.isEmpty, "срок сняли")
    }
}

@Suite struct PhoneTaskTests {
    /// Задача с телефона: пропущенные поля пустые, лишние ключи времени правки не берутся, свой разговор Мака
    /// у задачи остаётся после слияния, а в обмен не уходит.
    @Test func wireTaskMergesIntoMacTask() throws {
        let dir = try tempDir()
        let list = TodoList(file: dir.appendingPathComponent("todos.json"))
        list.add(Todo(id: "t", title: "купить", record: "r1", at: 12, created: Date(timeIntervalSince1970: 1_800_000_000)))
        let json = #"{"title": "купить хлеба", "due_date": "2027-01-15", "due_time": "09:00", "created_ms": 1700000000000,"#
            + #" "changed_ms": {"title": 1900000000000, "due": 1900000000000, "color": 1900000000000}}"#
        var wire = try JSONDecoder().decode(PhoneTask.self, from: Data(json.utf8))
        wire.id = "t"
        #expect(wire.todo.changed["color"] == nil && wire.body.isEmpty && !wire.deleted)
        let merged = list.put(wire.todo)
        #expect(merged.title == "купить хлеба" && merged.dueOn == "2027-01-15" && merged.record == "r1" && merged.at == 12)
        #expect(Engine.ms(merged.created) == 1_700_000_000_000, "создана - раньше из двух")
        let out = String(decoding: try JSONEncoder().encode(PhoneTask(merged)), as: UTF8.self)
        #expect(!out.contains("r1") && out.contains(#""due_time":"09:00""#))
        let again = TodoList(file: dir.appendingPathComponent("todos.json"))
        #expect(again.get("t") == merged, "после перезапуска то же")
    }

    /// Заметки о людях прежнего вида переезжают в свои задачи с человеком один раз, файл остаётся рядом.
    @Test func personNotesBecomeTasks() throws {
        let dir = try tempDir()
        let old = dir.appendingPathComponent("person-notes.json")
        let made = Date(timeIntervalSince1970: 1_790_000_000)
        try JSONEncoder.iso.encode(["Борис": [Note(id: "n1", text: "вернуть дрель", created: made)]]).write(to: old)
        let list = TodoList(file: dir.appendingPathComponent("todos.json"))
        list.adoptPersonNotes(old) { $0 == "Борис" ? ["+79000000001"] : [] }
        list.adoptPersonNotes(old) { _ in [] }
        let t = try #require(list.live.first)
        #expect(list.live.count == 1 && t.id == "n1" && t.title == "вернуть дрель" && t.created == made)
        #expect(t.person == Todo.Person(name: "Борис", numbers: ["+79000000001"]))
        #expect(!FileManager.default.fileExists(atPath: old.path))
        #expect(FileManager.default.fileExists(atPath: dir.appendingPathComponent("person-notes.migrated.json").path))
    }
}

@Suite struct ChatImportTests {
    func export(_ dir: URL, _ name: String, ids: [Int], voices: [Int: String]) throws -> URL {
        let folder = dir.appendingPathComponent(name)
        try FileManager.default.createDirectory(at: folder.appendingPathComponent("voice_messages"), withIntermediateDirectories: true)
        var list: [String] = []
        for id in ids {
            let t = 1_761_566_400 + id * 60
            if let who = voices[id] {
                let file = "voice_messages/audio_\(id).ogg"
                try Data("звук \(id)".utf8).write(to: folder.appendingPathComponent(file))
                list.append(#"{"id": \#(id), "type": "message", "date_unixtime": "\#(t)", "from": "\#(who)", "from_id": "user\#(who == "Нина" ? 9 : 1)", "file": "\#(file)", "media_type": "voice_message", "duration_seconds": 5, "text": ""}"#)
            } else {
                list.append(#"{"id": \#(id), "type": "message", "date_unixtime": "\#(t)", "from": "Timur", "from_id": "user1", "text": "сообщение \#(id)"}"#)
            }
        }
        let json = #"{"name": "Нина", "type": "personal_chat", "id": 9, "messages": [\#(list.joined(separator: ","))]}"#
        try Data(json.utf8).write(to: folder.appendingPathComponent("result.json"))
        return folder
    }

    @Test func newChatWaitsThenVoicesBecomeRecordsOnce() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let engine = Engine(store: store) { _, _ in
            var t = Transcript(segments: [Seg(start: 0, end: 4, speaker: "голос 1", text: "Сайтов будет два."),
                                          Seg(start: 4, end: 5, speaker: "голос 2", text: "ага")])
            t.voiceprints = ["голос 1": [1, 0, 0, 0], "голос 2": [0, 1, 0, 0]]
            return t
        }
        engine.contacts.set("+79000000017", "Нина Андреевна")
        try await engine.queue.start()
        let manual = dir.appendingPathComponent("audio_saved.ogg")
        try Data("звук 2".utf8).write(to: manual)
        let old = try await engine.add([manual.path], settings: Settings())[0]
        _ = try await QueueTests().wait(store, old.id, .done)

        let first = try export(dir, "ChatExport_2026-10-27", ids: [1, 2, 3], voices: [2: "Нина", 3: "Timur"])
        #expect(try await engine.importChats(first, consent: false, settings: Settings()).isEmpty, "новый чат без ответа не трогаем")
        let waiting = try #require(engine.chats.get("tg-9"))
        #expect(waiting.decision == .ask && waiting.names == ["user9": "Нина Андреевна", "user1": "я"],
                "собеседник - человек из контактов, второй в личном чате - я")

        try await engine.decideChat("tg-9", .yes, settings: Settings())
        let info = try #require(engine.chats.get("tg-9"))
        let ids = info.log.messages.compactMap(\.record)
        #expect(ids.count == 2 && ids.contains(old.id), "голосовое, добавленное руками, - та же запись")
        let same = try store.get(old.id)
        #expect(same.title == old.title && same.chat?.who == "Нина Андреевна", "название, данное раньше, не меняется")
        #expect(same.names == ["голос 1": "Нина Андреевна"], "расшифрованную раньше подписываем сразу")
        let fresh = try #require(ids.first { $0 != old.id })
        let done = try await QueueTests().wait(store, fresh, .done)
        #expect(done.title == "Голосовое · Нина" && done.recorded == Date(timeIntervalSince1970: 1_761_566_580))
        #expect(done.names == ["голос 1": "я"], "главный голос - отправитель")

        let second = try export(dir, "ChatExport_2026-10-27 (1)", ids: [3, 4], voices: [3: "Timur"])
        #expect(try await engine.importChats(second, consent: false, settings: Settings()).isEmpty, "повтор не задваивается")
        #expect(engine.chats.get("tg-9")?.log.messages.map(\.id) == [1, 2, 3, 4])
        engine.writeChatTexts("tg-9")
        let text = try String(contentsOf: second.appendingPathComponent("chat.md"), encoding: .utf8)
        #expect(text.contains("сообщение 4") && !text.contains("сообщение 1"), "chat.md выгрузки - только её сообщения")
        #expect(text.contains("я: Сайтов будет два.\nголос 2: ага"), "в голосовом два голоса - по репликам")
        #expect(text.contains("голосовое 0:05, voice_messages/audio_3.ogg"), "путь к звуку - от папки выгрузки")

        let agent = dir.appendingPathComponent("agent")
        try FileManager.default.createDirectory(at: agent, withIntermediateDirectories: true)
        try engine.setChat("tg-9", folder: .some(agent.path))
        let all = try String(contentsOf: agent.appendingPathComponent("Нина.md"), encoding: .utf8)
        #expect(all.contains("Нина - вложения/3-audio_3.ogg"))
        #expect(FileManager.default.fileExists(atPath: agent.appendingPathComponent("Нина - вложения/3-audio_3.ogg").path),
                "у файла агента свои копии вложений: выгрузку можно перенести или удалить")
    }
}

@Suite struct RenamePersonTests {
    @Test func mergingTwoNamesMovesEverythingToOne() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let engine = Engine(store: store)
        let r = try await engine.add([try audio(dir, "встреча.ogg")], settings: Settings())[0]
        try engine.update(r.id) { r in
            r.status = .done
            r.names = ["голос 1": "Нина", "голос 2": "Борис"]
            r.promises = [Promise(id: "p1", who: "Нина", what: "прислать ссылку", due: "", at: 0)]
        }
        try engine.setPeople(r.id, add: ["Нина"])
        engine.contacts.set("+79000000017", "Нина")
        engine.voices.learn("Нина", [1, 0])
        engine.voices.learn("Нина Андреевна", [0, 1])
        let topic = engine.topics.put(Topic(name: "сайт", people: [Topic.Member(name: "Нина", numbers: ["+79000000017"], updated_ms: 1),
                                                                   Topic.Member(name: "Нина Андреевна", updated_ms: 1)], updated_ms: 1))
        var todo = Todo(title: "позвонить")
        todo.person = Todo.Person(name: "Нина")
        engine.todos.create(todo)

        try engine.renamePerson("Нина", to: "Нина Андреевна")

        let after = try store.get(r.id)
        #expect(after.names == ["голос 1": "Нина Андреевна", "голос 2": "Борис"])
        #expect(after.people.filter { !$0.deleted }.map(\.name) == ["Нина Андреевна"])
        #expect(after.promises?.first?.who == "Нина Андреевна")
        #expect(engine.contacts.name("+79000000017") == "Нина Андреевна")
        #expect(engine.voices.all.map(\.name) == ["Нина Андреевна"] && engine.voices.all[0].prints.count == 2, "голоса соединились")
        let members = engine.topics.get(topic.id)!.people.filter { !$0.deleted }
        #expect(members.map(\.name) == ["Нина Андреевна"] && members[0].numbers == ["+79000000017"], "в теме один человек с номером")

        // Переименование на месте доходит до телефона: его слияние оставляет человека в теме под новым именем.
        let phone = Topic(name: "звонки", people: [Topic.Member(name: "Борис", numbers: ["+79000000004"], updated_ms: 5),
                                                    Topic.Member(name: "Федя", updated_ms: 5)], updated_ms: 5)
        engine.topics.put(phone)
        try engine.renamePerson("Борис", to: "Борис Бульба")
        try engine.renamePerson("Федя", to: "Фёдор Глебович")
        let merged = Topic.merge(phone, engine.topics.get(phone.id)!).people.filter { !$0.deleted }
        #expect(Set(merged.map(\.name)) == ["Борис Бульба", "Фёдор Глебович"], "старые имена не остаются, новые не теряются")
        #expect(engine.todos.get(todo.id)?.person?.name == "Нина Андреевна")
        #expect(engine.people().map(\.name).sorted() == ["Борис Бульба", "Нина Андреевна"])
    }
}

@Suite struct MisnamedTests {
    /// Два звонка Аркадию, во втором имена поставили наоборот: подсказка это видит, обмен чинит дела и книгу голосов.
    @Test func swappedNamesAreFoundAndFixed() async throws {
        let dir = try tempDir()
        let engine = Engine(store: try Store(dir: dir.appendingPathComponent("records")))
        let meta = Meta(time: Date(), direction: "out", number: "+79000000003")
        let first = try await engine.add([try audio(dir, "a.ogg")], settings: Settings())[0]
        let second = try await engine.add([try audio(dir, "b.ogg")], settings: Settings())[0]
        for (id, a, b) in [(first.id, [Float]([1, 0, 0]), [Float]([0, 1, 0])), (second.id, [0.1, 0.99, 0], [0.99, 0.1, 0])] {
            try engine.update(id) { r in
                r.status = .done
                r.meta = meta
                r.voiceprints = ["голос 1": a, "голос 2": b]
            }
            try engine.rename(id, voice: "голос 1", to: "Аркадий")
            try engine.rename(id, voice: "голос 2", to: "я")
        }
        try engine.update(second.id) { $0.promises = [Promise(id: "p", who: "Аркадий", what: "прислать визуал", due: "", at: 0)] }
        let hint = engine.misnamed(try engine.store.get(second.id))
        #expect(hint?.voice == "голос 1" && hint?.other == "голос 2" && hint?.source == first.id)
        try engine.swapNames(second.id, "голос 1", "голос 2")
        let fixed = try engine.store.get(second.id)
        #expect(fixed.names == ["голос 1": "я", "голос 2": "Аркадий"] && fixed.promises?.first?.who == "я")
        let other = try engine.store.get(first.id)
        #expect(engine.misnamed(fixed) == nil && engine.misnamed(other) == nil, "книга починилась, подсказок нет")
    }

    /// Звонок вдвоём с номера из контактов, голоса человека в книге ещё нет: не-мой голос - хозяин номера.
    @Test func ownerOfNumberIsSuggestedWithoutPrints() {
        let book = VoiceBook(file: FileManager.default.temporaryDirectory.appendingPathComponent("v-\(UUID().uuidString).json"))
        book.learn("я", [0, 1, 0], call: true)
        let call = Meta(time: Date(), direction: "out", number: "+79000000003")
        let prints: [String: [Float]] = ["голос 1": [1, 0, 0], "голос 2": [0, 0.98, 0.2]]
        let contacts = ["+79000000003": "Аркадий"]
        let g = Engine.guesses(prints, [:], [:], book, meta: call, stereo: false, contacts: contacts)
        #expect(g["голос 2"]?.name == "я" && g["голос 1"]?.name == "Аркадий")
        #expect(Engine.guesses(prints, [:], ["голос 1": ["Аркадий"]], book, meta: call, stereo: false, contacts: contacts)["голос 1"] == nil,
                "сказали \"не он\" - не предлагаем")
        #expect(Engine.guesses(prints, [:], [:], book, meta: call, stereo: false, contacts: [:])["голос 1"] == nil, "номера нет в контактах")
    }
}

@Suite struct TwinsTests {
    /// Имя из Telegram и имя, вписанное руками, - один человек; тёзки с разными номерами - нет.
    @Test func sameNameWithoutConflictingNumbers() {
        let person = { (name: String, numbers: [String], records: Int) in
            Person(name: name, numbers: numbers, records: (0..<records).map { "\($0)" }, last: Date(), seconds: 0, theirs: [], mine: [])
        }
        let people = [person("Людмила", [], 1), person("Людмила Work", [], 2),
                      person("Нина", ["+79000000004"], 1), person("Нина Андреевна", ["+79000000017"], 4),
                      person("Борис Зуев", ["+79000000018"], 5), person("Борис Бульба", [], 1)]
        let found = People.twins(people, apart: [])
        #expect(found.map { [$0.0, $0.1] } == [["Людмила Work", "Людмила"]], "к имени, где больше разговоров")
        #expect(People.twins(people, apart: [People.pair("людмила work", "Людмила")]).isEmpty, "сказали, что разные")
    }
}

@Suite struct ChannelLookalikeTests {
    /// Один отпечаток из Телемоста похож на любой голос оттуда, в том числе на мой: такое имя не ставим.
    @Test func voiceLikeMyChannelIsNotRecognized() {
        let book = VoiceBook(file: FileManager.default.temporaryDirectory.appendingPathComponent("v-\(UUID().uuidString).json"))
        book.learn("Аркадий", [1, 0, 0])
        var r = Record(id: "r", title: "", files: [], hash: "", size: 0, meta: nil, created: Date(), recorded: Date(), settings: Settings(),
                       status: .done, queuedAt: nil, error: nil, result: nil, names: [:], edits: [:], marks: [],
                       voiceprints: ["я": [0.9, 0.3, 0], "голос 1": [0.95, 0, 0.2]], recognized: [], promises: nil)
        #expect(Engine.guesses(r.voiceprints, r.names, r.notThem, book, meta: nil, stereo: false).isEmpty,
                "Аркадий похож и на мой канал - это звук канала, а не человек")
        r.voiceprints["я"] = [0, 1, 0]
        #expect(Engine.guesses(r.voiceprints, r.names, r.notThem, book, meta: nil, stereo: false)["голос 1"]?.name == "Аркадий",
                "мой голос на него не похож - предлагаем")

        // Через другой канал нужен порог выше: голос 0.65 похож на Аркадия по звонку - не предлагаем.
        let calls = VoiceBook(file: FileManager.default.temporaryDirectory.appendingPathComponent("v-\(UUID().uuidString).json"))
        calls.learn("Аркадий", [1, 0, 0], call: true)
        r.voiceprints["голос 1"] = [0.65, 0.76, 0]
        #expect(Engine.guesses(r.voiceprints, r.names, r.notThem, calls, meta: nil, stereo: false).isEmpty)
        #expect(Engine.guesses(r.voiceprints, r.names, r.notThem, book, meta: nil, stereo: false)["голос 1"]?.kind == .mic,
                "тот же канал - предлагаем и с 0.65")
    }

    /// Звонок с номера Аркадия: Борис, у которого свой номер, не предлагается, даже если похож сильнее.
    @Test func callFromOtherNumberIsNotThatPerson() {
        let book = VoiceBook(file: FileManager.default.temporaryDirectory.appendingPathComponent("v-\(UUID().uuidString).json"))
        book.learn("Борис", [1, 0, 0], call: true)
        book.learn("Аркадий", [0.9, 0.4, 0], call: true)
        book.learn("Людмила", [0.8, 0, 0.6], call: true)
        let prints: [String: [Float]] = ["голос 2": [1, 0.05, 0]]
        let contacts = ["+79000000003": "Аркадий", "+79000000018": "Борис"]
        let call = { (number: String) in Meta(time: Date(), direction: "out", number: number) }
        #expect(Engine.guesses(prints, [:], [:], book, meta: call("+79000000018"), stereo: false, contacts: contacts)["голос 2"]?.name == "Борис")
        #expect(Engine.guesses(prints, [:], [:], book, meta: call("+79000000003"), stereo: false, contacts: contacts)["голос 2"]?.name == "Аркадий")
        #expect(Engine.guesses(prints, [:], [:], book, meta: call("+79000000019"), stereo: false, contacts: contacts)["голос 2"]?.name == "Людмила",
                "незнакомый номер: людей с другими номерами не предлагаем, без номера в контактах - можно")
    }
}

@Suite struct VoiceCorrectionTests {
    /// Подписали голос не тем человеком и исправили: у прежнего его отпечатка больше нет.
    @Test func correctedNameLeavesOldPersonClean() async throws {
        let dir = try tempDir()
        let store = try Store(dir: dir.appendingPathComponent("records"))
        let engine = Engine(store: store)
        let r = try await engine.add([try audio(dir, "голосовое.ogg")], settings: Settings())[0]
        try engine.update(r.id) { r in
            r.status = .done
            r.voiceprints = ["голос 1": [1, 0, 0]]
        }
        engine.voices.learn("Мама", [0, 1, 0], call: true)
        try engine.rename(r.id, voice: "голос 1", to: "Мама")
        #expect(engine.voices.all.first { $0.name == "Мама" }?.prints.count == 1)
        try engine.update(r.id) { $0.promises = [Promise(id: "p", who: "Мама", what: "прислать текст", due: "", at: 0)] }
        try engine.rename(r.id, voice: "голос 1", to: "Людмила")
        #expect(try store.get(r.id).promises?.first?.who == "Людмила", "дело, выписанное с прежним именем, переходит к новому")
        let book = Dictionary(uniqueKeysWithValues: engine.voices.all.map { ($0.name, $0) })
        #expect(book["Мама"]?.prints.isEmpty == true && book["Мама"]?.calls?.count == 1, "свои звонки у Мамы остались")
        #expect(book["Людмила"]?.prints.count == 1)
        try engine.rename(r.id, voice: "голос 1", to: "")
        #expect(engine.voices.all.map(\.name) == ["Мама"], "сняли имя - у Людмилы отпечатков не осталось")
    }
}

@Suite struct InstallProgressTests {
    @Test func installerLinesBecomeStagesWithoutPackageNames() {
        var p = InstallProgress()
        p.feed("Using CPython 3.12.12")
        #expect(p.text == "Готовлю установку" && p.fraction == nil)
        p.feed("Downloading torch (70.4MiB)")
        p.feed("Downloading numpy (5.1MiB)")
        p.feed(" Downloaded numpy")
        p.feed(" Downloaded torch")
        #expect(p.text == "Скачиваю компоненты: 76 МБ")
        p.feed("Prepared 92 packages in 12.34s")
        #expect(p.text == "Устанавливаю компоненты")
        p.feed("программы: 20 из 40 МБ")
        #expect(p.text == "Скачиваю программы для звука: 20 из 40 МБ" && p.fraction == 0.5)
        p.feed("модели: 150 из 600 МБ")
        #expect(p.text == "Скачиваю модели: 150 из 600 МБ" && p.fraction == 0.25)
        p.feed(" + numpy==2.1.3")
        #expect(!p.text.contains("numpy") && !p.text.contains("torch"), "строки, которых не знаем, этап не меняют")
    }
}

/// Живое скачивание программ для звука со своего сервера, как на новом Маке:
/// SIMPLE_TALK_LIVE=1 SIMPLE_TALK_DATA=<пустая папка> swift test --filter liveTools
@Test(.enabled(if: ProcessInfo.processInfo.environment["SIMPLE_TALK_LIVE"] != nil))
func liveTools() async throws {
    let files = Models.tools
    #expect(files.count == 3 && Models.canFetchTools)
    try await Models.fetch(files)
    Models.makeExecutable(files)
    for f in files {
        #expect(FileManager.default.isExecutableFile(atPath: Models.url(f).path), "\(f.path) запускается")
    }
    let ff = try await Exec.run(Models.toolsDir.appendingPathComponent("ffmpeg").path, ["-hide_banner", "-version"])
    #expect(String(decoding: ff, as: UTF8.self).hasPrefix("ffmpeg version"))
    let uv = try await Exec.run(Models.toolsDir.appendingPathComponent("uv").path, ["--version"])
    #expect(String(decoding: uv, as: UTF8.self).hasPrefix("uv "))
}

#if os(macOS)
@Suite struct UpdaterTests {
    /// Приложение встаёт на место старого только из целого архива с тем же приложением нужной версии.
    @Test func replacesOnlyWithVerifiedBundle() async throws {
        let dir = try tempDir()
        func bundle(_ at: URL, version: String, id: String = "dev.test.simpletalk") async throws {
            let contents = at.appendingPathComponent("Contents")
            try FileManager.default.createDirectory(at: contents.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
            let plist: NSDictionary = ["CFBundleIdentifier": id, "CFBundleShortVersionString": version, "CFBundleExecutable": "app",
                                       "CFBundlePackageType": "APPL"]
            plist.write(to: contents.appendingPathComponent("Info.plist"), atomically: true)
            try FileManager.default.copyItem(atPath: "/usr/bin/true", toPath: contents.appendingPathComponent("MacOS/app").path)
            _ = try await Exec.run("codesign", ["--force", "--sign", "-", at.path])
        }
        func zip(version: String, id: String = "dev.test.simpletalk") async throws -> (URL, String) {
            let src = dir.appendingPathComponent("build-\(version)-\(id)/SimpleTalk.app")
            try await bundle(src, version: version, id: id)
            let z = dir.appendingPathComponent("SimpleTalk-\(version)-\(id).zip")
            _ = try await Exec.run("ditto", ["-c", "-k", "--keepParent", src.path, z.path])
            return (z, try Store.hash([z.path]).0)
        }
        let app = dir.appendingPathComponent("Applications/SimpleTalk.app")
        try await bundle(app, version: "1.0")
        let version = { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }

        let (good, sum) = try await zip(version: "2.0")
        await #expect(throws: Updater.Failure.sum) { try await Updater.install(zip: good, sha256: String(repeating: "0", count: 64), version: "2.0", over: app) }
        await #expect(throws: Updater.Failure.self) { try await Updater.install(zip: good, sha256: sum, version: "3.0", over: app) }
        let (other, otherSum) = try await zip(version: "2.0", id: "dev.test.other")
        await #expect(throws: Updater.Failure.self) { try await Updater.install(zip: other, sha256: otherSum, version: "2.0", over: app) }
        #expect(version() == "1.0", "после отказов старое приложение на месте")

        try await Updater.install(zip: good, sha256: sum, version: "2.0", over: app)
        #expect(version() == "2.0")
    }
}
#endif

@Suite struct EngineSettingsTests {
    @Test func unknownChoicesFallBack() throws {
        let dir = try tempDir()
        let file = dir.appendingPathComponent("settings.json")
        try Data(#"{"selfName": "Олег", "models": ["whisper"], "autoRecord": "always"}"#.utf8).write(to: file)
        let s = EngineOptions(file: file).current
        #expect(s.selfName == "Олег", "одно непонятное поле не сбрасывает остальные")
        #expect(s.models == [Settings.defaultModel, Settings.plainModel])
        #expect(s.autoRecord == "ask")
    }
}

@Suite struct WorkerDepsTests {
    static func lock(_ gigaam: String) -> String {
        """
        version = 1

        [[package]]
        name = "numpy"
        version = "2.5.4"
        source = { registry = "\(gigaam.hasPrefix("url") ? "https://pypi.org/simple" : "https://example.org/simple")" }
        wheels = [
            { url = "https://example.org/numpy.whl", hash = "sha256:00" },
        ]

        [[package]]
        name = "gigaam"
        version = "0.2.0"
        source = { \(gigaam) }

        [[package]]
        name = "simple-talk-worker"
        version = "0.1.0"
        source = { virtual = "." }

        [package.metadata]
        requires-dist = [{ name = "numpy" }]
        """
    }

    /// Обновление, где сменился только индекс, не должно переставлять окружение; пакет из архива - другой пакет.
    @Test func sameVersionsFromAnotherIndexMatch() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        func write(_ name: String, _ text: String) throws -> URL {
            let u = dir.appendingPathComponent(name)
            try text.write(to: u, atomically: true, encoding: .utf8)
            return u
        }
        let old = try write("old.lock", Self.lock(#"registry = "https://mirror.example/simple""#))
        let new = try write("new.lock", Self.lock(#"registry = "https://pypi.org/simple""#))
        let url = try write("url.lock", Self.lock(#"url = "https://example.org/gigaam.tar.gz""#))
        let bumped = try write("bumped.lock", Self.lock(#"registry = "https://pypi.org/simple""#).replacingOccurrences(of: "2.5.4", with: "2.5.5"))
        #expect(Worker.packages(old)?.count == 3)
        #expect(Worker.packages(old) == Worker.packages(new))
        let crlf = try write("crlf.lock", Self.lock(#"registry = "https://pypi.org/simple""#).replacingOccurrences(of: "\n", with: "\r\n"))
        #expect(Worker.packages(crlf) == Worker.packages(new), "lock после git на Windows с CRLF")
        #expect(Worker.packages(old) != Worker.packages(url))
        #expect(Worker.packages(old) != Worker.packages(bumped))
        #expect(Worker.packages(dir.appendingPathComponent("none.lock")) == nil)
    }
}
