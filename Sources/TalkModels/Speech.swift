import Foundation

/// Что распознавать: те же поля, что у запроса asr воркера.
public struct SpeechRequest: Sendable {
    public var models: [String]
    /// Имена сторон звонка, когда каналы разделены: свой канал и канал собеседника.
    public var names: [String]
    public var diarize: Bool
    /// На стороне собеседника несколько людей (созвон, конференция): её тоже делить по голосам.
    public var diarizeOther: Bool
    public var voiceprints: Bool

    public init(models: [String], names: [String], diarize: Bool, diarizeOther: Bool = false, voiceprints: Bool = true) {
        self.models = models
        self.names = names
        self.diarize = diarize
        self.diarizeOther = diarizeOther
        self.voiceprints = voiceprints
    }
}

public struct SpeechResult: Sendable {
    public var duration: Double
    public var chunks: [Recognized]
    public var voices: [String: [Float]]
}

/// Файлы моделей ONNX в папке моделей приложения.
public struct ModelFiles: Sendable {
    public var root: URL
    /// Сжатый до 8 бит encoder распознавания, если он есть: вдвое быстрее и легче, ошибок на замерах столько же.
    public var int8: Bool

    public init(root: URL, int8: Bool = true) {
        self.root = root
        self.int8 = int8
    }

    public func gigaam(_ name: String) -> URL { root.appendingPathComponent("onnx/gigaam/\(name)") }
    public var vad: URL { root.appendingPathComponent("onnx/silero-6.3/silero_vad.onnx") }
    public var diarization: URL { root.appendingPathComponent("onnx/diarization") }
    public var voiceprint: URL { root.appendingPathComponent("speaker/3dspeaker_speech_eres2net_base_sv_zh-cn_3dspeaker_16k.onnx") }

    /// Все ли модели на месте для такого распознавания.
    public func has(_ models: [String]) -> Bool {
        let fm = FileManager.default
        let encoders = models.allSatisfy { Gigaam.encoderFile(dir: gigaam($0), int8: int8) != nil }
        let need = [vad, diarization.appendingPathComponent("core.onnx"), voiceprint]
        return !models.isEmpty && encoders && need.allSatisfy { fm.fileExists(atPath: $0.path) }
    }
}

/// Распознавание разговора в движке, без воркера: куски речи, разбивка по голосам, две модели распознавания,
/// отпечатки голосов, деление на фразы - по тем же правилам, что были в talk.py.
public enum Speech {
    /// Дорожка разговора: имя стороны (пусто - все голоса в одной дорожке) и звук 16 кГц.
    public typealias Track = (speaker: String, wav: [Float])
    public typealias Progress = @Sendable (_ stage: String, _ done: Int, _ total: Int) -> Void

    struct Piece {
        var start: Double
        var end: Double
        var speaker: String
        var keep: (Double, Double)?
        var track: Int
        var heard: Range<Int>
        var own: Range<Int>
        var offset: Double
        var hyps: [String: String] = [:]
        var words: [String: [TimedWord]] = [:]
    }

    public static func transcribe(_ tracks: [Track], _ req: SpeechRequest, files: ModelFiles,
                                  progress: Progress? = nil) throws -> SpeechResult {
        let rate = Double(Cutting.rate)
        var found: [Piece] = []
        var duration = 0.0
        let vad = try SileroVAD(model: files.vad)
        var diarizer: Diarizer?
        var turns: [Int: [Turn]] = [:]
        for (ti, track) in tracks.enumerated() {
            try Task.checkCancellation()
            let wav = track.wav
            let total = Double(wav.count) / rate
            duration = max(duration, total)
            let spans = SileroVAD.speech(try vad.probabilities(Cutting.louder(wav)), length: wav.count, Cutting.vadOptions)
            let crowd = !track.speaker.isEmpty && req.diarizeOther && track.speaker == req.names.last
            if (track.speaker.isEmpty && req.diarize) || crowd {
                progress?("кто говорит", 0, 0)
                if diarizer == nil { diarizer = try Diarizer(dir: files.diarization) }
                turns[ti] = Cutting.ordered(try diarizer!.speech(wav) { progress?("кто говорит", $0, $1) })
            }
            // Слушаются куски по паузам и при разбивке по голосам: так модели не теряют слова на стыках реплик,
            // а голос каждому слову даётся потом, по времени.
            for c in Cutting.chunks(spans, total: total) where c.end - c.start >= 0.3 {
                let keep = c.from == nil && c.to == nil ? nil : ((c.from ?? c.start) - c.start, (c.to ?? c.end + 1) - c.start)
                found.append(Piece(start: rounded(c.from ?? c.start, 2), end: rounded(c.to ?? c.end, 2), speaker: track.speaker,
                                   keep: keep, track: ti, heard: span(c.start, c.end, wav.count),
                                   own: span(c.from ?? c.start, c.to ?? c.end, wav.count), offset: c.start))
            }
        }
        found = Cutting.stableSorted(found) { $0.start < $1.start }

        let total = found.count * req.models.count
        var done = 0
        progress?("распознаю", 0, total)
        // Модели грузятся по одной: две сразу - лишний гигабайт памяти. Головы одного encoder (v4) идут вместе,
        // и encoder считается раз на кусок.
        var groups: [(encoder: URL?, names: [String])] = []
        for name in req.models {
            let enc = Gigaam.encoderFile(dir: files.gigaam(name), int8: files.int8)
            if let k = groups.firstIndex(where: { $0.encoder != nil && $0.encoder == enc }) { groups[k].names.append(name) }
            else { groups.append((enc, [name])) }
        }
        for group in groups {
            var models: [Gigaam] = []
            for name in group.names { models.append(try Gigaam(dir: files.gigaam(name), int8: files.int8, sharing: models.first)) }
            for i in found.indices {
                try Task.checkCancellation()
                let c = found[i]
                let encoded = try models[0].encode(Array(tracks[c.track].wav[c.heard]))
                for (name, model) in zip(group.names, models) {
                    let (text, words) = try encoded.map(model.decode) ?? ("", [])
                    let (lo, hi) = c.keep ?? (0, .infinity)
                    // Тире реплик модель ставит, услышав в запасе чужой голос; внутри одной реплики оно лишнее.
                    let mine = words.filter { lo <= $0.start && $0.start < hi && $0.text != "—" && $0.text != "-" }
                    found[i].words[name] = mine
                    found[i].hyps[name] = c.keep == nil ? text : mine.map(\.text).joined(separator: " ").trimmingCharacters(in: .whitespaces)
                    done += 1
                    progress?("распознаю", done, total)
                }
            }
        }

        var recognized: [Recognized] = []
        var prints: [(speaker: String, own: ArraySlice<Float>)] = []
        for p in found {
            let r = Recognized(start: p.start, end: p.end, speaker: p.speaker, hyps: p.hyps, words: p.words, offset: p.offset)
            if let t = turns[p.track] {
                recognized += Cutting.bySpeaker(r, models: req.models, turns: t)
            } else {
                recognized.append(r)
                prints.append((p.speaker, tracks[p.track].wav[p.own]))
            }
        }
        // Отпечаток голоса - по его репликам разбивки, а не по кускам распознавания: в куске бывают чужие слова.
        let heard = Set(recognized.map(\.speaker))
        for (ti, list) in turns.sorted(by: { $0.key < $1.key }) {
            for t in list where heard.contains("голос \(t.voice)") {
                prints.append(("голос \(t.voice)", tracks[ti].wav[span(t.start, t.end, tracks[ti].wav.count)]))
            }
        }
        var voices: [String: [Float]] = [:]
        if req.voiceprints {
            progress?("узнаю голоса", 0, 0)
            voices = try Voiceprint(model: files.voiceprint).voices(prints)
        }
        var chunks = Cutting.phrases(recognized, models: req.models).map {
            Recognized(start: $0.start, end: $0.end, speaker: $0.speaker, hyps: $0.hyps)
        }
        if let t = turns.values.first { chunks = Cutting.widened(chunks, turns: t) }
        return SpeechResult(duration: rounded(duration, 2), chunks: chunks, voices: voices)
    }

    /// Отсчёты [from, to) секунд, как срез wav[int(from * 16000):int(to * 16000)] в numpy.
    static func span(_ from: Double, _ to: Double, _ count: Int) -> Range<Int> {
        let rate = Double(Cutting.rate)
        let a = min(max(0, Int(from * rate)), count), b = min(max(0, Int(to * rate)), count)
        return a..<max(a, b)
    }
}
