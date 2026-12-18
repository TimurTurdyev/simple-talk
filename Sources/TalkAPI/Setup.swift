import Foundation
import TalkEngine

/// Как идёт установка окружения моделей; её запускает веб-интерфейс, у него нет своего окна установки.
public struct SetupState: Codable, Sendable {
    public var ready: Bool
    public var running: Bool
    public var missingTools: [String]
    /// Последние строки хода установки.
    public var lines: [String]
    public var error: String?
}

actor Setup {
    private var running = false
    private var lines: [String] = []
    private var error: String?

    func start(_ transcriber: Transcriber) {
        guard !running else { return }
        running = true
        lines = []
        error = nil
        Task {
            do {
                try await transcriber.install { line in Task { await self.add(line) } }
            } catch {
                self.fail(error.localizedDescription)
            }
            self.finish()
        }
    }

    func state(_ transcriber: Transcriber) -> SetupState {
        SetupState(ready: transcriber.ready, running: running, missingTools: transcriber.missingTools, lines: lines, error: error)
    }

    private func add(_ line: String) {
        lines.append(line)
        if lines.count > 40 { lines.removeFirst(lines.count - 40) }
    }

    private func fail(_ message: String) { error = message }

    private func finish() { running = false }
}
