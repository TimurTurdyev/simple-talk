import Foundation
import TalkCore

/// Откуда отпечаток: через разные каналы один голос звучит по-разному, и сравнение через канал слабее.
public enum VoiceKind: String, Codable, Sendable {
    /// Микрофон рядом: диктофон, встреча в комнате, голосовое.
    case mic
    /// Телефонный звонок.
    case call
    /// Собеседник в онлайн-созвоне: звук системы из Телемоста, Zoom, браузера.
    case online
}

/// Знакомые голоса: имя -> отпечатки из записей, где человека назвали. Пополняется, когда голос переименовывают.
public final class VoiceBook: Sendable {
    public struct Person: Codable, Sendable, Identifiable {
        public var name: String
        public var prints: [[Float]]
        /// Отпечатки из телефонных звонков: звук звонка другой, поэтому они не вытесняют записанные микрофоном.
        public var calls: [[Float]]?
        public var online: [[Float]]?
        public var id: String { name }
        public var count: Int { prints.count + (calls?.count ?? 0) + (online?.count ?? 0) }
    }

    /// Сколько отпечатков держать на человека: свежие лучше отражают микрофон и манеру.
    static let keep = 12

    private let file: URL
    private let people: Shared<[Person]>

    public init(file: URL = Paths.data.appendingPathComponent("voices.json")) {
        self.file = file
        let loaded = (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([Person].self, from: $0) } ?? []
        people = Shared(Self.merged(loaded))
    }

    /// Один человек под разным регистром ("я" и "Я", назвали голос руками) - одна запись книги.
    static func merged(_ list: [Person]) -> [Person] {
        var out: [Person] = []
        for p in list {
            guard let i = out.firstIndex(where: { same($0.name, p.name) }) else {
                out.append(p)
                continue
            }
            out[i].prints = Array((out[i].prints + p.prints).suffix(keep))
            if let c = p.calls { out[i].calls = Array(((out[i].calls ?? []) + c).suffix(keep / 2)) }
            if let o = p.online { out[i].online = Array(((out[i].online ?? []) + o).suffix(keep / 2)) }
        }
        return out
    }

    static func same(_ a: String, _ b: String) -> Bool {
        a.trimmingCharacters(in: .whitespaces).compare(b.trimmingCharacters(in: .whitespaces), options: .caseInsensitive) == .orderedSame
    }

    public var all: [Person] { people.value }

    public var book: [String: [[Float]]] {
        Dictionary(people.value.map { ($0.name, $0.prints + ($0.calls ?? []) + ($0.online ?? [])) }, uniquingKeysWith: +)
    }

    /// Отпечатки людей с каналом каждого.
    public var kinds: [String: [(kind: VoiceKind, print: [Float])]] {
        Dictionary(people.value.map { p in
            (p.name, p.prints.map { (VoiceKind.mic, $0) } + (p.calls ?? []).map { (.call, $0) } + (p.online ?? []).map { (.online, $0) })
        }, uniquingKeysWith: +)
    }

    public func learn(_ name: String, _ print: [Float], call: Bool = false) {
        learn(name, print, kind: call ? .call : .mic)
    }

    public func learn(_ name: String, _ print: [Float], kind: VoiceKind) {
        guard !print.isEmpty else { return }
        people.withLock { all in
            let i = all.firstIndex(where: { Self.same($0.name, name) }) ?? {
                all.append(Person(name: name, prints: []))
                return all.count - 1
            }()
            switch kind {
            case .mic: all[i].prints = Array((all[i].prints + [print]).suffix(Self.keep))
            case .call: all[i].calls = Array(((all[i].calls ?? []) + [print]).suffix(Self.keep / 2))
            case .online: all[i].online = Array(((all[i].online ?? []) + [print]).suffix(Self.keep / 2))
            }
        }
        save()
    }

    /// Пустая книга: перед пересчётом отпечатков другой моделью, старые с новыми несравнимы.
    public func reset() {
        people.value = []
        save()
    }

    /// Голоса человека под новым именем; если такое имя уже есть, отпечатки соединяются.
    public func rename(_ old: String, to new: String) {
        people.withLock { all in
            guard let i = all.firstIndex(where: { Self.same($0.name, old) }) else { return }
            var p = all.remove(at: i)
            p.name = new
            all = Self.merged(all + [p])
        }
        save()
    }

    /// Убирает у человека отпечаток одной записи: голос подписали не тем именем и исправили.
    public func unlearn(_ name: String, _ print: [Float]) {
        let drop = { (list: [[Float]]) in list.filter { Voices.similarity($0, print) < 0.999 } }
        people.withLock { all in
            guard let i = all.firstIndex(where: { Self.same($0.name, name) }) else { return }
            all[i].prints = drop(all[i].prints)
            all[i].calls = all[i].calls.map(drop)
            all[i].online = all[i].online.map(drop)
            if all[i].count == 0 { all.remove(at: i) }
        }
        save()
    }

    public func forget(_ name: String) {
        people.withLock { $0.removeAll { Self.same($0.name, name) } }
        save()
    }

    private func save() {
        try? JSONEncoder().encode(people.value).save(to: file)
    }
}
