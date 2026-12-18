import Foundation
import TalkCore

/// Как расшифровывать; хранится с записью, чтобы повторить с теми же настройками.
public struct Settings: Codable, Sendable, Equatable {
    /// Первая модель опорная; три и больше включают голосование.
    public var models: [String]
    /// Левый канал - я, правый - собеседник (свои записи созвона).
    public var stereo: Bool
    /// Делить одну дорожку по голосам.
    public var diarize: Bool
    /// Сколько голосов ожидается, 0 - не знаю.
    public var voices: Int
    /// Имена и термины: подсказка моделям.
    public var words: [String]
    /// Модель для выжимки; пусто - без неё.
    public var llm: String
    public var summary: Bool

    public static let defaultModel = "v3_e2e_rnnt"
    /// Вторая модель по умолчанию: та же GigaAM без пунктуации слышит больше слов, знаки берутся у первой.
    public static let plainModel = "v3_rnnt"
    /// Что ставится по умолчанию, через запятую, как в настройках и у команды.
    public static let defaultModels = defaultModel + "," + plainModel

    /// Модель без пунктуации, с которой склеивается опорная: ровно пара GigaAM с пунктуацией и без.
    var plainModel: String? {
        models.count == 2 && models[0].hasSuffix("e2e_rnnt") && models[1].hasSuffix("_rnnt") && !models[1].hasSuffix("e2e_rnnt") ? models[1] : nil
    }

    public init(models: [String] = [Settings.defaultModel, Settings.plainModel], stereo: Bool = false, diarize: Bool = true, voices: Int = 0,
                words: [String] = [], llm: String = "", summary: Bool = false) {
        self.models = models
        self.stereo = stereo
        self.diarize = diarize
        self.voices = voices
        self.words = words
        self.llm = llm
        self.summary = summary
    }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = Settings()
        models = try c.decodeIfPresent([String].self, forKey: .models) ?? d.models
        stereo = try c.decodeIfPresent(Bool.self, forKey: .stereo) ?? d.stereo
        diarize = try c.decodeIfPresent(Bool.self, forKey: .diarize) ?? d.diarize
        voices = try c.decodeIfPresent(Int.self, forKey: .voices) ?? d.voices
        words = try c.decodeIfPresent([String].self, forKey: .words) ?? d.words
        llm = try c.decodeIfPresent(String.self, forKey: .llm) ?? d.llm
        summary = try c.decodeIfPresent(Bool.self, forKey: .summary) ?? d.summary
    }
}

/// Имена дорожек при раздельных каналах.
public let stereoSpeakers = ["я", "собеседник"]

/// Расшифровка через воркер: распознавание, голосование, эхо, исправления хозяина и выжимка.
public struct Transcriber: Sendable {
    public let worker: Worker

    public init(worker: Worker = Worker()) {
        self.worker = worker
    }

    static let defaultModels = [Settings.defaultModel, Settings.plainModel]

    /// Расшифровка готова: модели движка на месте, а без них - установленный воркер, как раньше.
    public var ready: Bool { NativeSpeech.available(Self.defaultModels) || worker.ready }

    /// Чего не хватает для расшифровки: движку - ffmpeg и ffprobe, воркеру ещё uv.
    public var missingTools: [String] { NativeSpeech.available(Self.defaultModels) ? NativeSpeech.missingTools : Worker.missingTools }

    /// Ставит то, без чего нет расшифровки: программы для звука и модели движка, без Python. Если моделей движка
    /// на своём сервере нет, ставит воркер, как раньше.
    public func install(onLine: (@Sendable (String) -> Void)? = nil) async throws {
        try await Worker.fetchTools { NativeSpeech.missingTools } onLine: { onLine?($0) }
        let step = Shared(Int64(-1))
        let start = Date()
        do {
            try await Models.fetch(Models.native) { done, total in
                // Строка на каждые 50 МБ: журнал установки не должен утонуть в процентах.
                let mb = done >> 20
                guard mb / 50 != step.value / 50 || done == total else { return }
                step.value = mb
                onLine?("модели: " + Models.progressText(done, total, since: start))
            }
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            Log.error("модели движка", error)
            onLine?("модели движка не скачались, ставлю прежние компоненты")
            try await worker.install(onLine: onLine)
        }
    }

    struct ASRRequest: Encodable {
        var files: [String]
        var models: [String]
        var split: String
        var language = "ru"
        var names: [String]
        var diarize: Bool
        var speakers: Int
        var prompt: String
        var voiceprints = true
        /// Основы слов словаря: модель без пунктуации ищет их лучом с бонусом. Не шлём: на бенче и записи
        /// с Ромашкой подсказки ничего не исправили, а луч добавил шум в коротких словах; словарь даёт заглавные.
        var hotwords: [String] = []
        /// На стороне собеседника несколько людей (созвон, конференция): её тоже делить по голосам.
        var diarize_other = false
    }

    struct ASRChunk: Decodable {
        var start: Double
        var end: Double
        var speaker: String?
        var hyps: [String: String]
    }

    struct ASRResult: Decodable {
        var duration: Double
        var chunks: [ASRChunk]
        var voices: [String: [Float]]?
    }

    struct ReprintRequest: Encodable {
        struct Span: Encodable { var start: Double; var end: Double; var speaker: String }
        var files: [String]
        var split: String
        var names: [String]
        var segments: [Span]
    }

    struct ReprintResult: Decodable {
        var voices: [String: [Float]]
    }

    /// Отпечатки голосов готовой записи заново, по её репликам и меткам.
    public func reprint(_ r: Record) async throws -> [String: [Float]] {
        guard let segs = r.result?.segments else { return [:] }
        let split = r.settings.stereo ? "stereo" : r.meta?.isCall == true ? "auto" : "mono"
        let spans = segs.filter { !$0.speaker.isEmpty }.map { ReprintRequest.Span(start: $0.start, end: $0.end, speaker: $0.speaker) }
        if NativeSpeech.canReprint {
            return try await NativeSpeech.reprint(files: r.files, split: split, names: stereoSpeakers,
                                                  segments: spans.map { ($0.start, $0.end, $0.speaker) })
        }
        let res: ReprintResult = try await worker.call("reprint", ReprintRequest(files: r.files, split: split, names: stereoSpeakers, segments: spans))
        return res.voices
    }

    struct LLMRequest: Encodable {
        var model: String
        var system: String
        var prompt: String
        var max_tokens: Int
        var stop_after: String?
    }

    struct LLMResult: Decodable {
        var text: String
    }

    /// Расшифровывает один разговор целиком.
    public func transcribe(_ call: Call, _ s: Settings, hints: [WordEntry] = [], fixes: [String: String] = [:], parties: Int = 1,
                           progress: ProgressHandler? = nil) async throws -> Transcript {
        guard let pivot = s.models.first else { throw TranscribeError.noModel }
        var known = Set<String>()
        let hints = (hints + Glossary.entries(words: s.words)).filter { known.insert($0.key).inserted }
        let fetching: @Sendable (Int64, Int64) -> Void = { done, total in
            progress?(JobProgress(stage: "скачиваю модели", done: Int(done >> 20), total: Int(total >> 20)))
        }
        var native = NativeSpeech.supports(s.models)
        if native && !NativeSpeech.available(s.models) {
            do {
                try await Models.fetch(Models.native, progress: fetching)
            } catch is CancellationError {
                throw CancellationError()
            } catch where worker.ready {
                // На сервере ещё нет моделей движка: распознаёт воркер, как раньше.
                Log.error("модели движка", error)
                native = false
            }
        }
        if !native { try await Models.fetch(Models.core + s.models.flatMap(Models.files(for:)), progress: fetching) }
        // Звонок с телефона: стороны бывают в разных каналах, а бывают в обоих - решает воркер по самому файлу.
        // Диктофон телефона всегда одна дорожка, её делим по голосам.
        let split = s.stereo ? "stereo" : call.meta?.isCall == true ? "auto" : "mono"
        // Подсказка Whisper короткая: длинный список они путают с текстом.
        var seen = Set<String>()
        let words = Array((s.words + hints.map(\.word)).filter { seen.insert(Glossary.key($0)).inserted }.prefix(40))
        let req = ASRRequest(files: call.files, models: s.models, split: split, names: stereoSpeakers,
                             diarize: s.diarize && !s.stereo, speakers: s.voices, prompt: words.joined(separator: ", "),
                             diarize_other: parties > 1 || (s.stereo && s.diarize))
        let res: ASRResult = native ? try await NativeSpeech.run(req, progress: progress) : try await worker.call("asr", req, progress: progress)
        var t = Transcript(title: call.title, meta: call.meta, duration: res.duration, models: s.models)
        for ch in res.chunks {
            var seg = Seg(start: ch.start, end: ch.end, speaker: ch.speaker ?? "", text: ch.hyps[pivot] ?? "")
            if s.models.count >= 3 {
                (seg.text, seg.unsure) = Vote.join(Vote.words(s.models.map { ch.hyps[$0] ?? "" }))
            } else if let plain = s.plainModel {
                (seg.text, seg.unsure) = Punctuate.marked(punct: seg.text, plain: ch.hyps[plain] ?? "")
            }
            (seg.text, seg.unsure) = Fixes.apply(seg.text, unsure: seg.unsure, fixes: fixes)
            seg.text = Glossary.capitalize(seg.text, names: hints)
            t.segments.append(seg)
        }
        t.voiceprints = res.voices ?? [:]
        if req.diarize || req.diarize_other {
            mergeVoices(&t)
        }
        t.segments = Echo.drop(t.segments)
        if !s.llm.isEmpty {
            var s = s
            s.words = words
            if s.summary { t.summary = try await summarize(t, s, progress: progress) }
        }
        return t
    }

    /// Склеивает голоса, на которые разметка разделила одного человека, и перенумеровывает метки.
    func mergeVoices(_ t: inout Transcript) {
        var talk: [String: Double] = [:]
        for s in t.segments { talk[s.speaker, default: 0] += s.end - s.start }
        // Свой канал не сливается с голосами собеседников, даже если микрофон слышал колонки.
        let merges = Voices.merges(prints: t.voiceprints.filter { $0.key.hasPrefix("голос ") }, talk: talk)
        guard !merges.isEmpty else { return }
        let (segs, renamed) = Voices.relabel(t.segments, merges: merges)
        t.segments = segs
        var prints: [String: [Float]] = [:]
        for (label, p) in t.voiceprints where merges[label] == nil {
            prints[renamed[label] ?? label] = p
        }
        t.voiceprints = prints
    }

    /// Модель текста вместо воркера (сервер GGUF вне Мака); nil - воркер.
    public let llm = Shared<(any LLM)?>(nil)

    /// Выжимка разговора: о чём, договорённости, задачи.
    public func summarize(_ t: Transcript, _ s: Settings, progress: ProgressHandler? = nil) async throws -> String {
        guard !s.llm.isEmpty else { throw TranscribeError.noLLM }
        guard t.segments.reduce(0, { $0 + $1.text.split(separator: " ").count }) >= Assistant.minWords else { return Assistant.noSpeech }
        progress?(JobProgress(stage: "пишу выжимку"))
        return try await Summarizer.write(t, ask: { try await self.ask(s.llm, $0, $1, $2, $3) }) { progress?(JobProgress(stage: $0)) }
    }

    private func ask(_ model: String, _ system: String, _ prompt: String, _ maxTokens: Int, _ stopAfter: String?) async throws -> String {
        let text: String = try await Lane.shared.run {
            if let llm = self.llm.value {
                return try await llm.ask(model, system: system, prompt: prompt, maxTokens: maxTokens, think: false, stopAfter: stopAfter)
            }
            let res: LLMResult = try await self.worker.call("llm", LLMRequest(model: model, system: system, prompt: prompt,
                                                                              max_tokens: maxTokens, stop_after: stopAfter))
            return res.text
        }
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum TranscribeError: LocalizedError {
    case noModel, noLLM

    public var errorDescription: String? {
        switch self {
        case .noModel: return "не выбрана модель"
        case .noLLM: return "для выжимки нужна модель (--llm)"
        }
    }
}
