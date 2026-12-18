import Foundation
#if canImport(SQLite3)
import SQLite3
#else
import CSQLite
#endif
import TalkCore

/// Каталог записей в SQLite рядом с JSON-файлами: карточки для списков и полнотекстовый поиск.
/// Источник правды - JSON записей; каталог производный, его можно удалить, и он соберётся заново.
final class Catalog {
    private var db: OpaquePointer?
    static let schema = 3

    init(file: URL) throws {
        guard sqlite3_open_v2(file.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOMUTEX, nil) == SQLITE_OK else {
            throw CatalogError(message: String(cString: sqlite3_errmsg(db)))
        }
        try exec("PRAGMA journal_mode=WAL; PRAGMA synchronous=NORMAL")
        if try version() != Self.schema {
            try exec("""
                DROP TABLE IF EXISTS cards; DROP TABLE IF EXISTS search;
                CREATE TABLE cards(n INTEGER PRIMARY KEY, id TEXT NOT NULL UNIQUE, stamp TEXT NOT NULL, card BLOB NOT NULL);
                CREATE VIRTUAL TABLE search USING fts5(title, people, body, roots,
                    tokenize='unicode61 remove_diacritics 2', content='', contentless_delete=1);
                PRAGMA user_version=\(Self.schema)
                """)
        }
    }

    deinit {
        sqlite3_close_v2(db)
    }

    /// Все карточки с отметкой версии файла, из которой они собраны.
    func all() throws -> [(stamp: String, card: RecordCard)] {
        var out: [(String, RecordCard)] = []
        let dec = PropertyListDecoder()
        try query("SELECT stamp, card FROM cards") { st in
            let stamp = String(cString: sqlite3_column_text(st, 0))
            let blob = Data(bytes: sqlite3_column_blob(st, 1), count: Int(sqlite3_column_bytes(st, 1)))
            // Карточку старого вида проще собрать заново из файла, чем чинить.
            if let card = try? dec.decode(RecordCard.self, from: blob) { out.append((stamp, card)) }
        }
        return out
    }

    private var inBatch = false

    /// Много записей одной транзакцией: при первой сборке каталога это в разы быстрее, чем по одной.
    func batch(_ body: () throws -> Void) throws {
        try exec("BEGIN")
        inBatch = true
        defer { inBatch = false }
        do {
            try body()
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    func put(_ card: RecordCard, stamp: String, text: Record.SearchText) throws {
        let enc = PropertyListEncoder()
        enc.outputFormat = .binary
        let blob = try enc.encode(card)
        if inBatch { return try write(card, blob, stamp, text) }
        try exec("BEGIN")
        do {
            try write(card, blob, stamp, text)
            try exec("COMMIT")
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }

    private func write(_ card: RecordCard, _ blob: Data, _ stamp: String, _ text: Record.SearchText) throws {
        do {
            // Строка поиска без своего текста (contentless): связана с карточкой только номером n.
            try run("INSERT INTO cards(id, stamp, card) VALUES(?, ?, ?) ON CONFLICT(id) DO UPDATE SET stamp = excluded.stamp, card = excluded.card",
                    [.text(card.id), .text(stamp), .blob(blob)])
            let n = try number(card.id)
            try run("DELETE FROM search WHERE rowid = ?", [.int(n)])
            try run("INSERT INTO search(rowid, title, people, body, roots) VALUES(?, ?, ?, ?, ?)",
                    [.int(n), .text(text.title), .text(text.people), .text(text.body), .text(text.roots)])
        }
    }

    func remove(_ id: String) throws {
        if let n = try? number(id) { try run("DELETE FROM search WHERE rowid = ?", [.int(n)]) }
        try run("DELETE FROM cards WHERE id = ?", [.text(id)])
    }

    private func number(_ id: String) throws -> Int64 {
        var n: Int64?
        try query("SELECT n FROM cards WHERE id = ?", [.text(id)]) { n = sqlite3_column_int64($0, 0) }
        guard let n else { throw CatalogError(message: "нет карточки \(id)") }
        return n
    }

    /// Записи, где есть все слова запроса в любой форме ("склады" найдёт "складе"); последнее слово ещё и по
    /// началу, пока его дописывают ("скла" найдёт "складскую").
    func search(_ text: String) throws -> Set<String> {
        let words = Stemmer.words(text)
        guard let last = words.last else { return [] }
        let terms = words.dropLast().map { "roots : \"\(Stemmer.russian($0))\"" }
            + ["(roots : \"\(Stemmer.russian(last))\" OR \"\(last)\"*)"]
        let match = terms.joined(separator: " AND ")
        var out = Set<String>()
        try query("SELECT c.id FROM search JOIN cards c ON c.n = search.rowid WHERE search MATCH ?", [.text(match)]) { st in
            out.insert(String(cString: sqlite3_column_text(st, 0)))
        }
        return out
    }

    /// Слово из каталога вместо опечатки: ближайшее по правке в одну букву (до пяти букв) или в две, при равенстве -
    /// встречающееся в большем числе записей. nil - слово и так есть или похожего нет.
    func correction(_ word: String) throws -> String? {
        // Каталог хранит слова без надстрочных знаков (remove_diacritics): й - как и, ё - как е.
        let word = word.lowercased().replacingOccurrences(of: "й", with: "и").replacingOccurrences(of: "ё", with: "е")
        let w = Array(word)
        guard w.count >= 3 else { return nil }
        let limit = w.count <= 5 ? 1 : 2
        // Слова из названий, имён и текста; основы (roots) - не слова, их не предлагаем.
        try exec("CREATE VIRTUAL TABLE IF NOT EXISTS temp.vocab USING fts5vocab(main, search, col)")
        var best: (term: String, distance: Int, docs: Int)?
        var exact = false
        try query("SELECT term, sum(doc) FROM temp.vocab WHERE col IN ('title', 'people', 'body') AND length(term) BETWEEN ? AND ? GROUP BY term",
                  [.int(Int64(w.count - limit)), .int(Int64(w.count + limit))]) { st in
            let term = String(cString: sqlite3_column_text(st, 0))
            let docs = Int(sqlite3_column_int64(st, 1))
            if term == word { exact = true }
            guard let d = Self.distance(w, Array(term), limit: limit), d > 0 else { return }
            if best.map({ d < $0.distance || d == $0.distance && docs > $0.docs }) ?? true { best = (term, d, docs) }
        }
        return exact ? nil : best?.term
    }

    /// Правок до совпадения: вставка, удаление, замена или перестановка соседних букв; nil - больше limit.
    static func distance(_ a: [Character], _ b: [Character], limit: Int) -> Int? {
        guard abs(a.count - b.count) <= limit else { return nil }
        if a.isEmpty || b.isEmpty { return max(a.count, b.count) }
        var prev2 = [Int](repeating: 0, count: b.count + 1)
        var prev = Array(0...b.count)
        for i in 1...a.count {
            var cur = [Int](repeating: 0, count: b.count + 1)
            cur[0] = i
            var rowMin = cur[0]
            for j in 1...b.count {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + cost)
                if i > 1, j > 1, a[i - 1] == b[j - 2], a[i - 2] == b[j - 1] { cur[j] = min(cur[j], prev2[j - 2] + 1) }
                rowMin = min(rowMin, cur[j])
            }
            if rowMin > limit { return nil }
            prev2 = prev
            prev = cur
        }
        return prev[b.count] <= limit ? prev[b.count] : nil
    }

    // MARK: SQLite

    enum Value {
        case text(String)
        case int(Int64)
        case blob(Data)
    }

    private func version() throws -> Int {
        var v = 0
        try query("PRAGMA user_version") { v = Int(sqlite3_column_int($0, 0)) }
        return v
    }

    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw error() }
    }

    private func run(_ sql: String, _ args: [Value]) throws {
        try query(sql, args) { _ in }
    }

    private func query(_ sql: String, _ args: [Value] = [], row: (OpaquePointer) throws -> Void) throws {
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK, let st else { throw error() }
        defer { sqlite3_finalize(st) }
        // SQLite должен скопировать строку и данные: Swift отдаёт их только на время вызова.
        let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
        for (i, a) in args.enumerated() {
            switch a {
            case .text(let s): sqlite3_bind_text(st, Int32(i + 1), s, -1, transient)
            case .int(let n): sqlite3_bind_int64(st, Int32(i + 1), n)
            case .blob(let d): _ = d.withUnsafeBytes { sqlite3_bind_blob(st, Int32(i + 1), $0.baseAddress, Int32(d.count), transient) }
            }
        }
        while true {
            switch sqlite3_step(st) {
            case SQLITE_ROW: try row(st)
            case SQLITE_DONE: return
            default: throw error()
            }
        }
    }

    private func error() -> CatalogError {
        CatalogError(message: String(cString: sqlite3_errmsg(db)))
    }
}

struct CatalogError: LocalizedError {
    var message: String
    var errorDescription: String? { "каталог записей: \(message)" }
}
