import Foundation

/// Кусок речи с таймкодами в секундах от начала разговора.
public struct Seg: Codable, Sendable, Equatable {
    public var start: Double
    public var end: Double
    public var speaker: String
    public var text: String
    /// Места, где модели не сошлись.
    public var unsure: [String]

    public init(start: Double, end: Double, speaker: String = "", text: String, unsure: [String] = []) {
        self.start = start
        self.end = end
        self.speaker = speaker
        self.text = text
        self.unsure = unsure
    }

    enum CodingKeys: String, CodingKey { case start, end, speaker, text, unsure }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        start = try c.decode(Double.self, forKey: .start)
        end = try c.decode(Double.self, forKey: .end)
        speaker = try c.decodeIfPresent(String.self, forKey: .speaker) ?? ""
        text = try c.decode(String.self, forKey: .text)
        unsure = try c.decodeIfPresent([String].self, forKey: .unsure) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(start, forKey: .start)
        try c.encode(end, forKey: .end)
        if !speaker.isEmpty { try c.encode(speaker, forKey: .speaker) }
        try c.encode(text, forKey: .text)
        if !unsure.isEmpty { try c.encode(unsure, forKey: .unsure) }
    }
}

/// Отметка, поставленная во время записи.
public struct Mark: Codable, Sendable, Equatable {
    public var at: Double
    public var note: String
    /// Общий с телефоном id: по нему флажок подписывают и удаляют с любой стороны. У старых флажков его нет.
    public var id: String?

    public init(at: Double, note: String = "", id: String? = nil) {
        self.at = at
        self.note = note
        self.id = id
    }
}

/// Всё, что получилось по одному разговору.
public struct Transcript: Codable, Sendable, Equatable {
    public var title: String
    public var meta: Meta?
    public var duration: Double
    public var models: [String]
    public var summary: String
    public var segments: [Seg]
    public var marks: [Mark]
    /// Отпечатки голосов по меткам; в хранилище лежат отдельно и в выгрузку не попадают.
    public var voiceprints: [String: [Float]] = [:]

    public init(title: String = "", meta: Meta? = nil, duration: Double = 0, models: [String] = [],
                summary: String = "", segments: [Seg] = [], marks: [Mark] = []) {
        self.title = title
        self.meta = meta
        self.duration = duration
        self.models = models
        self.summary = summary
        self.segments = segments
        self.marks = marks
    }

    enum CodingKeys: String, CodingKey { case title, meta, duration, models, summary, segments, marks }

    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        meta = try c.decodeIfPresent(Meta.self, forKey: .meta)
        duration = try c.decodeIfPresent(Double.self, forKey: .duration) ?? 0
        models = try c.decodeIfPresent([String].self, forKey: .models) ?? []
        summary = try c.decodeIfPresent(String.self, forKey: .summary) ?? ""
        segments = try c.decodeIfPresent([Seg].self, forKey: .segments) ?? []
        marks = try c.decodeIfPresent([Mark].self, forKey: .marks) ?? []
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(title, forKey: .title)
        try c.encodeIfPresent(meta, forKey: .meta)
        try c.encode(duration, forKey: .duration)
        try c.encode(models, forKey: .models)
        if !summary.isEmpty { try c.encode(summary, forKey: .summary) }
        try c.encode(segments, forKey: .segments)
        if !marks.isEmpty { try c.encode(marks, forKey: .marks) }
    }
}
