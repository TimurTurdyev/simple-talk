import Foundation
import Observation
import TalkCore
import TalkEngine
import TalkRecorder

/// Запись созвона: состояние, уровни, пометки по ходу и автозапись, когда другое приложение берёт микрофон.
@MainActor @Observable
final class CallModel {
    @ObservationIgnored unowned let app: AppModel
    let recorder: CallRecorder
    private(set) var rec = RecorderStatus()
    /// Уровни идущей записи, 10 замеров в секунду: из них в окне растёт лента двух дорожек.
    private(set) var levels: [(mic: Float, sys: Float)] = []
    /// Пометки идущей записи (копия из рекордера для окна и плавающего блокнота).
    private(set) var liveNotes: [Note] = []
    private(set) var liveMarks: [Mark] = []
    /// Растёт при каждом открытии плавающего блокнота: поле ввода забирает фокус.
    var notesFocus = 0
    @ObservationIgnored private var detector: CallDetector?
    @ObservationIgnored private let prompt = CallPrompt()
    /// Чей созвон пишем: по нему запись останавливается сама, когда приложение отпустит микрофон.
    @ObservationIgnored private var callApp: String?

    init(app: AppModel, recorder: CallRecorder) {
        self.app = app
        self.recorder = recorder
    }

    var recording: Bool { rec.state == .recording || rec.state == .paused }

    func start() async {
        await recorder.recover()
        detector = CallDetector { [weak self] change in self?.callChanged(change) }
        if Self.autoRecord != "off" { detector?.start() }
    }

    func shutdown() async {
        if recording { _ = try? await recorder.stop() }
    }

    func handle(_ s: RecorderStatus) {
        if s.state == .starting { levels = []; liveNotes = []; liveMarks = [] }
        if s.state == .recording { levels.append((s.mic, s.system)) }
        if s.notes != liveNotes.count || s.marks != liveMarks.count { refreshLive() }
        rec = s
    }

    // MARK: автозапись

    /// Как вести себя, когда другое приложение берёт микрофон: off, ask, auto.
    nonisolated static var autoRecord: String {
        UserDefaults.standard.string(forKey: "autoRecord") ?? "ask"
    }

    func setAutoRecord(_ mode: String) {
        UserDefaults.standard.set(mode, forKey: "autoRecord")
        if mode == "off" { detector?.stop() } else { detector?.start() }
    }

    private func callChanged(_ change: CallRule.Change) {
        switch change {
        case .started(let a):
            guard rec.state == .idle else { return }
            let go = { [weak self] in
                self?.callApp = a.bundleID
                self?.startRecording(app: a.bundleID)
            }
            if Self.autoRecord == "auto" { go() } else { prompt.show(app: a, record: go) }
        case .ended(let a):
            prompt.close()
            if callApp == a.bundleID, recording { stopRecording() }
        }
    }

    // MARK: запись

    func startRecording(app bundle: String?) {
        app.selection = Nav.live
        Task { await app.act { try await recorder.start(app: bundle) } }
    }

    func stopRecording() {
        callApp = nil
        let now = UserDefaults.standard.object(forKey: "transcribeNow") as? Bool ?? true
        Task {
            await app.act {
                let res = try await recorder.stop(transcribe: now)
                if let r = res.record { app.selection = r.id }
            }
        }
    }

    func toggleRecording() {
        switch rec.state {
        case .idle: startRecording(app: UserDefaults.standard.string(forKey: "recApp"))
        case .recording, .paused: stopRecording()
        case .starting, .saving: break
        }
    }

    func togglePause() {
        Task { await app.act { rec.state == .paused ? try await recorder.resume() : try await recorder.pause() } }
    }

    // MARK: пометки по ходу

    func mark(_ note: String = "") {
        Task {
            await app.act { try await recorder.mark(note) }
            liveMarks = await recorder.marks
        }
    }

    /// Секунда записи прямо сейчас: её запоминают, когда начинают печатать пометку.
    func recordingTime() async -> Double? {
        await recorder.elapsed
    }

    private func refreshLive() {
        Task {
            liveNotes = await recorder.notes
            liveMarks = await recorder.marks
        }
    }

    func addLiveNote(_ text: String, startedAt: Double?) {
        guard !text.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        Task {
            await app.act { try await recorder.note(text, startedAt: startedAt) }
            liveNotes = await recorder.notes
        }
    }

    func moveLiveNote(_ id: String, at: Double?) {
        Task {
            await app.act { try await recorder.moveNote(id, at: at) }
            liveNotes = await recorder.notes
        }
    }

    func editLiveNote(_ id: String, _ text: String) {
        Task {
            await app.act { try await recorder.editNote(id, text: text) }
            liveNotes = await recorder.notes
        }
    }

    func removeLiveMark(at: Double) {
        Task {
            await app.act { try await recorder.removeMark(at: at) }
            liveMarks = await recorder.marks
        }
    }

    func signLiveMark(at: Double, _ text: String) {
        Task {
            await app.act { try await recorder.signMark(at: at, text: text) }
            liveMarks = await recorder.marks
            liveNotes = await recorder.notes
        }
    }
}
