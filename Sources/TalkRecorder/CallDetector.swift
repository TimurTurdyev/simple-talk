#if os(macOS)
import AppKit
import CoreAudio
import Foundation

/// CoreAudio отдаёт список процессов со звуком без всяких разрешений.
extension MicUsers {
    /// Системные службы, которые слушают микрофон не ради созвона.
    static let ignored: Set<String> = [
        "com.apple.SpeechRecognitionCore", "com.apple.assistantd", "com.apple.siri", "com.apple.corespeechd",
        "com.apple.accessibility.heard", "com.apple.controlcenter", "com.apple.dictation",
    ]

    /// Приложения, которые сейчас берут звук с микрофона, кроме нас самих.
    public static func current() -> [App] {
        var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList,
                                              mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids) == noErr else { return [] }
        let me = ProcessInfo.processInfo.processIdentifier
        var seen = Set<String>()
        return ids.compactMap { id -> App? in
            guard uint32(id, kAudioProcessPropertyIsRunningInput) == 1 else { return nil }
            let pid = pid_t(uint32(id, kAudioProcessPropertyPID) ?? 0)
            guard pid != me, let bundle = string(id, kAudioProcessPropertyBundleID), !bundle.isEmpty,
                  !ignored.contains(bundle) else { return nil }
            // Помощники браузеров и мессенджеров (…helper) сводим к самому приложению.
            let app = NSRunningApplication(processIdentifier: pid)
            let owner = Self.owner(of: bundle)
            guard seen.insert(owner).inserted else { return nil }
            let name = NSRunningApplication.runningApplications(withBundleIdentifier: owner).first?.localizedName
                ?? app?.localizedName ?? owner
            return App(bundleID: owner, name: name, pid: pid)
        }
    }

    /// com.google.Chrome.helper -> com.google.Chrome, если такое приложение запущено.
    static func owner(of bundle: String) -> String {
        var parts = bundle.split(separator: ".")
        while parts.count > 2 {
            let candidate = parts.joined(separator: ".")
            if !NSRunningApplication.runningApplications(withBundleIdentifier: candidate).isEmpty { return candidate }
            parts.removeLast()
        }
        return bundle
    }

    private static func uint32(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr ? v : nil
    }

    private static func string(_ id: AudioObjectID, _ selector: AudioObjectPropertySelector) -> String? {
        var addr = AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal,
                                              mElement: kAudioObjectPropertyElementMain)
        var v: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &addr, 0, nil, &size, &v) == noErr, let s = v else { return nil }
        return s.takeRetainedValue() as String
    }
}

/// Опрашивает микрофон раз в 2 секунды и сообщает о начале и конце созвона.
@MainActor
public final class CallDetector {
    private var rule = CallRule()
    private var timer: Timer?
    private let onChange: (CallRule.Change) -> Void

    public init(onChange: @escaping (CallRule.Change) -> Void) {
        self.onChange = onChange
    }

    public func start() {
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
    }

    public func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func tick() {
        if let change = rule.update(MicUsers.current(), at: Date()) {
            onChange(change)
        }
    }
}
#endif
