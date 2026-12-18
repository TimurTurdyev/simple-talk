import Foundation
import TalkModels

/// Распознавание в самом движке через ONNX Runtime, без воркера Python: те же куски, модели и правила.
enum NativeSpeech {
    /// SIMPLE_TALK_FP32=1 - распознавание без сжатия, если его файлы лежат рядом (для замеров).
    static var files: ModelFiles {
        ModelFiles(root: Models.dir, int8: ProcessInfo.processInfo.environment["SIMPLE_TALK_FP32"] != "1")
    }

    /// Распознать можно без воркера: все модели - GigaAM. SIMPLE_TALK_WORKER_ASR=1 - всегда воркер, для сравнения
    /// версий на одних записях.
    static func supports(_ models: [String]) -> Bool {
        ProcessInfo.processInfo.environment["SIMPLE_TALK_WORKER_ASR"] != "1" && !models.isEmpty && models.allSatisfy { $0.hasPrefix("v3_") || $0.hasPrefix("v4_") }
    }

    /// Модели движка на месте.
    static func available(_ models: [String]) -> Bool {
        supports(models) && files.has(models)
    }

    /// Без чего нет расшифровки в движке: только программы для звука, uv и Python не нужны.
    static var missingTools: [String] { ["ffmpeg", "ffprobe"].filter { !Exec.has($0) } }

    static func run(_ req: Transcriber.ASRRequest, progress: ProgressHandler?) async throws -> Transcriber.ASRResult {
        let tracks = try await tracks(req.files, split: req.split, names: req.names)
        let speech = SpeechRequest(models: req.models, names: req.names, diarize: req.diarize, diarizeOther: req.diarize_other,
                                   voiceprints: req.voiceprints)
        let files = files
        // Расчёт идёт в отдельной задаче: отмена записи в очереди доходит до неё и обрывает распознавание между кусками.
        let task = Task.detached(priority: .userInitiated) {
            try Speech.transcribe(tracks, speech, files: files) { stage, done, total in
                progress?(JobProgress(stage: stage, done: done, total: total))
            }
        }
        let res = try await withTaskCancellationHandler { try await task.value } onCancel: { task.cancel() }
        return Transcriber.ASRResult(duration: res.duration, chunks: res.chunks.map {
            Transcriber.ASRChunk(start: $0.start, end: $0.end, speaker: $0.speaker, hyps: $0.hyps)
        }, voices: res.voices)
    }

    /// Отпечатки голосов готовой записи по её репликам: при раздельных каналах "я" - левый, остальные - правый.
    static func reprint(files: [String], split: String, names: [String], segments: [(start: Double, end: Double, speaker: String)]) async throws
        -> [String: [Float]] {
        let tracks = try await tracks(files, split: split, names: names)
        let model = Self.files.voiceprint
        return try await Task.detached(priority: .userInitiated) {
            let pieces = segments.map { s -> (speaker: String, own: ArraySlice<Float>) in
                let wav = tracks.count == 1 || s.speaker == names[0] ? tracks[0].wav : tracks[1].wav
                let a = min(wav.count, max(0, Int(s.start * Double(Cutting.rate)))), b = min(wav.count, max(a, Int(s.end * Double(Cutting.rate))))
                return (s.speaker, wav[a..<b])
            }
            return try Voiceprint(model: model).voices(pieces)
        }.value
    }

    static var canReprint: Bool {
        ProcessInfo.processInfo.environment["SIMPLE_TALK_WORKER_ASR"] != "1" && FileManager.default.fileExists(atPath: files.voiceprint.path)
    }

    /// Склеивает части разговора и делит на дорожки. По каналам делим только по просьбе или когда каналы явно
    /// разные: у диктофона оба голоса в обоих каналах, и разница каналов ничего не значит.
    static func tracks(_ files: [String], split: String, names: [String]) async throws -> [Speech.Track] {
        var parts: [[[Float]]] = []
        for f in files { parts.append(try await decode(f)) }
        let width = parts.map(\.count).max() ?? 1
        var audio = [[Float]](repeating: [], count: width)
        for p in parts {
            for c in 0..<width { audio[c] += p[min(c, p.count - 1)] }
        }
        if width == 2, split == "stereo" || (split == "auto" && Cutting.separated(audio[0], audio[1])) {
            // Без наушников микрофон слышит собеседника из колонок: его эхо вычитается до распознавания.
            // SIMPLE_TALK_ECHO=0 - без этого, для замеров.
            let echoOff = ProcessInfo.processInfo.environment["SIMPLE_TALK_ECHO"] == "0"
            let mic = echoOff ? audio[0] : EchoCancel.clean(mic: audio[0], far: audio[1]) ?? audio[0]
            return [(names[0], mic), (names[1], audio[1])]
        }
        if width == 1 { return [("", audio[0])] }
        return [("", zip(audio[0], audio[1]).map { ($0 + $1) / 2 })]
    }

    /// Звук файла: каналы (не больше двух) по 16 кГц.
    static func decode(_ path: String) async throws -> [[Float]] {
        let name = (path as NSString).lastPathComponent
        let probe = try? await Exec.run("ffprobe", ["-v", "error", "-select_streams", "a:0", "-show_entries", "stream=channels",
                                                     "-of", "csv=p=0", path])
        let text = probe.map { String(decoding: $0, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) } ?? ""
        guard !text.isEmpty else { throw WorkerError.badAudio("в файле нет звука: \(name)") }
        let channels = min(Int(text.split(separator: ",").first.map(String.init) ?? "") ?? 1, 2)
        let raw: Data
        do {
            raw = try await Exec.run("ffmpeg", ["-nostdin", "-v", "error", "-i", path, "-map", "0:a:0", "-f", "s16le",
                                                "-acodec", "pcm_s16le", "-ac", String(channels), "-ar", String(Cutting.rate), "-"])
        } catch let e as ExecError where e != .missing("ffmpeg") {
            throw WorkerError.badAudio("звук не читается, файл повреждён: \(name)")
        }
        let frames = raw.count / 2 / channels
        var out = [[Float]](repeating: [Float](repeating: 0, count: frames), count: channels)
        raw.withUnsafeBytes { buf in
            let s = buf.bindMemory(to: Int16.self)
            for i in 0..<frames {
                for c in 0..<channels { out[c][i] = Float(Int16(littleEndian: s[i * channels + c])) / 32768 }
            }
        }
        return out
    }
}
