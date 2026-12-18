import Foundation
import TalkCore

/// Всё, что нужно приложению и API: хранилище, очередь, события, расшифровка.
public final class Engine: Sendable {
    public let store: Store
    public let bus: EventBus
    public let queue: JobQueue
    public let transcriber: Transcriber
    public let voices: VoiceBook
    public let contacts: Contacts
    public let todos: TodoList
    public let words: WordBook
    public let fixes: FixBook
    public let callNotes: CallNotes
    public let topics: TopicBook
    public let chats: ChatBook
    let terms = TermCache()
    let suggested: SuggestionBook
    /// Имена участников встречи, во время которой сделана запись; ставит приложение, если есть доступ к Календарю.
    public let attendees = Shared<(@Sendable (Date) -> [String])?>(nil)
    /// Как пользователь называет себя в записях (настройка приложения); "я" узнаётся всегда.
    public let me = Shared("")

    /// run подменяет расшифровку (для проверок без моделей).
    public init(store: Store, transcriber: Transcriber = Transcriber(), bus: EventBus = EventBus(),
                voices: VoiceBook? = nil, run: RunJob? = nil) {
        let root = store.dir.deletingLastPathComponent()
        let voices = voices ?? VoiceBook(file: root.appendingPathComponent("voices.json"))
        self.contacts = Contacts(file: root.appendingPathComponent("contacts.json"))
        let todos = TodoList(file: root.appendingPathComponent("todos.json"))
        let book = self.contacts
        todos.adoptPersonNotes(root.appendingPathComponent("person-notes.json")) { name in
            book.all.filter { Glossary.sameName($0.value, name) }.map(\.key).sorted()
        }
        self.todos = todos
        let words = WordBook(file: root.appendingPathComponent("dictionary.json"))
        let fixes = FixBook(file: root.appendingPathComponent("fixes.json"))
        callNotes = CallNotes(file: root.appendingPathComponent("call-notes.json"))
        topics = TopicBook(file: root.appendingPathComponent("topics.json"))
        chats = ChatBook(dir: root.appendingPathComponent("chats", isDirectory: true))
        suggested = SuggestionBook(file: root.appendingPathComponent("suggested.json"))
        let contacts = self.contacts, attendees = self.attendees, me = self.me
        self.words = words
        self.fixes = fixes
        self.store = store
        self.bus = bus
        self.transcriber = transcriber
        self.voices = voices
        queue = JobQueue(store: store, bus: bus, finish: { r in Engine.finish(&r, voices, contacts, me: me.value) }, run: run ?? { r, progress in
            var r = r
            if r.files.contains(where: Media.isVideo) {
                progress(JobProgress(stage: "достаю звук из видео"))
                if let audio = try await Media.audioCopies(r.files) {
                    r = try store.update(r.id) { $0.files = audio }
                }
            }
            return try await transcriber.transcribe(r.call, r.settings, hints: Engine.hints(r, words, contacts, attendees.value?(r.recorded) ?? []),
                                           fixes: fixes.all, parties: r.files.first.flatMap { PhoneMeta.load(for: $0)?.parties } ?? 1, progress: progress)
        })
    }

    /// Подсказки распознаванию: личный словарь, имя звонящего и участники встречи; слова из настроек добавит расшифровка.
    static func hints(_ r: Record, _ words: WordBook, _ contacts: Contacts, _ attendees: [String] = []) -> [WordEntry] {
        var out = words.active
        for name in attendees { out += Glossary.entries(name: name, source: "calendar", at: 0) }
        if let number = r.call.meta?.number, let name = contacts.name(number) {
            out += Glossary.entries(name: name, source: "contact", at: 0)
        }
        if let who = r.chat?.who, !People.isSelf(who, selfName: "") {
            out += Glossary.entries(name: who, source: "contact", at: 0)
        }
        var seen = Set<String>()
        return out.filter { seen.insert($0.key).inserted }
    }

    /// Готовая запись. В звонке с раздельными каналами левый - всегда я, правый - контакт, если на той стороне
    /// один человек; их голоса запоминаются. Остальным голосам по книге только предлагается имя: ставит его человек.
    static func finish(_ r: inout Record, _ voices: VoiceBook, _ contacts: Contacts, me: String) {
        let phone = r.files.first.flatMap { PhoneMeta.load(for: $0) }
        let contact = r.meta.flatMap { $0.number.isEmpty ? phone?.contact?.trimmingCharacters(in: .whitespaces) : contacts.name($0.number) }
        nameOtherSide(&r, contact: contact, parties: phone?.parties)
        if let c = r.chat { nameSender(&r, c, voices, me: me) }
        let split = r.result?.segments.contains { $0.speaker == stereoSpeakers[0] } == true
        r.guesses = guesses(r.voiceprints, r.names, r.notThem, voices, meta: r.meta, stereo: r.settings.stereo, contacts: contacts.all, me: me)
        guard split, r.meta != nil else { return }
        if let p = r.voiceprints[stereoSpeakers[0]] { voices.learn(me.isEmpty ? stereoSpeakers[0] : me, p, call: true) }
        if let contact, r.names[stereoSpeakers[1]] == contact, let p = r.voiceprints[stereoSpeakers[1]] {
            voices.learn(contact, p, call: true)
        }
    }

    /// Голосовое говорит отправитель: главный голос получает его имя, если человек не подписал голоса сам.
    /// Отпечаток запоминается обычным: голосовое пишут в микрофон, а не через телефонный канал.
    static func nameSender(_ r: inout Record, _ c: ChatRef, _ voices: VoiceBook, me: String) {
        var talk: [String: Double] = [:]
        for s in r.result?.segments ?? [] { talk[s.speaker, default: 0] += s.end - s.start }
        guard !c.who.isEmpty, !r.names.values.contains(c.who),
              let main = talk.max(by: { $0.value < $1.value })?.key, r.names[main] == nil else { return }
        r.names[main] = c.who
        if let p = r.voiceprints[main] {
            voices.learn(People.isSelf(c.who, selfName: me) && !me.isEmpty ? me : c.who, p)
        }
    }

    /// На кого похожи неназванные голоса записи. Голос сам не подписывается: через разные каналы (телефон, Телемост,
    /// микрофон) отпечатки различают людей слабо, и ошибка отдала бы чужому человеку запись, её дела и время.
    /// Каждое имя - одному голосу, тому, что похож сильнее; отвергнутое для голоса не предлагается.
    static func guesses(_ prints: [String: [Float]], _ names: [String: String], _ notThem: [String: [String]],
                        _ book: VoiceBook, meta: Meta?, stereo: Bool, contacts: [String: String] = [:], me: String = "") -> [String: Guess] {
        let free = prints.filter { names[$0.key] == nil && $0.key != stereoSpeakers[0] }
        let allowed = bookFor(prints, names, [], book.book)
        let taken = Set(names.values)
        let away = elsewhere(meta, contacts)
        var pairs: [(label: String, guess: Guess)] = []
        for (label, p) in free {
            let here = voiceKind(meta, stereo: stereo, label)
            for (name, list) in book.kinds where allowed[name] != nil && !taken.contains(name) && !(notThem[label] ?? []).contains(name)
                && !away.contains(where: { VoiceBook.same($0, name) }) {
                guard let best = list.map({ (score: Voices.similarity(p, $0.print), kind: $0.kind) })
                    .filter({ $0.score >= ($0.kind == here ? Voices.suggestAt : Voices.suggestAcross) })
                    .max(by: { $0.score < $1.score }) else { continue }
                pairs.append((label, Guess(name: name, score: best.score, kind: best.kind)))
            }
        }
        var out: [String: Guess] = [:]
        var used = Set<String>()
        for p in pairs.sorted(by: { $0.guess.score > $1.guess.score }) where out[p.label] == nil && !used.contains(p.guess.name) {
            out[p.label] = p.guess
            used.insert(p.guess.name)
        }
        // Звонок с номера из контактов вдвоём: если один голос - я, второй - хозяин номера, даже когда его голоса
        // ещё нет в книге.
        if let m = meta, m.isCall, let owner = contacts[m.number], !taken.contains(where: { VoiceBook.same($0, owner) }),
           !used.contains(where: { VoiceBook.same($0, owner) }), prints.count == 2,
           prints.keys.contains(where: { $0 == stereoSpeakers[0] || People.isSelf(names[$0] ?? out[$0]?.name ?? "", selfName: me) }),
           let rest = prints.keys.first(where: { names[$0] == nil && out[$0] == nil && $0 != stereoSpeakers[0] }),
           !(notThem[rest] ?? []).contains(where: { VoiceBook.same($0, owner) }) {
            out[rest] = Guess(name: owner, score: 0, kind: .call)
        }
        return out
    }

    /// Голос подписан человеком, а на этого человека из других записей того же канала сильнее похож другой голос
    /// этой записи. Внутри канала голоса различаются надёжно: на голосах, названных руками, подсказка сработала
    /// только на двух звонках, где имена стояли наоборот.
    public func misnamed(_ r: Record) -> (voice: String, other: String, source: String?)? {
        let own = Array(r.voiceprints.values)
        let cards = store.cards()
        for (x, name) in r.names.sorted(by: { $0.key < $1.key }) where !name.isEmpty {
            guard let px = r.voiceprints[x] else { continue }
            let kind = Self.voiceKind(r.meta, stereo: r.settings.stereo, x)
            let book = (voices.kinds.first { VoiceBook.same($0.key, name) }?.value ?? [])
                .filter { b in b.kind == kind && !own.contains { Voices.similarity($0, b.print) >= 0.999 } }.map(\.print)
            guard !book.isEmpty else { continue }
            let sx = book.map { Voices.similarity(px, $0) }.max() ?? 0
            for (y, py) in r.voiceprints.sorted(by: { $0.key < $1.key }) where y != x {
                guard let (sy, best) = book.map({ (Voices.similarity(py, $0), $0) }).max(by: { $0.0 < $1.0 }),
                      sy >= Voices.suggestAt, sy - sx >= 0.3 else { continue }
                let source = cards.first { c in c.id != r.id && c.voiceprints.values.contains { Voices.similarity($0, best) >= 0.999 } }?.id
                return (x, y, source)
            }
        }
        return nil
    }

    /// Имена двух голосов наоборот: меняет их местами вместе с делами, выжимкой и книгой голосов.
    @discardableResult
    public func swapNames(_ id: String, _ a: String, _ b: String) throws -> Record {
        let before = try store.get(id)
        let na = before.names[a], nb = before.names[b]
        let r = try update(id) { r in
            r.names[a] = nb
            r.names[b] = na
            r.recognized.removeAll { $0 == a || $0 == b }
            r.guesses[a] = nil
            r.guesses[b] = nil
            for i in (r.promises ?? []).indices {
                let who = r.promises![i].who
                if who == na ?? a { r.promises![i].who = nb ?? a } else if who == nb ?? b { r.promises![i].who = na ?? b }
            }
            if let na, let nb, let s = r.result?.summary {
                r.result?.summary = s.replacingOccurrences(of: na, with: "\u{0}").replacingOccurrences(of: nb, with: na)
                    .replacingOccurrences(of: "\u{0}", with: nb)
            }
        }
        for (label, old, new) in [(a, na, nb), (b, nb, na)] {
            guard let p = r.voiceprints[label] else { continue }
            if let old { voices.unlearn(old, p) }
            if let new { voices.learn(new, p, kind: Self.voiceKind(r.meta, stereo: r.settings.stereo, label)) }
        }
        refreshGuesses()
        return r
    }

    /// Люди с другим номером в контактах: по телефону звонят со своего, а голоса через телефон похожи слишком часто.
    static func elsewhere(_ meta: Meta?, _ contacts: [String: String]) -> Set<String> {
        guard let m = meta, m.isCall, !m.number.isEmpty else { return [] }
        let owner = contacts[m.number]
        return Set(contacts.values).filter { n in owner.map { !VoiceBook.same($0, n) } ?? true }
    }

    /// Канал голоса в записи: звонок, собеседник своей записи созвона (звук системы) или микрофон рядом.
    public static func voiceKind(_ meta: Meta?, stereo: Bool, _ label: String) -> VoiceKind {
        if meta?.isCall == true { return .call }
        return stereo && label != stereoSpeakers[0] ? .online : .mic
    }

    /// Книга для узнавания в одной записи: без тех, кто похож и на уже подписанный здесь голос - мой канал или названного
    /// человека. Такой отпечаток узнаёт не человека, а звук канала: голос из Телемоста похож на любой голос из Телемоста.
    static func bookFor(_ prints: [String: [Float]], _ names: [String: String], _ recognized: [String],
                        _ book: [String: [[Float]]]) -> [String: [[Float]]] {
        let known = prints.compactMap { label, p -> (name: String, print: [Float])? in
            if label == stereoSpeakers[0] { return (names[label] ?? label, p) }
            guard let n = names[label], !recognized.contains(label) else { return nil }
            return (n, p)
        }
        return book.filter { name, list in
            !known.contains { k in
                !VoiceBook.same(k.name, name) && !(People.isSelf(k.name, selfName: "") && People.isSelf(name, selfName: ""))
                    && (list.map { Voices.similarity(k.print, $0) }.max() ?? 0) >= Voices.recognizeAt
            }
        }
    }

    /// Даёт голосу имя и запоминает его отпечаток, чтобы в следующих записях узнать человека самому.
    @discardableResult
    public func rename(_ id: String, voice: String, to name: String) throws -> Record {
        let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let old = try store.get(id).names[voice]
        let r = try update(id) { r in
            r.names[voice] = n.isEmpty ? nil : n
            r.recognized.removeAll { $0 == voice }
            r.guesses[voice] = nil
            r.guesses = r.guesses.filter { $0.value.name != n }
            // Дела выписаны с прежним именем голоса: оно стоит в них текстом, а не меткой.
            if let old, !old.isEmpty, old != n {
                for i in (r.promises ?? []).indices where r.promises![i].who == old { r.promises![i].who = n.isEmpty ? voice : n }
                if n.isEmpty == false, let s = r.result?.summary { r.result?.summary = s.replacingOccurrences(of: old, with: n) }
            }
        }
        if !n.isEmpty, !n.hasPrefix("+"), !n.hasPrefix("голос") {
            words.add(Glossary.entries(name: n, source: "voice", at: WordBook.now))
        }
        // Исправили имя: голос этой записи уходит из книги прежнего человека, иначе его будут путать с этим.
        if let old, !old.isEmpty, old != n, let print = r.voiceprints[voice] { voices.unlearn(old, print) }
        if !n.isEmpty, let print = r.voiceprints[voice] {
            voices.learn(n, print, kind: Self.voiceKind(r.meta, stereo: r.settings.stereo, voice))
        }
        if old != n {
            refreshGuesses()
        }
        // Звонок с номера, где теперь назван единственный собеседник: номер - его.
        for (number, person) in People.numberLinks([RecordCard(r)], selfName: me.value) where contacts.name(number) == nil {
            contacts.set(number, person)
        }
        return r
    }

    /// Имя номера: звонки с него собираются к человеку, само имя уходит в словарь.
    public func nameNumber(_ number: String, _ name: String) {
        let n = name.trimmingCharacters(in: .whitespaces)
        contacts.set(number, n)
        if !n.isEmpty, !n.hasPrefix("+") { words.add(Glossary.entries(name: n, source: "voice", at: WordBook.now)) }
    }

    /// Имена из книги голосов, которых нет в словаре: голоса называли раньше, чем словарь стал их собирать.
    /// Только голоса: их называл сам человек, а имя контакта с телефона бывает пометкой ("Мама", "Офис").
    /// Удалённое из словаря не возвращается - его ключ уже есть.
    public func fillWords() {
        let known = Set(words.all.map(\.key))
        let fresh = voices.all.map(\.name).filter { !$0.hasPrefix("+") && !$0.hasPrefix("голос") && !People.isSelf($0, selfName: me.value) }
            .flatMap { Glossary.entries(name: $0, source: "voice", at: WordBook.now) }
            .filter { !known.contains($0.key) }
        words.add(Array(Dictionary(fresh.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a }).values))
    }

    /// Правка реплики из кусков from...to; исправленные имена уходят в словарь.
    @discardableResult
    public func edit(_ id: String, from: Int, to: Int, text: String?, speaker: String?) throws -> Record {
        var old = ""
        let r = try update(id) { r in
            try r.edit(from: from, to: to, text: text, speaker: speaker)
            old = (r.result?.segments[from...to] ?? []).map(\.text).joined(separator: " ")
        }
        if let text {
            let now = WordBook.now
            // В словарь сами идут только имена; любое исправленное слово ставится потом в спорные места.
            words.add(Glossary.corrections(old: old, new: text).filter { $0.kind == "name" }
                .compactMap { Glossary.entry($0.word, kind: $0.kind, source: "edit", at: now) })
            fixes.learn(old: old, new: text)
        }
        return r
    }

    /// Отметка "сделано", решение, срок или текст обещания; у каждого поля своё время правки, и правка
    /// с другого устройства, сделанная раньше, не перебивает более позднюю. due: "yyyy-MM-dd" или "" - без срока.
    @discardableResult
    public func setPromise(_ id: String, promise: String, done: Bool? = nil, state: String? = nil, due: String? = nil,
                           what: String? = nil, body: String? = nil, at: Date = Date()) throws -> Record {
        try update(id) { r in
            guard let i = r.promises?.firstIndex(where: { $0.id == promise }), var p = r.promises?[i] else { return }
            if let done, !(p.doneChanged.map { $0 > at } ?? false) {
                p.done = done
                p.doneChanged = at
                // Отметили сделанным - значит, дело настоящее.
                if done, (p.state ?? "suggested") == "suggested" {
                    p.state = "accepted"
                    p.stateChanged = at
                }
            }
            // Позднее решение побеждает; при равном времени - отказ.
            if let state, p.stateChanged.map({ $0 < at || ($0 == at && state == "rejected") }) ?? true {
                p.state = state
                p.stateChanged = at
            }
            // Прозвучавшая фраза срока после правки уже не верна.
            if let due, !(p.dueChanged.map { $0 > at } ?? false) {
                p.dueOn = due
                p.due = ""
                p.dueChanged = at
            }
            if let what, !what.isEmpty, !(p.whatChanged.map { $0 > at } ?? false) {
                p.what = what
                p.whatChanged = at
            }
            if let body, !(p.bodyChanged.map { $0 > at } ?? false) {
                p.body = body
                p.bodyChanged = at
            }
            r.promises?[i] = p
        }
    }

    /// Заметка к готовой записи; at - секунда разговора, если её писали, слушая запись.
    @discardableResult
    public func addNote(_ id: String, text: String, at: Double? = nil) throws -> Record {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return try update(id) { r in
            if !t.isEmpty { r.notes.append(Note(at: at, text: t)) }
        }
    }

    /// Обещание, добавленное пользователем руками: сразу принятое.
    @discardableResult
    public func addPromise(_ id: String, who: String, what: String, due: String = "", at: Double = 0) throws -> Record {
        let w = what.trimmingCharacters(in: .whitespacesAndNewlines)
        return try update(id) { r in
            guard !w.isEmpty else { return }
            var p = Promise(id: "\(id)-m\(Int(Date().timeIntervalSince1970))", who: who, what: w, due: due, at: at)
            p.state = "accepted"
            p.stateChanged = Date()
            r.promises = (r.promises ?? []) + [p]
        }
    }

    /// Участники записи руками: позднее изменение побеждает, при равном времени - удаление.
    @discardableResult
    public func setPeople(_ id: String, add: [String] = [], remove: [String] = [], at: Date = Date()) throws -> Record {
        try update(id) { r in
            for (name, deleted) in add.map({ ($0, false) }) + remove.map({ ($0, true) }) {
                let n = name.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !n.isEmpty else { continue }
                if let i = r.people.firstIndex(where: { Glossary.samePerson($0.name, n) }) {
                    let p = r.people[i]
                    if p.updated < at || (p.updated == at && deleted) {
                        r.people[i] = Participant(name: p.name, deleted: deleted, updated: at)
                    }
                } else {
                    r.people.append(Participant(name: n, deleted: deleted, updated: at))
                }
            }
        }
    }

    /// Перенос заметки на другую секунду; nil - без времени.
    @discardableResult
    public func moveNote(_ id: String, note: String, at: Double?) throws -> Record {
        try update(id) { r in
            guard let i = r.notes.firstIndex(where: { $0.id == note }) else { return }
            r.notes[i].at = at
            r.notes[i].updated = Date()
        }
    }

    /// Правка заметки; пустой текст удаляет. Дописанное помощником сбрасывается: оно было к старому тексту.
    @discardableResult
    public func editNote(_ id: String, note: String, text: String) throws -> Record {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return try update(id) { r in
            guard let i = r.notes.firstIndex(where: { $0.id == note }) else { return }
            if t.isEmpty {
                r.notes.remove(at: i)
                r.deletedNotes.append(note)
            } else if r.notes[i].text != t {
                r.notes[i].text = t
                r.notes[i].enhanced = nil
                r.notes[i].updated = Date()
            }
        }
    }

    /// Флажок записи убирается; у флажка с телефона остаётся надгробие, чтобы он не вернулся с описанием.
    @discardableResult
    public func removeMark(_ id: String, at: Double) throws -> Record {
        try update(id) { r in
            if let m = r.marks.first(where: { $0.at == at }), let mid = m.id { r.deletedNotes.append(mid) }
            r.marks.removeAll { $0.at == at }
        }
    }

    /// Подписанный флажок становится пометкой на том же месте и с тем же id.
    @discardableResult
    public func signMark(_ id: String, at: Double, text: String) throws -> Record {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return try update(id) { r in
            guard !t.isEmpty, let m = r.marks.first(where: { $0.at == at }) else { return }
            r.marks.removeAll { $0.at == at }
            r.notes.append(Note(id: m.id ?? UUID().uuidString, at: at, text: t, updated: Date()))
        }
    }

    /// Все люди по готовым записям.
    public func people() -> [Person] {
        People.build(store.cards().filter { $0.task == nil }, contacts: contacts.all, selfName: me.value)
    }

    /// Новое имя сразу узнаётся и в уже готовых записях, где этот голос ещё без имени.
    /// Новая модель отпечатков: отпечатки всех записей заново, книга голосов - по именам, которые дал человек,
    /// и по раздельным звонкам, потом голоса узнаются заново.
    public func reprintAll(progress: @Sendable (Int, Int) -> Void = { _, _ in }) async {
        let todo = store.cards().filter { $0.done && !$0.voiceprints.isEmpty }
        for (i, card) in todo.enumerated() {
            progress(i, todo.count)
            guard let r = try? store.get(card.id), let prints = try? await transcriber.reprint(r) else { continue }
            _ = try? update(card.id) { $0.voiceprints = prints }
        }
        voices.reset()
        let me = me.value
        for card in store.cards() where card.done {
            let split = card.voiceprints[stereoSpeakers[0]] != nil && card.meta?.isCall == true
            for (label, name) in card.names where !name.isEmpty && !card.recognized.contains(label) {
                if let p = card.voiceprints[label] { voices.learn(name, p, kind: Self.voiceKind(card.meta, stereo: card.settings.stereo, label)) }
            }
            if split, card.names[stereoSpeakers[0]] == nil, let p = card.voiceprints[stereoSpeakers[0]] {
                voices.learn(me.isEmpty ? stereoSpeakers[0] : me, p, call: true)
            }
        }
        refreshGuesses()
        progress(todo.count, todo.count)
    }

    /// Догадки по голосам заново во всех готовых записях, кроме except: книга голосов поменялась.
    /// Имена, которые голоса когда-то получили сами (до догадок), снимаются и становятся догадками.
    public func refreshGuesses(except id: String = "") {
        for card in store.cards() where card.id != id && card.done && !card.voiceprints.isEmpty {
            var names = card.names
            for label in card.recognized { names[label] = nil }
            let fresh = Self.guesses(card.voiceprints, names, card.notThem ?? [:], voices, meta: card.meta, stereo: card.settings.stereo,
                                     contacts: contacts.all, me: me.value)
            guard fresh != (card.guesses ?? [:]) || !card.recognized.isEmpty else { continue }
            _ = try? update(card.id) { r in
                for label in r.recognized { r.names[label] = nil }
                r.recognized = []
                r.guesses = fresh
            }
        }
    }

    /// "Не он": имя больше не предлагается этому голосу, на его место - следующая догадка, если есть.
    @discardableResult
    public func rejectGuess(_ id: String, voice: String) throws -> Record {
        let book = voices, known = contacts.all, me = me.value
        return try update(id) { r in
            guard let g = r.guesses[voice] else { return }
            r.notThem[voice, default: []].append(g.name)
            r.guesses = Self.guesses(r.voiceprints, r.names, r.notThem, book, meta: r.meta, stereo: r.settings.stereo, contacts: known, me: me)
        }
    }

    /// Хранилище в обычном месте.
    public convenience init() throws {
        self.init(store: try Store())
    }

    /// Раскрывает папки в звуковые файлы.
    public static func collect(_ paths: [String]) throws -> [String] {
        var files: [String] = []
        for p in paths {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: p, isDirectory: &isDir) else { throw EngineError.noFile(p) }
            if !isDir.boolValue {
                files.append(p)
                continue
            }
            let names = try FileManager.default.contentsOfDirectory(atPath: p).sorted()
            files += names.filter { audioExtensions.contains(($0 as NSString).pathExtension.lowercased()) }
                .map { (p as NSString).appendingPathComponent($0) }
        }
        return files
    }

    /// Заводит записи по файлам и папкам (части звонков склеиваются) и ставит новые в очередь.
    /// Уже известный звук не расшифровывается второй раз: возвращается его запись.
    /// again - звук прислали заново вручную: убранный с Мака заводится, из корзины возвращается, неудачный идет в очередь.
    @discardableResult
    public func add(_ paths: [String], settings: Settings, again: Bool = false) async throws -> [Record] {
        var out: [Record] = []
        for p in paths where Self.isChatExport(p) {
            out += try await importChats(URL(fileURLWithPath: p, isDirectory: true), consent: true, settings: settings)
        }
        let paths = paths.filter { !Self.isChatExport($0) }
        var memoTitles: [String: [String: String]] = [:]
        for call in Call.group(try Self.collect(paths)) {
            let made: (record: Record, created: Bool)
            do {
                made = try store.create(call, settings: settings, unblock: again)
            } catch StoreError.blocked {
                continue
            }
            var (r, created) = made
            if again && !created {
                if r.trashed != nil { r = try restore(r.id) }
                if r.status == .failed || r.status == .canceled {
                    try await queue.add(r.id)
                    r = try store.get(r.id)
                }
            }
            if created, VoiceMemo.date(path: r.files[0]) != nil {
                // Название из Диктофона берём из базы рядом с файлом, одной выборкой на папку.
                let dir = URL(fileURLWithPath: r.files[0]).deletingLastPathComponent()
                if memoTitles[dir.path] == nil { memoTitles[dir.path] = await VoiceMemos.titles(in: dir) }
                if let t = memoTitles[dir.path]?[URL(fileURLWithPath: r.files[0]).lastPathComponent] {
                    r = try store.update(r.id) { $0.title = t }
                }
            }
            if created { bus.publish(Event(kind: .record, id: r.id, status: r.status)) }
            if created {
                applyCallNotes(r.id, files: r.files)
                r = (try? store.get(r.id)) ?? r
            }
            if created, PhoneMeta.load(for: r.files[0]) != nil {
                applyPhoneMeta(for: r.files[0])
                r = (try? store.get(r.id)) ?? r
            }
            out.append(r)
        }
        await queue.poke()
        return out
    }

    /// Звук записи переехал: Spotlight ищет файлы по имени, а сумма звука подтверждает, что это они.
    @discardableResult
    public func findMoved(_ id: String) async -> Bool {
        guard let r = try? store.get(id), !r.missing.isEmpty else { return false }
        let fm = FileManager.default
        var combos: [[String]] = [[]]
        for f in r.files {
            var found = [f]
            if !fm.fileExists(atPath: f) {
                let name = (f as NSString).lastPathComponent
                    .replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"").replacingOccurrences(of: "*", with: "\\*")
                let out = (try? await Exec.run("mdfind", ["kMDItemFSName == \"\(name)\""])) ?? Data()
                found = String(decoding: out, as: UTF8.self).split(separator: "\n").map(String.init).filter { fm.fileExists(atPath: $0) }
            }
            combos = Array(combos.flatMap { c in found.map { c + [$0] } }.prefix(32))
        }
        let size = { (files: [String]) in
            files.reduce(Int64(0)) { $0 + (((try? fm.attributesOfItem(atPath: $1))?[.size] as? NSNumber)?.int64Value ?? 0) }
        }
        for c in combos where size(c) == r.size {
            guard let moved = try? store.relocate(id, to: c) else { continue }
            bus.publish(Event(kind: .record, id: id, status: moved.status))
            return true
        }
        return false
    }

    /// Меняет запись и сообщает подписчикам.
    @discardableResult
    public func update(_ id: String, _ body: (inout Record) throws -> Void) throws -> Record {
        let r = try store.update(id, body)
        bus.publish(Event(kind: .record, id: id, status: r.status))
        return r
    }

    public func delete(_ id: String) async throws {
        try? await queue.cancel(id)
        try store.delete(id)
        bus.publish(Event(kind: .deleted, id: id))
    }

    /// В корзину: с телефона уйдёт тоже. Более позднее возвращение из корзины не перебивается.
    @discardableResult
    public func trash(_ id: String, at: Date = Date()) async throws -> Record {
        let r = try store.get(id)
        guard (r.restored ?? .distantPast) <= at else { return r }
        try? await queue.cancel(id)
        return try update(id) { $0.trashed = at }
    }

    /// Из корзины обратно; более позднее удаление не перебивается.
    @discardableResult
    public func restore(_ id: String, at: Date = Date()) throws -> Record {
        let r = try store.get(id)
        guard (r.trashed ?? .distantPast) < at else { return r }
        return try update(id) {
            $0.trashed = nil
            $0.restored = at
        }
    }

    /// Убрать только с Мака: телефон эту запись оставляет, а Мак её с телефона больше не принимает.
    public func forgetHere(_ id: String) async throws {
        store.block(id)
        try await delete(id)
    }

    /// Чистит корзину: что лежит дольше days дней, стирается насовсем вместе со звуком из папок приложения.
    /// Файлы из чужих папок (Диктофон, свои папки пользователя) остаются.
    public func purgeTrash(days: Int = 30, now: Date = Date()) async {
        for card in store.trash() where card.trashed.map({ now.timeIntervalSince($0) > Double(days) * 86400 }) ?? false {
            await purge(card.id)
        }
    }

    /// Стирает запись насовсем; звук - только из папок приложения.
    public func purge(_ id: String) async {
        guard let card = store.card(id) else { return }
        let own = [Paths.recordings, Paths.data.appendingPathComponent("inbox", isDirectory: true), Media.folder,
                   Paths.data.appendingPathComponent("imports", isDirectory: true)].map { $0.standardizedFileURL.path }
        for f in card.files where own.contains(where: { URL(fileURLWithPath: f).standardizedFileURL.path.hasPrefix($0 + "/") }) {
            try? FileManager.default.removeItem(atPath: f)
        }
        try? await delete(id)
    }

    /// Пишет выжимку для готовой записи.
    public func summarize(_ id: String, llm: String) async throws -> Record {
        let r = try store.get(id)
        var s = r.settings
        s.llm = llm
        let text = try await transcriber.summarize(r.view, s)
        return try update(id) { r in
            r.result?.summary = text
            r.settings.llm = llm
        }
    }
}

public enum EngineError: LocalizedError {
    case noFile(String)

    public var errorDescription: String? {
        switch self {
        case .noFile(let p): return "нет такого файла: \(p)"
        }
    }
}
