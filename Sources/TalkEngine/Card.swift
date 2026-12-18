#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import TalkCore

/// Карточка записи: всё, что нужно спискам, людям, календарю, обещаниям и обзору, без текста разговора.
/// Текст живёт в полной записи на диске и читается, только когда запись открывают или выгружают.
public struct RecordCard: Codable, Sendable, Equatable, Identifiable {
    /// Сколько говорил голос: метка с правками, без имени - имя подставляется при показе.
    public struct Talk: Codable, Sendable, Equatable {
        public var speaker: String
        public var seconds: Double
    }

    public var id: String
    public var title: String
    public var files: [String]
    public var meta: Meta?
    public var created: Date
    public var recorded: Date
    public var settings: Settings
    public var status: Status
    public var queuedAt: Date?
    public var error: String?
    public var names: [String: String]
    public var recognized: [String]
    /// Отпечатки голосов байтами: числами в каталоге они читались бы в разы дольше всей остальной карточки.
    private var prints: [String: Data]
    public var voiceprints: [String: [Float]] {
        prints.mapValues { d in d.withUnsafeBytes { Array($0.bindMemory(to: Float.self)) } }
    }
    public var promises: [Promise]?
    public var notes: [Note]
    /// Участники, добавленные руками; nil у карточек, собранных до этого поля.
    public var people: [String]?
    public var trashed: Date?
    public var topic: String?
    /// Голос заметки, а не разговор: id задачи.
    public var task: String?
    /// Голосовое из переписки.
    public var chat: ChatRef?
    public var guesses: [String: Guess]?
    public var notThem: [String: [String]]?
    public var marks: [Mark]
    public var duration: Double?
    public var models: [String]
    public var summary: String
    /// Голоса в порядке, в каком заговорили.
    public var talk: [Talk]
    /// Первая фраза в несколько слов: по ней узнают запись без названия.
    public var firstPhrase: String?
    public var words: Int
    /// Статистика речи с точки зрения каждого голоса: какой из них "я", решается при показе.
    public var speech: [String: SpeechStats]
    /// Хэш текста с правками и именами: по нему помощник видит, что индекс устарел.
    public var textHash: String

    public var done: Bool { status == .done }

    public init(_ r: Record) {
        id = r.id
        title = r.title
        files = r.files
        meta = r.meta
        created = r.created
        recorded = r.recorded
        settings = r.settings
        status = r.status
        queuedAt = r.queuedAt
        error = r.error
        names = r.names
        recognized = r.recognized
        prints = r.voiceprints.mapValues { v in v.withUnsafeBufferPointer { Data(buffer: $0) } }
        promises = r.promises
        people = r.people.filter { !$0.deleted }.map(\.name)
        trashed = r.trashed
        topic = r.topic
        task = r.task
        chat = r.chat
        guesses = r.guesses.isEmpty ? nil : r.guesses
        notThem = r.notThem.isEmpty ? nil : r.notThem
        notes = r.notes
        marks = r.marks
        duration = r.result?.duration
        models = r.result?.models ?? []
        summary = Voices.named(r.result?.summary ?? "", r.names)
        let edited = r.edited
        var sum: [String: Double] = [:]
        var order: [String] = []
        var words = 0
        for s in edited where !s.text.trimmingCharacters(in: .whitespaces).isEmpty {
            if sum[s.speaker] == nil { order.append(s.speaker) }
            sum[s.speaker, default: 0] += max(0, s.end - s.start)
            words += s.text.split(separator: " ").count
        }
        talk = order.map { Talk(speaker: $0, seconds: sum[$0]!) }
        self.words = words
        firstPhrase = edited.lazy.map(\.text).first { $0.split(separator: " ").count >= 3 }
        var speech: [String: SpeechStats] = [:]
        for label in order where !label.isEmpty {
            if let st = SpeechStats.of(edited, isMe: { $0 == label }) { speech[label] = st }
        }
        self.speech = speech
        textHash = r.textHash
    }

    /// Файлы записи, которых нет на старом месте.
    public var missing: [String] {
        files.filter { !FileManager.default.fileExists(atPath: $0) }
    }
}

extension Record {
    /// Куски с правками текста и говорящих, но с метками голосов вместо имён.
    var edited: [Seg] {
        var segs = result?.segments ?? []
        for i in segs.indices {
            guard let e = edits[String(i)] else { continue }
            if let t = e.text { segs[i].text = t }
            if let sp = e.speaker { segs[i].speaker = sp }
        }
        return segs
    }

    public var textHash: String {
        let text = view.segments.map { $0.speaker + "\u{1}" + $0.text }.joined(separator: "\u{2}")
        return SHA256.hash(data: Data(text.utf8)).prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    /// Что попадает в полнотекстовый поиск.
    struct SearchText {
        var title: String
        var people: String
        var body: String
        /// Основы всех слов: по ним находится любая форма слова.
        var roots: String
    }

    var searchText: SearchText {
        let v = view
        var body = v.segments.map(\.text).joined(separator: "\n")
        if !v.summary.isEmpty { body = v.summary + "\n" + body }
        if !notes.isEmpty { body += "\n" + notes.map(\.text).joined(separator: "\n") }
        let people = Self.fold((Array(names.values) + [meta?.number ?? ""]).joined(separator: " "))
        return SearchText(title: Self.fold(title), people: people, body: Self.fold(body),
                          roots: Stemmer.roots(title + " " + people + " " + body))
    }

    /// Поиск не различает ё и е: у SQLite это разные буквы.
    static func fold(_ s: String) -> String {
        s.replacingOccurrences(of: "ё", with: "е").replacingOccurrences(of: "Ё", with: "Е")
    }
}
