import Foundation

/// Слово со временем от начала куска звука, в секундах.
public struct TimedWord: Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var text: String
}

/// Распознавание GigaAM (RNNT) через ONNX Runtime: признаки звука, encoder, жадный проход decoder + joint,
/// слова со временем. Повторяет onnx_utils и timestamps_utils пакета GigaAM, чтобы текст совпадал с ним.
public final class Gigaam: @unchecked Sendable {
    struct Config: Decodable {
        var sample_rate: Int
        var features: Int
        var n_fft: Int
        var win_length: Int
        var hop_length: Int
        var center: Bool
        var blank: Int
        var pred_hidden: Int
        var pred_rnn_layers: Int
        var max_symbols: Int
        var sentencepiece: Bool
        /// Папка общего encoder рядом (у v4 две головы на одном encoder); нет - encoder в своей папке.
        var encoder_dir: String?
    }

    /// Выход encoder для куска: его считает одна голова, а decoder и joint - каждая своя.
    public struct Encoded: Sendable {
        var values: [Float]
        var dim: Int
        var steps: Int
        var used: Int
        var samples: Int
    }

    let config: Config
    let vocab: [String]
    let mel: Mel
    let encoder: Session
    let decoder: Session
    let joint: Session

    /// Файл encoder модели: сжатый, если он есть и нужен; nil - нет ни одного.
    public static func encoderFile(dir: URL, int8: Bool) -> URL? {
        let fm = FileManager.default
        let shared = (try? JSONDecoder().decode(Config.self, from: Data(contentsOf: dir.appendingPathComponent("config.json"))))?.encoder_dir
        let home = shared.map { dir.deletingLastPathComponent().appendingPathComponent($0) } ?? dir
        let packed = home.appendingPathComponent("encoder.int8.onnx"), plain = home.appendingPathComponent("encoder.onnx")
        if int8 && fm.fileExists(atPath: packed.path) { return packed }
        if fm.fileExists(atPath: plain.path) { return plain }
        return fm.fileExists(atPath: packed.path) ? packed : nil
    }

    /// dir - папка выгрузки (tools/export/gigaam_onnx.py); int8 - сжатый encoder, если он есть;
    /// sharing - модель с тем же encoder: его сессия не грузится второй раз.
    public init(dir: URL, int8: Bool = false, sharing: Gigaam? = nil) throws {
        config = try JSONDecoder().decode(Config.self, from: Data(contentsOf: dir.appendingPathComponent("config.json")))
        vocab = try JSONDecoder().decode([String].self, from: Data(contentsOf: dir.appendingPathComponent("vocab.json")))
        mel = Mel(sampleRate: config.sample_rate, features: config.features, nFFT: config.n_fft, win: config.win_length,
                  hop: config.hop_length, center: config.center)
        guard let enc = Self.encoderFile(dir: dir, int8: int8) else {
            throw CocoaError(.fileNoSuchFile, userInfo: [NSFilePathErrorKey: dir.appendingPathComponent("encoder.onnx").path])
        }
        encoder = try sharing?.encoder ?? Session(enc)
        // Предсказатель и joint маленькие и зовутся на каждый кадр: лишние потоки только мешают.
        decoder = try Session(dir.appendingPathComponent("decoder.onnx"), threads: 1)
        joint = try Session(dir.appendingPathComponent("joint.onnx"), threads: 1)
    }

    /// Текст и слова куска звука (16 кГц, моно, -1...1).
    public func recognize(_ pcm: [Float]) throws -> (text: String, words: [TimedWord]) {
        guard let e = try encode(pcm) else { return ("", []) }
        return try decode(e)
    }

    /// Encoder куска; nil - звука меньше кадра.
    public func encode(_ pcm: [Float]) throws -> Encoded? {
        let (features, frames) = mel(pcm)
        guard frames > 0 else { return nil }
        let out = try encoder.run([("audio_signal", Tensor(features, [1, config.features, frames])),
                                   ("length", Tensor([Int64(frames)], [1]))],
                                  outputs: ["encoded", "encoded_len"])
        let dim = out[0].shape[1], steps = out[0].shape[2]
        return Encoded(values: out[0].floats, dim: dim, steps: steps, used: min(steps, Int(out[1].ints.first ?? Int64(steps))),
                       samples: pcm.count)
    }

    /// Текст и слова по выходу encoder: своим decoder и joint.
    public func decode(_ e: Encoded) throws -> (text: String, words: [TimedWord]) {
        guard e.used > 0 else { return ("", []) }
        let (tokens, at) = try greedy(e.values, dim: e.dim, steps: e.steps, used: e.used)
        let shift = Double(e.samples) / Double(config.sample_rate) / Double(e.used)
        return (text(tokens), words(tokens, at, shift: shift))
    }

    /// Жадный RNNT: в кадре до max_symbols знаков; выход предсказателя пересчитывается только после знака.
    func greedy(_ encoded: [Float], dim: Int, steps: Int, used: Int) throws -> ([Int], [Int]) {
        let hidden = config.pred_hidden, layers = config.pred_rnn_layers, blank = config.blank
        var tokens: [Int] = [], at: [Int] = []
        var label = blank
        var h = [Float](repeating: 0, count: layers * hidden), c = h
        var predicted: (dec: [Float], h: [Float], c: [Float])?
        var column = [Float](repeating: 0, count: dim)
        for t in 0..<used {
            for d in 0..<dim { column[d] = encoded[d * steps + t] }
            for _ in 0..<config.max_symbols {
                if predicted == nil {
                    let p = try decoder.run([("x", Tensor([Int64(label)], [1, 1])), ("hi", Tensor(h, [layers, 1, hidden])),
                                             ("ci", Tensor(c, [layers, 1, hidden]))], outputs: ["dec", "ho", "co"])
                    predicted = (p[0].floats, p[1].floats, p[2].floats)
                }
                let logits = try joint.run([("enc", Tensor(column, [1, dim, 1])), ("dec", Tensor(predicted!.dec, [1, hidden, 1]))],
                                           outputs: ["joint"])[0].floats
                var best = 0
                for i in 1..<logits.count where logits[i] > logits[best] { best = i }
                if best == blank { break }
                tokens.append(best)
                at.append(t)
                label = best
                h = predicted!.h
                c = predicted!.c
                predicted = nil
            }
        }
        return (tokens, at)
    }

    func text(_ tokens: [Int]) -> String {
        let joined = tokens.map { vocab[$0] }.joined()
        guard config.sentencepiece else { return joined }
        return joined.replacingOccurrences(of: "▁", with: " ").trimmingCharacters(in: .whitespaces)
    }

    /// Слова по знакам: граница - "▁" в начале куска слова или пробел (frames_to_words в GigaAM).
    func words(_ tokens: [Int], _ at: [Int], shift: Double) -> [TimedWord] {
        var out: [TimedWord] = []
        var chars = "", frames: [Int] = []
        func commit() {
            let w = chars.trimmingCharacters(in: .whitespaces)
            if !w.isEmpty, let first = frames.first, let last = frames.last {
                out.append(TimedWord(start: Double(first) * shift, end: Double(last + 1) * shift, text: w))
            }
            chars = ""
            frames = []
        }
        for (tok, frame) in zip(tokens, at) {
            var piece = vocab[tok]
            if piece.hasPrefix("▁") {
                commit()
                piece.removeFirst()
            } else if piece == " " {
                commit()
                continue
            }
            chars += piece
            frames.append(frame)
        }
        commit()
        return out
    }
}
