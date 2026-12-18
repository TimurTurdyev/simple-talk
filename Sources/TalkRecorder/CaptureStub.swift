#if !os(macOS) && !os(Windows)
import Foundation

/// Запись созвона на Linux ещё не сделана (будет через PipeWire).
final class Capture: @unchecked Sendable {
    static let rate = 48000.0

    init(dir: URL, onError: @escaping @Sendable (String) -> Void) throws {}

    func start(app: String?) async throws -> String { throw CaptureError.unsupported }
    func levels() -> (mic: Float, sys: Float, elapsed: Double) { (0, 0, 0) }
    func diagnostics() -> String { "" }
    func elapsed() -> Double { 0 }
    func setPaused(_ on: Bool) {}
    func stop() async {}
}

enum CaptureError: LocalizedError {
    case unsupported

    var errorDescription: String? { "запись созвонов на этой системе пока не поддерживается" }
}
#endif
