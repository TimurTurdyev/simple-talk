import Foundation

/// Модель текста: ответ на подсказку. На Маке - воркер MLX, вне Мака - сервер GGUF (LLMServer).
public protocol LLM: Sendable {
    /// stopAfter - нужен только этот раздел ответа "## ...": как только начат следующий, ответ обрывается.
    func ask(_ model: String, system: String, prompt: String, maxTokens: Int, think: Bool, stopAfter: String?) async throws -> String
}

public enum LLMError: LocalizedError {
    case noModel(String)
    case noServer(String)
    case server(Int, String)

    public var errorDescription: String? {
        switch self {
        case .noModel(let m): return "модель \(m) не из списка и не файл"
        case .noServer(let why): return "модель текста не поднялась: \(why)"
        case .server(let code, let body): return "модель текста ответила кодом \(code): \(body)"
        }
    }
}
