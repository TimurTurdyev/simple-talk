import Foundation

/// Векторы смысла для поиска: multilingual-e5-small (ONNX), среднее по словам, длина вектора 1.
/// e5 ждёт приставку "query: " у вопроса и "passage: " у отрывка.
public final class Embedder: @unchecked Sendable {
    let session: Session
    let tokenizer: Unigram
    let maxTokens = 512

    /// model - model.onnx (tools/export/e5_onnx.py), tokenizer - tokenizer.json той же модели.
    public init(model: URL, tokenizer: URL) throws {
        session = try Session(model)
        self.tokenizer = try Unigram(file: tokenizer)
    }

    public func callAsFunction(_ text: String, query: Bool) throws -> [Float] {
        var ids = tokenizer.encode((query ? "query: " : "passage: ") + text)
        if ids.count > maxTokens - 2 { ids = Array(ids.prefix(maxTokens - 2)) }
        ids = [tokenizer.bos] + ids + [tokenizer.eos]
        let n = ids.count
        let out = try session.run([("input_ids", Tensor(ids.map(Int64.init), [1, n])),
                                   ("attention_mask", Tensor([Int64](repeating: 1, count: n), [1, n]))],
                                  outputs: ["last_hidden_state"])[0]
        let dim = out.shape[2]
        let h = out.floats
        var mean = [Double](repeating: 0, count: dim)
        for t in 0..<n {
            for d in 0..<dim { mean[d] += Double(h[t * dim + d]) }
        }
        let norm = max(mean.reduce(0) { $0 + $1 * $1 }.squareRoot(), 1e-12)
        return mean.map { Float($0 / norm) }
    }
}

/// Токенизатор Unigram (SentencePiece) по tokenizer.json для XLM-R: нормализация по таблице SentencePiece (nmt_nfkc),
/// слова по пробелам, лучший разбор слова по оценкам кусков.
public struct Unigram: Sendable {
    let ids: [String: Int]
    let scores: [Double]
    let unk: Int
    let unkScore: Double
    let maxPiece: Int
    public let bos = 0
    public let eos = 2
    let charsmap: CharsMap?

    public init(file: URL) throws {
        let json = try JSONSerialization.jsonObject(with: Data(contentsOf: file)) as? [String: Any] ?? [:]
        guard let model = json["model"] as? [String: Any], let vocab = model["vocab"] as? [[Any]] else {
            throw ORTError(message: "нет словаря в \(file.lastPathComponent)")
        }
        var ids: [String: Int] = [:], scores: [Double] = [], longest = 0
        ids.reserveCapacity(vocab.count)
        for (i, entry) in vocab.enumerated() {
            let piece = entry[0] as? String ?? ""
            ids[piece] = i
            scores.append((entry[1] as? NSNumber)?.doubleValue ?? 0)
            longest = max(longest, piece.utf8.count)
        }
        self.ids = ids
        self.scores = scores
        unk = model["unk_id"] as? Int ?? 0
        unkScore = (scores.min() ?? 0) - 10
        maxPiece = longest
        var map: CharsMap?
        if let norm = json["normalizer"] as? [String: Any] {
            let steps = norm["normalizers"] as? [[String: Any]] ?? [norm]
            if let pre = steps.first(where: { $0["type"] as? String == "Precompiled" })?["precompiled_charsmap"] as? String,
               let blob = Data(base64Encoded: pre) {
                map = CharsMap(blob)
            }
        }
        charsmap = map
    }

    func normalize(_ text: String) -> String {
        var out = ""
        for g in text {
            let s = String(g)
            if s.utf8.count < 6, let n = charsmap?.transform(s) {
                out += n
                continue
            }
            for u in s.unicodeScalars {
                let c = String(u)
                out += charsmap?.transform(c) ?? c
            }
        }
        return out
    }

    /// Номера кусков без служебных <s> и </s>. Слова - по пробелам, у каждого "▁" в начале, как у токенизатора
    /// XLM-R в transformers 5 (WhitespaceSplit и Metaspace): так считал воркер, и векторы в поиске сходятся.
    public func encode(_ text: String) -> [Int] {
        var words: [String] = []
        for w in normalize(text).split(whereSeparator: \.isWhitespace) {
            var cur = ""
            for ch in "▁" + w {
                if ch == "▁", !cur.isEmpty {
                    words.append(cur)
                    cur = ""
                }
                cur.append(ch)
            }
            words.append(cur)
        }
        return words.flatMap(word)
    }

    /// Лучший разбор слова (Витерби по байтам); незнакомый символ - <unk>, соседние <unk> сливаются в один.
    func word(_ w: String) -> [Int] {
        let bytes = Array(w.utf8)
        let n = bytes.count
        var best = [(score: Double, from: Int, id: Int)?](repeating: nil, count: n + 1)
        best[0] = (0, 0, -1)
        var i = 0
        while i < n {
            guard let here = best[i] else { break }
            let len = Self.charLength(bytes[i])
            var single = false
            var j = i + 1
            while j <= min(n, i + maxPiece) {
                if let s = String(bytes: bytes[i..<j], encoding: .utf8), let id = ids[s] {
                    let score = here.score + scores[id]
                    if best[j] == nil || score > best[j]!.score { best[j] = (score, i, id) }
                    if j - i == len { single = true }
                }
                j += 1
            }
            if !single {
                let score = here.score + unkScore
                let to = min(n, i + len)
                if best[to] == nil || score > best[to]!.score { best[to] = (score, i, unk) }
            }
            i += len
        }
        var out: [Int] = []
        var end = n
        while end > 0, let node = best[end] {
            if !(node.id == unk && out.last == unk) { out.append(node.id) }
            end = node.from
        }
        return out.reversed()
    }

    static func charLength(_ b: UInt8) -> Int {
        b < 0x80 ? 1 : b < 0xE0 ? 2 : b < 0xF0 ? 3 : 4
    }
}

/// Таблица нормализации SentencePiece (precompiled_charsmap): двойной массив darts-clone и строки замен.
struct CharsMap: Sendable {
    let units: [UInt32]
    let normalized: [UInt8]

    init?(_ blob: Data) {
        let b = [UInt8](blob)
        guard b.count >= 4 else { return nil }
        let size = Int(UInt32(b[0]) | UInt32(b[1]) << 8 | UInt32(b[2]) << 16 | UInt32(b[3]) << 24)
        guard 4 + size <= b.count else { return nil }
        units = stride(from: 4, to: 4 + size, by: 4).map {
            UInt32(b[$0]) | UInt32(b[$0 + 1]) << 8 | UInt32(b[$0 + 2]) << 16 | UInt32(b[$0 + 3]) << 24
        }
        normalized = Array(b[(4 + size)...])
    }

    /// Замена по самому короткому совпавшему началу строки, как transform в spm_precompiled.
    func transform(_ s: String) -> String? {
        guard let value = firstPrefix(Array(s.utf8)) else { return nil }
        var end = value
        while end < normalized.count, normalized[end] != 0 { end += 1 }
        return String(decoding: normalized[value..<end], as: UTF8.self)
    }

    func firstPrefix(_ key: [UInt8]) -> Int? {
        func offset(_ u: UInt32) -> Int { Int((u >> 10) << ((u & (1 << 9)) >> 6)) }
        var pos = 0
        guard !units.isEmpty else { return nil }
        pos ^= offset(units[0])
        for c in key {
            if c == 0 { break }
            pos ^= Int(c)
            guard pos < units.count else { return nil }
            let unit = units[pos]
            if unit & ((1 << 31) | 0xFF) != UInt32(c) { return nil }
            pos ^= offset(unit)
            if (unit >> 8) & 1 == 1, pos < units.count {
                return Int(units[pos] & ((1 << 31) - 1))
            }
        }
        return nil
    }
}
