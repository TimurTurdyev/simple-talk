import Foundation
import TalkCore

/// Индекс по смыслу: на каждую запись векторы отрывков, их время и основы слов.
/// В памяти векторы в int8 (на тысячах записей float занял бы сотни мегабайт), текст отрывков - только на диске:
/// <id>.vec - всё для поиска, <id>.json - отрывки с текстом, читаются для найденного.
struct MeaningIndex {
    struct Entry: Equatable {
        var hash: String
        var dims: Int
        var starts: [Double]
        var ends: [Double]
        /// Векторы подряд, по dims на отрывок; у каждого свой множитель и длина для косинуса.
        var values: [Int8]
        var scales: [Float]
        var norms: [Float]
        /// Основы слов отрывка (хэши), по возрастанию.
        var stems: [[UInt32]]

        var count: Int { starts.count }
    }

    struct Hit {
        var score: Float
        var id: String
        var index: Int
    }

    let dir: URL
    private(set) var entries: [String: Entry] = [:]

    /// Читает индекс; старые файлы, где векторы лежали числами в JSON, один раз переводятся в новый вид.
    init(dir: URL) {
        self.dir = dir
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil)) ?? []
        let vecs = Set(files.filter { $0.pathExtension == "vec" }.map { $0.deletingPathExtension().lastPathComponent })
        for url in files {
            let id = url.deletingPathExtension().lastPathComponent
            if url.pathExtension == "vec", let e = try? Self.read(Data(contentsOf: url)) {
                entries[id] = e
            } else if url.pathExtension == "json", !vecs.contains(id),
                      let old = try? JSONDecoder().decode(Legacy.self, from: Data(contentsOf: url)) {
                try? put(id, hash: old.hash, passages: old.passages, vectors: old.vectors)
            }
        }
    }

    private struct Legacy: Decodable {
        var hash: String
        var passages: [Passage]
        var vectors: [[Float]]
    }

    private struct Texts: Codable {
        var hash: String
        var passages: [Passage]
    }

    mutating func put(_ id: String, hash: String, passages: [Passage], vectors: [[Float]]) throws {
        let e = Self.entry(hash: hash, passages: passages, vectors: vectors)
        // Сначала векторы: если оборвётся между файлами, старый JSON ещё годен для перевода.
        try Self.write(e).save(to: dir.appendingPathComponent(id + ".vec"))
        try JSONEncoder().encode(Texts(hash: hash, passages: passages)).save(to: dir.appendingPathComponent(id + ".json"))
        entries[id] = e
    }

    mutating func remove(_ id: String) {
        entries[id] = nil
        for ext in ["json", "vec"] { try? FileManager.default.removeItem(at: dir.appendingPathComponent(id + "." + ext)) }
    }

    /// Отрывки записи с текстом.
    func passages(_ id: String) -> [Passage] {
        (try? JSONDecoder().decode(Texts.self, from: Data(contentsOf: dir.appendingPathComponent(id + ".json"))))?.passages ?? []
    }

    /// Сходство по смыслу плюс прибавка за слова вопроса, по всем отрывкам выбранных записей, лучшие сверху.
    func score(_ q: [Float], stems: [UInt32], only: Set<String>? = nil) -> [Hit] {
        let qn = q.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard qn > 0 else { return [] }
        var hits: [Hit] = []
        for (id, e) in entries where only?.contains(id) ?? true && e.dims == q.count {
            e.values.withUnsafeBufferPointer { v in
                for p in 0..<e.count {
                    var dot: Float = 0
                    let base = p * e.dims
                    for i in 0..<e.dims { dot += q[i] * Float(v[base + i]) }
                    let norm = e.norms[p]
                    var s = norm > 0 ? dot * e.scales[p] / (qn * norm) : 0
                    if !stems.isEmpty {
                        let have = e.stems[p]
                        s += 0.08 * Float(stems.filter { Self.contains(have, $0) }.count) / Float(stems.count)
                    }
                    hits.append(Hit(score: s, id: id, index: p))
                }
            }
        }
        return hits.sorted { $0.score > $1.score }
    }

    // MARK: вид на диске

    static func entry(hash: String, passages: [Passage], vectors: [[Float]]) -> Entry {
        let dims = vectors.first?.count ?? 0
        var e = Entry(hash: hash, dims: dims, starts: passages.map(\.start), ends: passages.map(\.end), values: [], scales: [], norms: [],
                      stems: passages.map { stemHashes($0.text) })
        e.values.reserveCapacity(dims * vectors.count)
        for v in vectors {
            let m = v.reduce(0) { max($0, abs($1)) }
            let scale = m > 0 ? m / 127 : 1
            var norm: Float = 0
            for x in v {
                let q = Int8(max(-127, min(127, (x / scale).rounded())))
                e.values.append(q)
                norm += Float(q) * Float(q)
            }
            e.scales.append(scale)
            e.norms.append(norm.squareRoot() * scale)
        }
        return e
    }

    static let magic: UInt32 = 0x5354_5631 // "STV1"

    static func write(_ e: Entry) -> Data {
        var d = Data()
        func put<T: FixedWidthInteger>(_ x: T) { withUnsafeBytes(of: x.littleEndian) { d.append(contentsOf: $0) } }
        func put(_ x: Float) { put(x.bitPattern) }
        func put(_ x: Double) { put(x.bitPattern) }
        put(magic)
        let h = Data(e.hash.utf8)
        put(UInt16(h.count))
        d.append(h)
        put(UInt32(e.dims))
        put(UInt32(e.count))
        for p in 0..<e.count {
            put(e.starts[p]); put(e.ends[p]); put(e.scales[p]); put(e.norms[p])
            put(UInt16(e.stems[p].count))
            for s in e.stems[p] { put(s) }
        }
        e.values.withUnsafeBufferPointer { d.append(UnsafeBufferPointer(start: UnsafeRawPointer($0.baseAddress!).assumingMemoryBound(to: UInt8.self), count: $0.count)) }
        return d
    }

    struct Broken: Error {}

    static func read(_ d: Data) throws -> Entry {
        var at = 0
        func take<T: FixedWidthInteger>(_: T.Type) throws -> T {
            let n = MemoryLayout<T>.size
            guard at + n <= d.count else { throw Broken() }
            var x: T = 0
            _ = withUnsafeMutableBytes(of: &x) { d.copyBytes(to: $0, from: (d.startIndex + at)..<(d.startIndex + at + n)) }
            at += n
            return T(littleEndian: x)
        }
        guard try take(UInt32.self) == magic else { throw Broken() }
        let hl = Int(try take(UInt16.self))
        guard at + hl <= d.count else { throw Broken() }
        let hash = String(decoding: d[(d.startIndex + at)..<(d.startIndex + at + hl)], as: UTF8.self)
        at += hl
        let dims = Int(try take(UInt32.self)), count = Int(try take(UInt32.self))
        var e = Entry(hash: hash, dims: dims, starts: [], ends: [], values: [], scales: [], norms: [], stems: [])
        for _ in 0..<count {
            e.starts.append(Double(bitPattern: try take(UInt64.self)))
            e.ends.append(Double(bitPattern: try take(UInt64.self)))
            e.scales.append(Float(bitPattern: try take(UInt32.self)))
            e.norms.append(Float(bitPattern: try take(UInt32.self)))
            let n = Int(try take(UInt16.self))
            var s: [UInt32] = []
            for _ in 0..<n { s.append(try take(UInt32.self)) }
            e.stems.append(s)
        }
        guard at + dims * count == d.count else { throw Broken() }
        e.values = d[(d.startIndex + at)...].map { Int8(bitPattern: $0) }
        return e
    }

    // MARK: основы слов

    /// Грубые основы: первые пять букв слов от четырёх букв; служебные слова отбрасываются.
    static func stems(_ text: String) -> [String] {
        let stop: Set<String> = ["что", "чтобы", "когда", "где", "кто", "как", "какой", "какая", "какие", "который", "этот", "этого",
                                 "было", "были", "будет", "решили", "сказал", "говорил", "обещал", "просил"]
        var seen = Set<String>()
        return text.lowercased().replacingOccurrences(of: "ё", with: "е")
            .split(whereSeparator: { !$0.isLetter && !$0.isNumber })
            .map(String.init)
            .filter { $0.count >= 4 && !stop.contains($0) }
            .map { String($0.prefix(5)) }
            .filter { seen.insert($0).inserted }
    }

    /// FNV-1a: хэш должен совпадать между запусками, а встроенный в Swift меняется.
    static func stemHashes(_ text: String) -> [UInt32] {
        stems(text).map { s in s.utf8.reduce(UInt32(2_166_136_261)) { ($0 ^ UInt32($1)) &* 16_777_619 } }.sorted()
    }

    private static func contains(_ sorted: [UInt32], _ x: UInt32) -> Bool {
        var lo = 0, hi = sorted.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if sorted[mid] < x { lo = mid + 1 } else { hi = mid }
        }
        return lo < sorted.count && sorted[lo] == x
    }
}
