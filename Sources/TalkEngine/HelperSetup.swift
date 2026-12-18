import Foundation

/// Помощник вне Мака: сборки сервера GGUF и модель качаются заранее, с ходом для настроек, иначе первая выжимка
/// молча ждала бы загрузку. Ставятся сборка под железо и процессорная как запасная.
public actor HelperSetup {
    private let model: @Sendable () -> String
    private var task: Task<Void, Never>?
    private let progress = Shared("")

    /// model - модель помощника или пусто, если он выключен.
    public init(model: @escaping @Sendable () -> String) {
        self.model = model
    }

    /// Какие сборки ставить: первая по железу и процессорная.
    public static var wanted: [String] {
        var out: [String] = []
        for kind in LLMServer.binaries().map(\.kind) where kind != "system" && (out.isEmpty || kind == "cpu") && !out.contains(kind) {
            out.append(kind)
        }
        return out
    }

    public static func installed(_ kind: String) -> Bool {
        LLMServer.binaries().contains { $0.kind == kind && FileManager.default.fileExists(atPath: $0.url.path) }
    }

    /// Готов ли помощник и что сказать в настройках: ход загрузки, ошибка или пусто.
    public var state: (ready: Bool, text: String) {
        let m = model()
        guard !m.isEmpty else { return (false, "") }
        let text = progress.value
        if !text.isEmpty { return (false, text) }
        let have = Models.missing(Models.files(for: m)).isEmpty && Self.wanted.contains(where: Self.installed)
        return (have, have ? "" : "Помощник ещё не готов: модель или сервер не скачаны.")
    }

    /// Скачать, чего не хватает; уже идёт - ничего не делает.
    public func prepare() {
        guard task == nil else { return }
        let m = model()
        guard !m.isEmpty else { return }
        task = Task {
            defer { task = nil }
            let start = Date()
            do {
                for kind in Self.wanted where !Self.installed(kind) {
                    progress.value = "ставлю сервер"
                    try await LLMServer.install(kind) { [progress] done, total in
                        progress.value = "скачиваю сервер: " + Models.progressText(done, total, since: start)
                    }
                }
                let files = Models.files(for: m)
                if !Models.missing(files).isEmpty {
                    progress.value = "скачиваю модель"
                    try await Models.fetch(files) { [progress] done, total in
                        progress.value = "скачиваю модель: " + Models.progressText(done, total, since: start)
                    }
                }
                progress.value = ""
            } catch {
                Log.error("помощник", error)
                progress.value = "Не удалось скачать: \(error.localizedDescription)"
            }
        }
    }
}
