import Foundation
import TalkCore

/// Откуда голосовое: переписка, сообщение и кто его прислал.
public struct ChatRef: Codable, Sendable, Equatable {
    public var chat: String
    public var message: Int
    public var from: String
    /// Имя, которым подписан голос отправителя.
    public var who: String

    public init(chat: String, message: Int, from: String, who: String) {
        self.chat = chat
        self.message = message
        self.from = from
        self.who = who
    }
}

/// Чат из выгрузок: переписка, разбирать ли его, куда класть текст для агента, тема и имена отправителей.
public struct ChatInfo: Codable, Sendable, Equatable, Identifiable {
    public enum Decision: String, Codable, Sendable {
        case ask, yes, no
    }

    /// Какие сообщения пришли в одной выгрузке: id в чате растут со временем, хватает краёв.
    public struct Span: Codable, Sendable, Equatable {
        public var first: Int
        public var last: Int
    }

    public var log: ChatLog
    public var decision: Decision
    public var folder: String?
    public var topic: String?
    /// id отправителя -> имя человека.
    public var names: [String: String]
    /// Папка выгрузки -> её сообщения.
    public var exports: [String: Span]

    public var id: String { log.key }

    public init(log: ChatLog, decision: Decision = .ask, folder: String? = nil, topic: String? = nil,
                names: [String: String] = [:], exports: [String: Span] = [:]) {
        self.log = log
        self.decision = decision
        self.folder = folder
        self.topic = topic
        self.names = names
        self.exports = exports
    }

    public func name(_ from: String, _ fallback: String) -> String {
        names[from].flatMap { $0.isEmpty ? nil : $0 } ?? fallback
    }

    /// Где между выгрузками чата могли пропасть сообщения: id первого сообщения после щели.
    public var gaps: Set<Int> { ChatText.gaps(exports.values.map { ($0.first, $0.last) }) }

    /// Голосовые и кружки, которые есть файлом.
    public var voices: [ChatMessage] { log.messages.filter { $0.isVoice && $0.file != nil } }

    /// Кто присылал голосовые: id -> имя в мессенджере, по первому появлению.
    public var voiceSenders: [(from: String, name: String)] {
        var out: [(from: String, name: String)] = []
        for m in voices where !out.contains(where: { $0.from == m.from }) { out.append((m.from, m.name)) }
        return out
    }
}

/// Переписки на диске: по файлу на чат в chats/, там же их тексты для агента.
public final class ChatBook: Sendable {
    public let dir: URL
    private let chats: Shared<[String: ChatInfo]>
    /// Свой id отправителя в Telegram.
    private let ownID: Shared<String?>

    public init(dir: URL) {
        self.dir = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var all: [String: ChatInfo] = [:]
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        for f in files where f.pathExtension == "json" && f.lastPathComponent != "me.json" {
            if let info = (try? Data(contentsOf: f)).flatMap({ try? JSONDecoder.iso.decode(ChatInfo.self, from: $0) }) {
                all[info.id] = info
            }
        }
        chats = Shared(all)
        ownID = Shared((try? Data(contentsOf: dir.appendingPathComponent("me.json"))).flatMap { try? JSONDecoder().decode(String.self, from: $0) })
    }

    public var all: [ChatInfo] { chats.value.values.sorted { ($0.log.messages.last?.date ?? .distantPast) > ($1.log.messages.last?.date ?? .distantPast) } }

    public var waiting: [ChatInfo] { all.filter { $0.decision == .ask } }

    public func get(_ key: String) -> ChatInfo? { chats.value[key] }

    public var me: String? { ownID.value }

    func setMe(_ id: String) {
        guard ownID.value != id else { return }
        ownID.value = id
        try? JSONEncoder().encode(id).save(to: dir.appendingPathComponent("me.json"))
    }

    /// Меняет чат под замком и сохраняет; nil из body - чат не трогали.
    @discardableResult
    func change(_ key: String, _ body: (inout ChatInfo?) -> Void) -> ChatInfo? {
        let (info, data) = chats.withLock { all -> (ChatInfo?, Data?) in
            var c = all[key]
            body(&c)
            all[key] = c
            return (c, try? c.map { try JSONEncoder.iso.encode($0) })
        }
        let file = dir.appendingPathComponent(key + ".json")
        if let data {
            do {
                try data.save(to: file)
            } catch {
                Log.error("переписки", "не сохранился \(key): \(error.localizedDescription)")
            }
        } else if info == nil {
            try? FileManager.default.removeItem(at: file)
        }
        return info
    }

    public func textFile(_ key: String) -> URL { dir.appendingPathComponent(key + ".md") }
}

/// Слежение за папкой выгрузок Telegram Desktop: новая выгрузка разбирается, когда её дописали.
public actor ChatWatcher {
    private let engine: Engine
    private let stateFile: URL
    private let settings: @Sendable () -> Settings
    private var state: State
    private var loop: Task<Void, Never>?
    private var listen: Task<Void, Never>?
    private var dirty: Set<String> = []
    private var flush: Task<Void, Never>?

    struct State: Codable {
        var enabled = true
        /// Папка выгрузки -> размер result.json, при котором её уже разобрали или решили не брать.
        var seen: [String: Int64] = [:]
    }

    /// Куда Telegram Desktop кладёт выгрузки, если не выбрать другое.
    public static var folder: URL {
        FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Downloads/Telegram Desktop", isDirectory: true)
    }

    public init(engine: Engine, stateFile: URL = Paths.data.appendingPathComponent("chat-watch.json"),
                settings: @escaping @Sendable () -> Settings) {
        self.engine = engine
        self.stateFile = stateFile
        self.settings = settings
        state = (try? Data(contentsOf: stateFile)).flatMap { try? JSONDecoder().decode(State.self, from: $0) } ?? State()
    }

    public var enabled: Bool { state.enabled }

    public func setEnabled(_ on: Bool) {
        state.enabled = on
        save()
    }

    public func start(every: Duration = .seconds(15)) {
        guard loop == nil else { return }
        // Новая версия могла поменять вид текста переписки: разобранные чаты переписываются сразу.
        for c in engine.chats.all where c.decision == .yes { engine.writeChatTexts(c.id) }
        let events = engine.bus.subscribe()
        listen = Task { [weak self] in
            for await e in events where e.kind == .record {
                guard let id = e.id, let key = self?.engine.store.card(id)?.chat?.chat else { continue }
                await self?.touch(key)
            }
        }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.scan()
                try? await Task.sleep(for: every)
            }
        }
    }

    public func stop() {
        loop?.cancel()
        listen?.cancel()
        loop = nil
        listen = nil
    }

    /// Голосовое чата расшифровалось или его поправили: тексты переписки пишутся заново, не чаще раза в 2 секунды.
    func touch(_ key: String) {
        dirty.insert(key)
        guard flush == nil else { return }
        flush = Task { [weak self] in
            try? await Task.sleep(for: .seconds(2))
            await self?.writeDirty()
        }
    }

    private func writeDirty() {
        let keys = dirty
        dirty = []
        flush = nil
        for key in keys { engine.writeChatTexts(key) }
    }

    /// Один проход: выгрузки, у которых result.json читается и не менялся 10 секунд.
    public func scan(now: Date = Date()) async {
        guard state.enabled else { return }
        let fm = FileManager.default
        let dirs = (try? fm.contentsOfDirectory(at: Self.folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        var changed = false
        for dir in dirs {
            let json = dir.appendingPathComponent("result.json")
            guard let a = try? fm.attributesOfItem(atPath: json.path), let size = (a[.size] as? NSNumber)?.int64Value,
                  state.seen[dir.path] != size, now.timeIntervalSince(a[.modificationDate] as? Date ?? now) >= 10 else { continue }
            do {
                try await engine.importChats(dir, consent: false, settings: settings())
            } catch {
                // Оборванная выгрузка: берём снова, только если файл изменится.
                Log.info("переписки", "выгрузка не читается: \(dir.lastPathComponent)")
            }
            state.seen[dir.path] = size
            changed = true
        }
        if changed { save() }
    }

    private func save() {
        try? JSONEncoder().encode(state).save(to: stateFile)
    }
}

extension Engine {
    /// Папка выгрузки Telegram Desktop: в ней лежит result.json.
    public static func isChatExport(_ path: String) -> Bool {
        var dir: ObjCBool = false
        return FileManager.default.fileExists(atPath: path, isDirectory: &dir) && dir.boolValue
            && FileManager.default.fileExists(atPath: (path as NSString).appendingPathComponent("result.json"))
    }

    /// Выгрузка Telegram: переписки склеиваются с прежними. Чат, который разрешили разбирать (или consent -
    /// выгрузку принесли руками), получает записи голосовых и тексты для агента; новый чат ждёт ответа.
    @discardableResult
    public func importChats(_ folder: URL, consent: Bool, settings: Settings) async throws -> [Record] {
        let parsed = try TelegramExport.parse(Data(contentsOf: folder.appendingPathComponent("result.json")), folder: folder)
        if let me = parsed.me { chats.setMe(me) }
        for log in parsed.chats where chats.me == nil && log.isPersonal {
            if let mine = log.messages.first(where: { $0.from != log.peer && !$0.from.isEmpty }) { chats.setMe(mine.from) }
        }
        var out: [Record] = []
        for log in parsed.chats {
            let known = chats.get(log.key)
            if known?.decision == .no && !consent { continue }
            let people = self.people()
            let info = chats.change(log.key) { c in
                var info = c ?? ChatInfo(log: ChatLog(key: log.key, name: log.name, kind: log.kind, peer: log.peer))
                if consent { info.decision = .yes }
                info.log = info.log.merged(with: log)
                if let first = log.messages.first?.id, let last = log.messages.last?.id {
                    info.exports[folder.standardizedFileURL.path] = ChatInfo.Span(first: first, last: last)
                }
                for m in log.messages where info.names[m.from] == nil && !m.from.isEmpty {
                    info.names[m.from] = senderName(m.from, m.name, people)
                }
                c = info
            }
            guard let info else { continue }
            Log.info("переписки", "\(log.key): \(log.messages.count) сообщений, голосовых \(log.messages.filter(\.isVoice).count)")
            if info.decision == .yes {
                out += try await chatVoices(log.key, settings: settings)
                writeChatTexts(log.key)
            }
        }
        bus.publish(Event(kind: .chats))
        await queue.poke()
        return out
    }

    /// Имя отправителя по умолчанию: я, человек из записей с тем же именем или имя из мессенджера.
    /// Два подходящих человека (тёзки) - не угадываем: имя из мессенджера, а выбрать поможет подсказка в окне чата.
    func senderName(_ from: String, _ shown: String, _ people: [Person]) -> String {
        if from == chats.me { return me.value.isEmpty ? "я" : me.value }
        let known = Array(Set(people.map(\.name) + contacts.all.values)).filter { !$0.hasPrefix("+") }
        if let exact = known.first(where: { Glossary.key($0) == Glossary.key(shown) }) { return exact }
        let similar = known.filter { Glossary.samePerson($0, shown) }
        return similar.count == 1 ? similar[0] : shown
    }

    /// Ответ на новый чат: разбирать (голосовые - в записи) или не трогать (переписка забывается).
    public func decideChat(_ key: String, _ decision: ChatInfo.Decision, settings: Settings) async throws {
        chats.change(key) { c in
            c?.decision = decision
            if decision == .no {
                c?.log.messages = []
                c?.exports = [:]
            }
        }
        if decision == .yes {
            _ = try await chatVoices(key, settings: settings)
            writeChatTexts(key)
            await queue.poke()
        }
        bus.publish(Event(kind: .chats))
    }

    /// Папка для текста агенту, тема и имена отправителей чата. Тема ставится голосовым без своей темы.
    public func setChat(_ key: String, folder: String?? = nil, topic: String?? = nil, names: [String: String] = [:]) throws {
        let old = chats.get(key)
        guard let info = chats.change(key, { c in
            if let folder { c?.folder = folder }
            if let topic { c?.topic = topic }
            for (from, name) in names { c?.names[from] = name.trimmingCharacters(in: .whitespaces) }
        }) else { return }
        if let topic, let t = topic {
            for m in info.log.messages {
                guard let id = m.record, let card = store.card(id), card.topic == nil || card.topic == old?.topic else { continue }
                try setTopic(id, topic: t)
            }
        }
        for (from, _) in names {
            let who = info.name(from, "")
            for m in info.log.messages where m.from == from {
                guard let id = m.record, let r = try? store.get(id), let c = r.chat, c.who != who, !who.isEmpty else { continue }
                // Переподписываем только голос, который подписал импорт, а не человек.
                if let label = r.names.first(where: { $0.value == c.who })?.key {
                    try rename(id, voice: label, to: who)
                }
                try update(id) { $0.chat?.who = who }
            }
        }
        writeChatTexts(key)
        bus.publish(Event(kind: .chats))
    }

    /// Записи голосовых: файл копируется в данные приложения, чтобы пережить уборку загрузок; тот же звук -
    /// та же запись, в том числе добавленная раньше руками.
    func chatVoices(_ key: String, settings: Settings) async throws -> [Record] {
        guard let info = chats.get(key), info.decision == .yes else { return [] }
        var s = settings
        s.stereo = false
        s.diarize = true
        s.voices = 1
        let dir = store.dir.deletingLastPathComponent().appendingPathComponent("recordings/telegram/" + key, isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        var out: [Record] = []
        var made: [Int: String] = [:]
        for m in info.voices where m.record.flatMap({ store.card($0) }) == nil {
            guard let src = m.file, FileManager.default.fileExists(atPath: src) else { continue }
            let dst = dir.appendingPathComponent("\(m.id)-" + (src as NSString).lastPathComponent)
            if !FileManager.default.fileExists(atPath: dst.path) { try FileManager.default.copyItem(atPath: src, toPath: dst.path) }
            let created: (record: Record, created: Bool)
            do {
                created = try store.create(Call(files: [dst.path]), settings: s)
            } catch StoreError.blocked {
                continue
            }
            var r = created.record
            if !r.files.contains(dst.path) { try? FileManager.default.removeItem(at: dst) }
            let ref = ChatRef(chat: key, message: m.id, from: m.from, who: info.name(m.from, m.name))
            let me = me.value
            r = try store.update(r.id) { r in
                r.chat = ref
                if created.created {
                    r.title = (m.media == .round ? "Кружок" : "Голосовое") + " · " + info.log.name
                    r.recorded = m.date
                } else if r.status == .done {
                    Engine.nameSender(&r, ref, voices, me: me)
                }
            }
            if created.created, let t = info.topic { r = try setTopic(r.id, topic: t) }
            bus.publish(Event(kind: .record, id: r.id, status: r.status))
            made[m.id] = r.id
            out.append(r)
        }
        if !made.isEmpty {
            chats.change(key) { c in
                guard var info = c else { return }
                for i in info.log.messages.indices {
                    if let id = made[info.log.messages[i].id] { info.log.messages[i].record = id }
                }
                c = info
            }
        }
        return out
    }

    /// Тексты переписки для агента: в данных приложения, в папке чата и chat.md в каждой выгрузке, что ещё лежит.
    /// Пути к вложениям в chat.md - от папки выгрузки, в файле агента - к копиям рядом с ним: тексты не теряют
    /// вложения, когда выгрузки переносят или чистят загрузки.
    public func writeChatTexts(_ key: String) {
        guard let info = chats.get(key), info.decision == .yes else { return }
        let store = store
        let voice: (String) -> String? = { id in
            guard let r = try? store.get(id), r.status == .done else { return nil }
            return Self.heard(r.view)
        }
        // Файл вложения сейчас: в выгрузке, а у голосового - ещё и копия в данных приложения.
        let source: (ChatMessage) -> String? = { m in
            if let f = m.file, FileManager.default.fileExists(atPath: f) { return f }
            return m.isVoice ? m.record.flatMap { store.card($0)?.files.first } : nil
        }
        let now = Date()
        let gaps = info.gaps
        func write(_ text: String, _ url: URL) {
            do {
                try Data(text.utf8).save(to: url)
            } catch {
                Log.error("переписки", "не записался \(url.path): \(error.localizedDescription)")
            }
        }
        write(ChatText.render(info.log, names: info.names, voice: voice, path: source, gaps: gaps, updated: now), chats.textFile(key))
        if let f = info.folder {
            let dir = URL(fileURLWithPath: f)
            let name = info.log.name.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-")
            let files = name + " - вложения"
            let copy: (ChatMessage) -> String? = { m in
                guard let src = source(m) else { return nil }
                let rel = files + "/\(m.id)-" + (src as NSString).lastPathComponent
                let to = dir.appendingPathComponent(rel)
                if !FileManager.default.fileExists(atPath: to.path) {
                    try? FileManager.default.createDirectory(at: to.deletingLastPathComponent(), withIntermediateDirectories: true)
                    try? FileManager.default.copyItem(atPath: src, toPath: to.path)
                }
                return rel
            }
            write(ChatText.render(info.log, names: info.names, voice: voice, path: copy, gaps: gaps, updated: now),
                  dir.appendingPathComponent(name + ".md"))
        }
        for (path, span) in info.exports.sorted(by: { $0.key < $1.key }) where FileManager.default.fileExists(atPath: path) {
            let base = path + "/"
            let relative: (ChatMessage) -> String? = { m in m.file.flatMap { $0.hasPrefix(base) ? String($0.dropFirst(base.count)) : nil } }
            let ids = Set(info.log.messages.map(\.id).filter { (span.first...span.last).contains($0) })
            write(ChatText.render(info.log, names: info.names, voice: voice, path: relative, only: ids, updated: now),
                  URL(fileURLWithPath: path).appendingPathComponent("chat.md"))
        }
    }

    /// Расшифровка голосового одним абзацем; если голосов несколько - по репликам с именами.
    static func heard(_ t: Transcript) -> String {
        let segs = t.segments.filter { !$0.text.trimmingCharacters(in: .whitespaces).isEmpty }
        let text = { (s: Seg) in ChatText.doubts(s.text, s.unsure) }
        guard Set(segs.map(\.speaker)).count > 1 else { return segs.map(text).joined(separator: " ") }
        var lines: [(String, String)] = []
        for s in segs {
            if lines.last?.0 == s.speaker { lines[lines.count - 1].1 += " " + text(s) } else { lines.append((s.speaker, text(s))) }
        }
        return lines.map { "\($0.0): \($0.1)" }.joined(separator: "\n")
    }
}
