import Foundation
import TalkCore

/// Описание записи с телефона: имя из книги контактов, название, отметки. Приходит отдельно от файла
/// и может прийти раньше, чем запись заведена, поэтому лежит рядом с файлом скрытым ".<имя>.meta.json".
public struct PhoneMeta: Codable, Sendable, Equatable {
    public struct Mark: Codable, Sendable, Equatable {
        public var at_ms: Int
        public var note: String?
    }

    /// Флажок или заметка с телефона. Удалённая приходит с deleted, а не пропадает: иначе Мак вернул бы её обратно.
    public struct Note: Codable, Sendable, Equatable {
        public var id: String
        public var at_ms: Int?
        public var text: String?
        public var kind: String
        public var created_ms: Int?
        public var updated_ms: Int?
        public var deleted: Bool?

        var changed: Date? { (updated_ms ?? created_ms).map { Date(timeIntervalSince1970: Double($0) / 1000) } }
    }

    public var contact: String?
    public var title: String?
    /// Сколько звонков в записи: больше одного - на стороне собеседника несколько людей.
    public var parties: Int?
    /// Старый формат, до notes: только флажки и заметки к моменту, без id.
    public var marks: [Mark]?
    public var notes: [Note]?
    public var updated_ms: Int?
    /// Запись - голос своей задачи с этим id, а не разговор.
    public var task: String?

    /// Сводит заметки записи с присланными телефоном: удалённое остаётся удалённым, при правке с обеих сторон
    /// побеждает более поздняя, у новой правки сбрасывается дописанное помощником.
    public static func merge(_ local: [TalkCore.Note], deleted: [String], incoming: [Note]) -> (notes: [TalkCore.Note], deleted: [String]) {
        var notes = local, gone = deleted
        for n in incoming where n.kind == "note" {
            if n.deleted == true {
                notes.removeAll { $0.id == n.id }
                if !gone.contains(n.id) { gone.append(n.id) }
                continue
            }
            guard !gone.contains(n.id), let text = n.text?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { continue }
            let at = n.at_ms.map { Double($0) / 1000 }
            if let i = notes.firstIndex(where: { $0.id == n.id }) {
                guard let theirs = n.changed, theirs > notes[i].changed else { continue }
                if notes[i].text != text { notes[i].enhanced = nil }
                notes[i].text = text
                notes[i].at = at
                notes[i].updated = theirs
            } else {
                let created = n.created_ms.map { Date(timeIntervalSince1970: Double($0) / 1000) } ?? Date()
                notes.append(TalkCore.Note(id: n.id, at: at, text: text, created: created, updated: n.changed))
            }
        }
        return (notes, gone)
    }

    public static func file(for audio: URL) -> URL {
        audio.deletingLastPathComponent().appendingPathComponent("." + audio.lastPathComponent + ".meta.json")
    }

    public static func load(for audio: String) -> PhoneMeta? {
        (try? Data(contentsOf: file(for: URL(fileURLWithPath: audio)))).flatMap { try? JSONDecoder().decode(PhoneMeta.self, from: $0) }
    }
}

/// Что Мак знает о записи для карточки звонка на телефоне: выжимка, заметки с дописанным, обещания со сроками.
public struct PhoneCard: Codable, Sendable, Equatable {
    public struct Note: Codable, Sendable, Equatable {
        public var id: String
        public var at_ms: Int?
        public var text: String
        public var kind: String
        public var created_ms: Int
        public var updated_ms: Int
        public var enhanced: String?
    }

    public struct Promise: Codable, Sendable, Equatable {
        public var id: String
        /// "я" или имя голоса; метка вроде "голос 2", если голос не назван.
        public var who: String
        public var what: String
        public var due: String
        public var due_date: String?
        public var done: Bool
        public var at_ms: Int
        /// Когда меняли отметку "сделано"; nil - не меняли.
        public var updated_ms: Int?
        /// Кого ещё касается: "передам Паше", "уточню у Гены".
        public var about: String?
        /// Пункты списка: что купить, взять, привезти.
        public var items: [String]?
        /// Чьё дело: mine - моё, theirs - мне обещали, others - между другими.
        public var dir: String
        /// suggested, accepted или rejected.
        public var state: String
        /// Тема задачи, если её перенесли из темы записи; пока всегда nil.
        public var topic: String? = nil
        /// true - внимательная проверка сомневается, что это дело: показывать свёрнутым.
        public var doubt: Bool? = nil
        /// В более поздней записи темы сказано, что это сделано: предложить отметить; nil - нет или пользователь отказался.
        public var done_hint: DoneHint? = nil
        /// Фраза разговора, где это прозвучало: реплика рядом с at_ms с самыми общими словами; nil - не нашлась.
        public var quote: String? = nil
        public var quote_at_ms: Int? = nil
        public var quote_who: String? = nil
        /// Свой текст под делом, дописанный руками.
        public var body: String? = nil

        public struct DoneHint: Codable, Sendable, Equatable {
            public var record: String
            public var at_ms: Int
            public var quote: String
        }
    }

    public var status: String
    public var title: String
    public var contact: String?
    public var summary: String
    public var notes: [Note]
    public var promises: [Promise]
    /// id удалённых на Маке флажков и заметок: телефон прячет их у себя.
    public var deleted: [String]

    public init(_ r: Record, contact: String?, selfName: String) {
        let ms = { (d: Double) in Int((d * 1000).rounded()) }
        let msDate = { (d: Date) in Int((d.timeIntervalSince1970 * 1000).rounded()) }
        status = r.status.rawValue
        title = r.title
        self.contact = contact
        summary = Voices.named(r.result?.summary ?? "", r.names)
        notes = r.notes.map {
            Note(id: $0.id, at_ms: $0.at.map(ms), text: $0.text, kind: "note", created_ms: msDate($0.created),
                 updated_ms: msDate($0.changed), enhanced: $0.enhanced)
        } + r.marks.map {
            Note(id: $0.id ?? "mark-\(ms($0.at))", at_ms: ms($0.at), text: $0.note, kind: "mark", created_ms: msDate(r.recorded),
                 updated_ms: msDate(r.recorded), enhanced: nil)
        }
        deleted = r.deletedNotes
        let replies = (r.promises ?? []).isEmpty ? [] : Format.replies(r.view.segments)
        let speaker = { (label: String) in
            let name = Voices.speaker(label, r.names)
            return People.isSelf(name, selfName: selfName) ? "я" : name
        }
        promises = (r.promises ?? []).map { p in
            let who = speaker(p.who)
            // В звонке на двоих чужое обещание - мне; на встрече - между другими, а неподписанный голос может быть и пользователем.
            let unnamed = who.range(of: #"^голос \d+$"#, options: [.regularExpression, .caseInsensitive]) != nil
            let dir = who == "я" ? "mine" : r.meta?.isCall == true ? "theirs" : unnamed ? "unknown" : "others"
            var out = Promise(id: p.id, who: who, what: p.what.prefix(1).uppercased() + p.what.dropFirst(), due: p.due,
                              due_date: p.dueDate(said: r.recorded).map(TalkCore.Promise.dayFormat.string), done: p.done, at_ms: ms(p.at),
                              updated_ms: [p.doneChanged, p.stateChanged, p.dueChanged, p.whatChanged, p.bodyChanged].compactMap { $0 }.max().map(msDate),
                              about: p.about, items: p.items, dir: dir, state: p.state ?? "suggested", doubt: p.doubt == true ? true : nil,
                              done_hint: p.doneHint.flatMap { h in h.open && !p.done ? .init(record: h.record, at_ms: ms(h.at), quote: h.quote) : nil })
            out.body = p.body.flatMap { $0.isEmpty ? nil : $0 }
            if let q = Prompts.evidence(replies, for: p) {
                out.quote = q.text
                out.quote_at_ms = ms(q.at)
                out.quote_who = speaker(q.speaker)
            }
            return out
        }
    }
}

extension Engine {
    /// Запись, заведённая из файла папки приёма: по самому файлу или, для частей звонка, по началу и номеру.
    public func record(forInbox file: URL) -> Record? {
        let path = file.standardizedFileURL.path
        let meta = Meta(path: path)
        let dir = file.deletingLastPathComponent().standardizedFileURL.path
        let card = store.cards().first { r in
            r.files.contains(path) || (meta != nil && r.meta?.stamp == meta?.stamp && r.meta?.number == meta?.number
                && r.meta?.direction == meta?.direction && r.files.first.map { ($0 as NSString).deletingLastPathComponent } == dir)
        }
        return card.flatMap { try? store.get($0.id) }
    }

    /// Применяет описание с телефона к записи этого файла, если она уже есть. Своё, сделанное на Маке, важнее:
    /// имя номера не перетирается, название меняется, только если запись не переименовывали.
    /// Звонок с раздельными каналами: сторона собеседника - контакт, если на ней один человек.
    static func nameOtherSide(_ r: inout Record, contact: String?, parties: Int?) {
        let other = stereoSpeakers[1]
        guard let contact, !contact.isEmpty, (parties ?? 1) <= 1, r.names[other] == nil,
              r.result?.segments.contains(where: { $0.speaker == other }) == true else { return }
        r.names[other] = contact
    }

    public func applyPhoneMeta(for audio: String) {
        guard let meta = PhoneMeta.load(for: audio) else { return }
        let path = URL(fileURLWithPath: audio).standardizedFileURL.path
        guard let r = store.cards().first(where: { $0.files.first == path }) else { return }
        if let m = r.meta, m.isCall, case let number = m.number, let contact = meta.contact?.trimmingCharacters(in: .whitespaces), !contact.isEmpty,
           contacts.name(number) == nil {
            contacts.set(number, contact)
        }
        let defaultTitle = Call(files: r.files, meta: r.meta).title
        _ = try? update(r.id) { rec in
            // Метка могла прийти к уже разобранной записи: выписанное и выжимка заметке не нужны.
            // Голос к делу из разговора ("mac:<запись>:<дело>") - обычная запись.
            let task = meta.task.flatMap { $0.isEmpty || $0.hasPrefix("mac:") ? nil : $0 }
            if let task, rec.task != task {
                rec.task = task
                rec.promises = []
                rec.result?.summary = ""
            } else if task == nil, rec.task?.hasPrefix("mac:") == true {
                rec.task = nil
                rec.promises = nil
            }
            // У звонка мессенджера номера нет: собеседник - имя, которое прислал телефон.
            if let number = rec.meta?.number {
                Self.nameOtherSide(&rec, contact: number.isEmpty ? meta.contact?.trimmingCharacters(in: .whitespaces) : contacts.name(number), parties: meta.parties)
            }
            if let t = meta.title?.trimmingCharacters(in: .whitespaces), !t.isEmpty, rec.title == defaultTitle {
                rec.title = t
            }
            if let notes = meta.notes {
                // Флажок, который на Маке подписали, - уже пометка с тем же id: телефон узнает об этом из карточки.
                let signed = Set(rec.notes.map(\.id))
                rec.marks = notes.filter { $0.kind == "mark" && $0.deleted != true && !rec.deletedNotes.contains($0.id) && !signed.contains($0.id) }.compactMap { n in
                    n.at_ms.map { TalkCore.Mark(at: Double($0) / 1000, note: n.text ?? "", id: n.id) }
                }
                for n in notes where n.kind == "mark" && n.deleted == true && !rec.deletedNotes.contains(n.id) {
                    rec.deletedNotes.append(n.id)
                }
                (rec.notes, rec.deletedNotes) = PhoneMeta.merge(rec.notes, deleted: rec.deletedNotes, incoming: notes)
            } else if let marks = meta.marks {
                rec.marks = marks.map { TalkCore.Mark(at: Double($0.at_ms) / 1000, note: $0.note ?? "") }
            }
        }
    }
}

/// Своя задача в обмене с телефоном: GET /tasks?since, PUT /tasks/<id>. Запись и секунда разговора Мака не уходят.
public struct PhoneTask: Codable, Sendable, Equatable {
    public var id: String
    public var title: String
    public var body: String
    public var items: [Todo.Item]
    public var due_date: String?
    public var due_time: String?
    public var done: Bool
    public var deleted: Bool
    public var pinned: Bool
    public var topic: String?
    public var person: Todo.Person?
    public var created_ms: Int
    public var changed_ms: [String: Int]

    public init(_ t: Todo) {
        id = t.id
        title = t.title
        body = t.body
        items = t.items
        due_date = t.dueOn
        due_time = t.dueOn == nil ? nil : t.dueTime
        done = t.done
        deleted = t.deleted
        pinned = t.pinned
        topic = t.topic
        person = t.person
        created_ms = Engine.ms(t.created)
        changed_ms = t.changed
    }

    enum CodingKeys: String, CodingKey {
        case id, title, body, items, due_date, due_time, done, deleted, pinned, topic, person, created_ms, changed_ms
    }

    /// Нет поля - пустое значение: время правки у него всё равно нулевое, и слияние его не возьмёт.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        body = try c.decodeIfPresent(String.self, forKey: .body) ?? ""
        items = try c.decodeIfPresent([Todo.Item].self, forKey: .items) ?? []
        due_date = try c.decodeIfPresent(String.self, forKey: .due_date)
        due_time = try c.decodeIfPresent(String.self, forKey: .due_time)
        done = try c.decodeIfPresent(Bool.self, forKey: .done) ?? false
        deleted = try c.decodeIfPresent(Bool.self, forKey: .deleted) ?? false
        pinned = try c.decodeIfPresent(Bool.self, forKey: .pinned) ?? false
        topic = try c.decodeIfPresent(String.self, forKey: .topic)
        person = try c.decodeIfPresent(Todo.Person.self, forKey: .person)
        created_ms = try c.decodeIfPresent(Int.self, forKey: .created_ms) ?? 0
        changed_ms = try c.decodeIfPresent([String: Int].self, forKey: .changed_ms) ?? [:]
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(id, forKey: .id)
        try c.encode(title, forKey: .title)
        try c.encode(body, forKey: .body)
        try c.encode(items, forKey: .items)
        try c.encode(due_date, forKey: .due_date)
        try c.encode(due_time, forKey: .due_time)
        try c.encode(done, forKey: .done)
        try c.encode(deleted, forKey: .deleted)
        try c.encode(pinned, forKey: .pinned)
        try c.encode(topic, forKey: .topic)
        try c.encode(person, forKey: .person)
        try c.encode(created_ms, forKey: .created_ms)
        try c.encode(changed_ms, forKey: .changed_ms)
    }

    /// Задача Мака из присланной; поля не из списка Todo.Field в changed_ms не берутся.
    public var todo: Todo {
        var t = Todo(id: id, title: title, body: body, items: items, dueOn: due_date, dueTime: due_date == nil ? nil : due_time,
                     created: Date(timeIntervalSince1970: Double(created_ms) / 1000))
        t.done = done
        t.deleted = deleted
        t.pinned = pinned
        t.topic = topic
        t.person = person
        let known = Set(Todo.Field.allCases.map(\.rawValue))
        t.changed = changed_ms.filter { known.contains($0.key) }
        return t
    }
}
