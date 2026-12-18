import Foundation

/// Сообщение переписки из мессенджера: текст, вложение и, у голосового, запись с его расшифровкой.
public struct ChatMessage: Codable, Sendable, Equatable {
    public enum Media: String, Codable, Sendable {
        case voice, round, photo, video, audio, file, sticker, animation, poll, contact, location
    }

    public var id: Int
    public var date: Date
    /// Отправитель: постоянный id мессенджера ("user805399123"), имя может меняться.
    public var from: String
    /// Имя отправителя, как его показывает мессенджер.
    public var name: String
    public var text: String
    public var media: Media?
    /// Полный путь к вложению; nil - файл не выгружен.
    public var file: String?
    public var duration: Double?
    public var reply: Int?
    public var forwarded: String?
    /// Запись голосового.
    public var record: String?

    public init(id: Int, date: Date, from: String, name: String, text: String, media: Media? = nil, file: String? = nil,
                duration: Double? = nil, reply: Int? = nil, forwarded: String? = nil, record: String? = nil) {
        self.id = id
        self.date = date
        self.from = from
        self.name = name
        self.text = text
        self.media = media
        self.file = file
        self.duration = duration
        self.reply = reply
        self.forwarded = forwarded
        self.record = record
    }

    /// Голосовое или кружок: их слушают и расшифровывают.
    public var isVoice: Bool { media == .voice || media == .round }
}

/// Переписка одного чата, склеенная из всех его выгрузок.
public struct ChatLog: Codable, Sendable, Equatable {
    /// "tg-<id чата>": годится в имя файла.
    public var key: String
    public var name: String
    /// Вид чата по выгрузке: personal_chat, private_group, private_supergroup, saved_messages...
    public var kind: String
    /// Собеседник личного чата: его id отправителя.
    public var peer: String?
    /// По возрастанию id.
    public var messages: [ChatMessage]

    public init(key: String, name: String, kind: String, peer: String? = nil, messages: [ChatMessage] = []) {
        self.key = key
        self.name = name
        self.kind = kind
        self.peer = peer
        self.messages = messages
    }

    public var isPersonal: Bool { kind == "personal_chat" }

    /// Другая выгрузка того же чата поверх этой: сообщения по id, свежая перекрывает правку текста,
    /// запись голосового и файл, которого в свежей выгрузке нет, остаются.
    public func merged(with new: ChatLog) -> ChatLog {
        var byID = Dictionary(messages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for m in new.messages {
            var m = m
            if let old = byID[m.id] {
                m.record = m.record ?? old.record
                m.file = m.file ?? old.file
            }
            byID[m.id] = m
        }
        return ChatLog(key: key, name: new.name.isEmpty ? name : new.name, kind: new.kind, peer: new.peer ?? peer,
                       messages: byID.values.sorted { $0.id < $1.id })
    }
}

/// Выгрузка Telegram Desktop в JSON: один чат или весь аккаунт.
public enum TelegramExport {
    public struct Parsed: Sendable {
        public var chats: [ChatLog]
        /// Свой id отправителя, если выгружен весь аккаунт.
        public var me: String?
    }

    public enum ParseError: Error {
        case notExport
    }

    /// folder - папка выгрузки: пути вложений в ней относительные.
    public static func parse(_ data: Data, folder: URL) throws -> Parsed {
        guard let root = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw ParseError.notExport }
        let me = ((root["personal_information"] as? [String: Any])?["user_id"] as? NSNumber).map { "user\($0.int64Value)" }
        if let list = (root["chats"] as? [String: Any])?["list"] as? [[String: Any]] {
            return Parsed(chats: list.compactMap { chat($0, folder: folder) }, me: me)
        }
        guard let one = chat(root, folder: folder) else { throw ParseError.notExport }
        return Parsed(chats: [one], me: me)
    }

    static func chat(_ o: [String: Any], folder: URL) -> ChatLog? {
        guard let id = o["id"] as? NSNumber, let list = o["messages"] as? [[String: Any]] else { return nil }
        let kind = o["type"] as? String ?? ""
        let messages = list.compactMap { message($0, folder: folder) }.sorted { $0.id < $1.id }
        return ChatLog(key: "tg-\(id.int64Value)", name: o["name"] as? String ?? "", kind: kind,
                       peer: kind == "personal_chat" ? "user\(id.int64Value)" : nil, messages: messages)
    }

    static func message(_ o: [String: Any], folder: URL) -> ChatMessage? {
        guard o["type"] as? String == "message", let id = (o["id"] as? NSNumber)?.intValue else { return nil }
        let date = (o["date_unixtime"] as? String).flatMap(Double.init).map { Date(timeIntervalSince1970: $0) }
            ?? (o["date"] as? String).flatMap(localDate) ?? .distantPast
        var media: ChatMessage.Media?
        var path = o["file"] as? String
        switch o["media_type"] as? String {
        case "voice_message": media = .voice
        case "video_message": media = .round
        case "video_file": media = .video
        case "audio_file": media = .audio
        case "sticker": media = .sticker
        case "animation": media = .animation
        default:
            if let p = o["photo"] as? String {
                media = .photo
                path = p
            } else if path != nil {
                media = .file
            } else if o["poll"] != nil {
                media = .poll
            } else if o["contact_information"] != nil {
                media = .contact
            } else if o["location_information"] != nil {
                media = .location
            }
        }
        // Не выгруженный файл Telegram помечает текстом в скобках вместо пути.
        let file = path.flatMap { $0.hasPrefix("(") ? nil : folder.appendingPathComponent($0).standardizedFileURL.path }
        var text = plain(o["text"])
        if media == .poll, let q = (o["poll"] as? [String: Any])?["question"] as? String { text = q }
        if media == .sticker, text.isEmpty, let e = o["sticker_emoji"] as? String { text = e }
        return ChatMessage(id: id, date: date, from: o["from_id"] as? String ?? "", name: o["from"] as? String ?? "Удалённый аккаунт",
                           text: text, media: media, file: file, duration: (o["duration_seconds"] as? NSNumber)?.doubleValue,
                           reply: (o["reply_to_message_id"] as? NSNumber)?.intValue, forwarded: o["forwarded_from"] as? String)
    }

    /// Текст строкой или куски: строки и {"type": "bold", "text": "..."}.
    static func plain(_ v: Any?) -> String {
        if let s = v as? String { return s }
        guard let parts = v as? [Any] else { return "" }
        return parts.map { p in (p as? String) ?? ((p as? [String: Any])?["text"] as? String) ?? "" }.joined()
    }

    /// "2025-12-03T15:30:01" без пояса: Telegram пишет местное время.
    static func localDate(_ s: String) -> Date? {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        return f.date(from: s)
    }
}

/// Переписка текстом для агента: по дням, голосовые - расшифровкой, вложения - путями.
public enum ChatText {
    /// names - id отправителя -> имя человека; voice - id записи -> текст расшифровки, nil - ещё не готов;
    /// path - как показать путь к вложению (относительно выгрузки или папки агента), nil - без пути;
    /// only - только сообщения одной выгрузки; gaps - id сообщений, перед которыми мог быть пропуск между выгрузками.
    public static func render(_ log: ChatLog, names: [String: String], voice: (String) -> String?,
                              path: (ChatMessage) -> String? = { $0.file }, only: Set<Int>? = nil, gaps: Set<Int> = [],
                              updated: Date) -> String {
        var out = "# \(log.name)\n\nПереписка Telegram, голосовые расшифрованы на этом Маке. Обновлено \(Format.dateTime(updated)).\n"
        let byID = Dictionary(log.messages.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        let who = { (m: ChatMessage) in names[m.from].flatMap { $0.isEmpty ? nil : $0 } ?? m.name }
        var day = ""
        var previous: ChatMessage?
        for m in log.messages where only?.contains(m.id) ?? true {
            if gaps.contains(m.id), let p = previous {
                out += "\n> Возможен пропуск: между \(Format.dateTime(p.date)) и \(Format.dateTime(m.date)) нет ни одной выгрузки. "
                    + "Если в это время писали, этих сообщений здесь нет.\n"
            }
            previous = m
            let d = Format.date(m.date)
            if d != day {
                day = d
                out += "\n## \(d), \(weekday(m.date))\n"
            }
            var notes: [String] = []
            if let r = m.reply {
                notes.append(byID[r].map { "ответ на \(Format.date($0.date).prefix(5)) \(Format.time($0.date)) \(who($0)): \"\(snippet($0, voice))\"" }
                    ?? "ответ на сообщение вне выгрузки, id \(r)")
            }
            if let f = m.forwarded { notes.append("переслано от \(f)") }
            var text = m.text.trimmingCharacters(in: .whitespacesAndNewlines)
            if let media = m.media {
                notes.append(attachment(media, m, path(m)))
                if m.isVoice {
                    let heard = m.record.flatMap(voice)?.trimmingCharacters(in: .whitespacesAndNewlines)
                    if let heard, !heard.isEmpty {
                        text = text.isEmpty ? heard : text + "\n" + heard
                    } else if m.file != nil {
                        notes.append("ещё расшифровывается")
                    }
                }
            }
            let head = "**\(Format.time(m.date)) \(who(m))**" + (notes.isEmpty ? "" : " (\(notes.joined(separator: ", ")))")
            out += "\n" + head + (text.isEmpty ? "" : ": " + text) + "\n"
        }
        return out
    }

    /// Начало сообщения для ссылки на него в ответе: первая строка, до 60 знаков.
    static func snippet(_ m: ChatMessage, _ voice: (String) -> String?) -> String {
        let t = m.text.isEmpty ? (m.record.flatMap(voice) ?? m.media.map { attachment($0, m, nil) } ?? "") : m.text
        let line = String(t.split(separator: "\n").first ?? "").trimmingCharacters(in: .whitespaces)
        return line.count > 60 ? String(line.prefix(60)).trimmingCharacters(in: .whitespaces) + "..." : line
    }

    /// Где между выгрузками нет ни одной: id первого сообщения после такого места. Выгрузка задана первым
    /// и последним id; id в чате растут со временем, поэтому выгрузки, которые не перекрываются, оставляют щель.
    public static func gaps(_ spans: [(first: Int, last: Int)]) -> Set<Int> {
        var out = Set<Int>()
        var reach: Int?
        for s in spans.sorted(by: { $0.first < $1.first }) {
            if let r = reach, s.first > r { out.insert(s.first) }
            reach = max(reach ?? s.last, s.last)
        }
        return out
    }

    /// Сомнительные места расшифровки в тексте: "Латини-сайт [? лендинг-сайт]". unsure - "взятое / другое",
    /// как их отдаёт склейка двух моделей; второе пустое - другая модель не услышала там ничего.
    public static func doubts(_ text: String, _ unsure: [String]) -> String {
        var words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        var from = 0
        for u in unsure {
            let parts = u.components(separatedBy: " / ")
            let taken = (parts.first ?? "").split(separator: " ").map { Vote.norm(String($0)) }
            let other = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespaces) : ""
            guard !taken.isEmpty, words.count >= taken.count, from <= words.count - taken.count else { continue }
            guard let i = (from...(words.count - taken.count)).first(where: { i in
                (0..<taken.count).allSatisfy { Vote.norm(words[i + $0]) == taken[$0] }
            }) else { continue }
            let last = i + taken.count - 1
            let word = words[last]
            let tail = word.reversed().prefix { ".,!?;:".contains($0) }.count
            words[last] = String(word.dropLast(tail)) + (other.isEmpty ? " [?]" : " [? \(other)]") + String(word.suffix(tail))
            from = last + 1
        }
        return words.joined(separator: " ")
    }

    static func attachment(_ media: ChatMessage.Media, _ m: ChatMessage, _ path: String?) -> String {
        let len = m.duration.map { " " + Format.clock($0) } ?? ""
        let missing = ", файл не выгружен"
        let at = m.file == nil ? missing : path.map { ", " + $0 } ?? ""
        switch media {
        case .voice: return "голосовое" + len + at
        case .round: return "кружок" + len + at
        case .poll: return "опрос"
        case .contact: return "контакт"
        case .location: return "место"
        case .sticker: return "стикер"
        default:
            let word = ["photo": "фото", "video": "видео", "audio": "аудио", "animation": "гифка", "file": "файл"][media.rawValue] ?? "файл"
            return word + (m.file == nil ? missing : path.map { " " + $0 } ?? "")
        }
    }

    static func weekday(_ d: Date) -> String {
        ["воскресенье", "понедельник", "вторник", "среда", "четверг", "пятница", "суббота"][Calendar.current.component(.weekday, from: d) - 1]
    }
}
