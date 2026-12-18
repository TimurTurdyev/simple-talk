import Foundation
import TalkEngine

/// Созвон в другом приложении без приложения Мака (Windows): по микрофону замечает начало и конец, по настройке
/// сам начинает запись или сообщает окну событием detected, а запись такого созвона останавливает вместе с ним.
public actor CallWatch {
    private let recorder: CallRecorder
    private let bus: EventBus
    /// ask, auto или off - как autoRecord в настройках.
    private let mode: @Sendable () -> String
    private let transcribeNow: @Sendable () -> Bool
    private let users: @Sendable () -> [MicUsers.App]
    private var rule = CallRule()
    /// Чей созвон пишем: запись кончится сама, когда приложение отпустит микрофон.
    private var recording: String?
    private var loop: Task<Void, Never>?

    public init(recorder: CallRecorder, bus: EventBus, mode: @escaping @Sendable () -> String,
                transcribeNow: @escaping @Sendable () -> Bool, users: @escaping @Sendable () -> [MicUsers.App]) {
        self.recorder = recorder
        self.bus = bus
        self.mode = mode
        self.transcribeNow = transcribeNow
        self.users = users
    }

    public func start(every: Duration = .seconds(2)) {
        guard loop == nil else { return }
        loop = Task {
            while !Task.isCancelled {
                await tick()
                try? await Task.sleep(for: every)
            }
        }
    }

    public func stop() {
        loop?.cancel()
        loop = nil
    }

    func tick(at now: Date = Date()) async {
        guard mode() != "off" else {
            rule = CallRule()
            return
        }
        guard let change = rule.update(users(), at: now) else { return }
        switch change {
        case .started(let a):
            guard await recorder.current.state == .idle else { return }
            var started = false
            if mode() == "auto" {
                do {
                    try await record(a.bundleID)
                    started = true
                } catch {
                    Log.error("запись созвона", error)
                }
            }
            bus.publish(Event(kind: .detected, detected: DetectedCall(app: a.bundleID, name: a.name, active: true, recording: started)))
        case .ended(let a):
            var saved: String?
            if recording == a.bundleID {
                recording = nil
                let state = await recorder.current.state
                if state == .recording || state == .paused {
                    saved = try? await recorder.stop(transcribe: transcribeNow()).record?.id
                }
            }
            bus.publish(Event(kind: .detected, detected: DetectedCall(app: a.bundleID, name: a.name, active: false, record: saved)))
        }
    }

    /// app - id замеченного созвона из события detected: запись подпишется его названием и кончится вместе с ним.
    public func record(_ app: String?) async throws {
        if let a = rule.call, app == a.bundleID {
            // Звук только программы созвона: уведомления и музыка в "собеседника" не попадут.
            try await recorder.start(app: "pid:\(a.pid)", label: a.name)
            recording = a.bundleID
        } else {
            try await recorder.start(app: app)
            recording = nil
        }
    }
}
