import Foundation

/// Настройки окна на Windows и Linux; у Мака они в настройках приложения.
public struct EngineSettings: Codable, Sendable, Equatable {
    /// Как зовут хозяина: так называется своя сторона звонка и свой голос в записях.
    public var selfName: String
    /// Делить записи диктофона и созвонов по голосам.
    public var diarize: Bool
    /// Модели распознавания, первая опорная: одна из modelChoices.
    public var models: [String]
    /// Запись созвона уходит в очередь сразу после остановки.
    public var transcribeNow: Bool
    /// Другое приложение взяло микрофон: ask - предложить запись, auto - писать сразу, off - ничего.
    public var autoRecord: String
    /// Папка в хранилище Obsidian для выгрузки разговоров; пусто - не выгружать.
    public var vault: String
    /// Помощник: выжимки, задачи из разговоров и ответы по записям через сервер GGUF.
    public var assistant: Bool
    /// Модель помощника: одна из llmChoices.
    public var llm: String
    /// Выжимка сразу после расшифровки.
    public var summaryNow: Bool

    /// Что можно выбрать: точное (две модели вместе), быстрое (одна), без знаков препинания; v4 - на пробу, файлы кладутся вручную.
    public static let modelChoices = [[Settings.defaultModel, Settings.plainModel], [Settings.defaultModel], [Settings.plainModel],
                                      ["v4_e2e_rnnt", "v4_rnnt"], ["v4_e2e_rnnt"], ["v4_rnnt"]]
    public static let autoRecordModes = ["ask", "auto", "off"]
    public static let llmChoices = [Models.ggufFast, Models.ggufAccurate]

    public init(selfName: String = "", diarize: Bool = true, models: [String] = [Settings.defaultModel, Settings.plainModel],
                transcribeNow: Bool = true, autoRecord: String = "ask", vault: String = "", assistant: Bool = false,
                llm: String = Models.ggufFast, summaryNow: Bool = false) {
        self.selfName = selfName
        self.diarize = diarize
        self.models = models
        self.transcribeNow = transcribeNow
        self.autoRecord = autoRecord
        self.vault = vault
        self.assistant = assistant
        self.llm = llm
        self.summaryNow = summaryNow
    }

    /// Файл прошлых версий без новых полей не должен терять имя и деление.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let d = EngineSettings()
        selfName = try c.decodeIfPresent(String.self, forKey: .selfName) ?? d.selfName
        diarize = try c.decodeIfPresent(Bool.self, forKey: .diarize) ?? d.diarize
        let models = try c.decodeIfPresent([String].self, forKey: .models) ?? d.models
        self.models = Self.modelChoices.contains(models) ? models : d.models
        transcribeNow = try c.decodeIfPresent(Bool.self, forKey: .transcribeNow) ?? d.transcribeNow
        let mode = try c.decodeIfPresent(String.self, forKey: .autoRecord) ?? d.autoRecord
        autoRecord = Self.autoRecordModes.contains(mode) ? mode : d.autoRecord
        vault = try c.decodeIfPresent(String.self, forKey: .vault) ?? d.vault
        assistant = try c.decodeIfPresent(Bool.self, forKey: .assistant) ?? d.assistant
        let llm = try c.decodeIfPresent(String.self, forKey: .llm) ?? d.llm
        self.llm = Self.llmChoices.contains(llm) ? llm : d.llm
        summaryNow = try c.decodeIfPresent(Bool.self, forKey: .summaryNow) ?? d.summaryNow
    }

    /// Как расшифровывать новые записи.
    public var record: Settings { Settings(models: models, diarize: diarize) }

    public var vaultFolder: URL? { vault.isEmpty ? nil : URL(fileURLWithPath: vault, isDirectory: true) }
}

/// Настройки в папке данных: settings.json.
public final class EngineOptions: Sendable {
    let file: URL
    private let value: Shared<EngineSettings>

    public init(file: URL = Paths.data.appendingPathComponent("settings.json")) {
        self.file = file
        value = Shared((try? JSONDecoder().decode(EngineSettings.self, from: Data(contentsOf: file))) ?? EngineSettings())
    }

    public var current: EngineSettings { value.value }

    public func set(_ s: EngineSettings) throws {
        value.value = s
        try JSONEncoder.pretty.encode(s).save(to: file)
    }
}
