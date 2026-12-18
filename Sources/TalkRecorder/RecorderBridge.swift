import Foundation
import TalkAPI
import TalkEngine

/// Запись созвона для API: команды из терминала идут в тот же рекордер, что и кнопки в окне.
public struct RecorderBridge: RecorderControl {
    let recorder: CallRecorder

    public init(recorder: CallRecorder) {
        self.recorder = recorder
    }

    public func start(app: String?) async throws { try await recorder.start(app: app) }

    public func stop(transcribe: Bool) async throws -> RecStopResponse {
        let res = try await recorder.stop(transcribe: transcribe)
        return RecStopResponse(record: res.record?.id, file: res.file?.path)
    }

    public func pause() async throws { try await recorder.pause() }
    public func resume() async throws { try await recorder.resume() }
    public func mark(_ note: String) async throws { try await recorder.mark(note) }
    public func note(_ text: String) async throws { try await recorder.note(text) }
    public func status() async -> RecorderStatus { await recorder.current }

    public func apps() async throws -> [AudioApp] {
        try await recorder.apps().map { AudioApp(name: $0.name, bundleID: $0.bundleID) }
    }
}
