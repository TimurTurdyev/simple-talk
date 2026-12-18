import AppKit
import SwiftUI
import TalkRecorder

/// Окошко в правом верхнем углу: "Zoom использует микрофон. Записать?". Не забирает фокус у созвона.
@MainActor
final class CallPrompt {
    private var panel: NSPanel?
    private var hide: Task<Void, Never>?

    func show(app: MicUsers.App, record: @escaping () -> Void) {
        close()
        let view = PromptView(app: app.name) { [weak self] go in
            if go { record() }
            self?.close()
        }
        let host = NSHostingView(rootView: view)
        host.frame.size = host.fittingSize
        let p = NSPanel(contentRect: host.frame, styleMask: [.nonactivatingPanel, .borderless], backing: .buffered, defer: false)
        p.contentView = host
        p.isFloatingPanel = true
        p.level = .statusBar
        p.backgroundColor = .clear
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if let screen = NSScreen.main?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: screen.maxX - host.frame.width - 16, y: screen.maxY - host.frame.height - 12))
        }
        p.orderFrontRegardless()
        panel = p
        // Не ответили за 30 с - значит, не нужно.
        hide = Task { [weak self] in
            try? await Task.sleep(for: .seconds(30))
            self?.close()
        }
    }

    func close() {
        hide?.cancel()
        panel?.orderOut(nil)
        panel = nil
    }
}

private struct PromptView: View {
    let app: String
    let answer: (Bool) -> Void

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: "waveform.circle.fill")
                .font(.system(size: 28))
                .foregroundStyle(Theme.recording)
            VStack(alignment: .leading, spacing: 2) {
                Text("\(app) использует микрофон").font(.headline)
                Text("Записать созвон и расшифровать?").font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 8)
            Button("Не сейчас") { answer(false) }
            Button("Записать") { answer(true) }
                .buttonStyle(.borderedProminent)
                .tint(Theme.recording)
        }
        .padding(14)
        .frame(width: 440)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
    }
}
