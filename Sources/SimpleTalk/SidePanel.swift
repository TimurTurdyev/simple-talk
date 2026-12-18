import AppKit
import SwiftUI
import TalkCore
import TalkEngine

/// Панель записи: выезжает от правого края экрана поверх окон, созвон остаётся на виду.
/// Значок в строке меню открывает и закрывает её; во время записи он показывает время.
@MainActor
final class SidePanel {
    static let width: CGFloat = 380
    private weak var model: AppModel?
    private var panel: NSPanel?
    private var item: NSStatusItem?

    init(model: AppModel) {
        self.model = model
        let item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.target = self
        item.button?.action = #selector(toggle)
        item.button?.imagePosition = .imageLeading
        item.button?.font = NSFont.monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        self.item = item
        watch()
    }

    /// Значок следит за записью: красная точка и время, пауза, иначе волна.
    private func watch() {
        guard let model, let button = item?.button else { return }
        withObservationTracking {
            let rec = model.call.rec
            switch rec.state {
            case .recording:
                button.image = NSImage(systemSymbolName: "record.circle.fill", accessibilityDescription: "Идёт запись")
                button.title = " " + Format.clock(rec.elapsed)
            case .paused:
                button.image = NSImage(systemSymbolName: "pause.circle", accessibilityDescription: "Пауза")
                button.title = " " + Format.clock(rec.elapsed)
            default:
                button.image = NSImage(systemSymbolName: "waveform", accessibilityDescription: "Simple Talk")
                button.title = ""
            }
        } onChange: { [weak self] in
            Task { @MainActor in self?.watch() }
        }
    }

    @objc func toggle() {
        if let panel, panel.isVisible { hide() } else { show() }
    }

    func show() {
        guard let model else { return }
        let screen = (item?.button?.window?.screen ?? NSScreen.main)?.visibleFrame ?? NSRect(x: 0, y: 0, width: 1440, height: 900)
        let p = panel ?? make(model)
        panel = p
        let end = NSRect(x: screen.maxX - Self.width, y: screen.minY, width: Self.width, height: screen.height)
        p.setFrame(end.offsetBy(dx: Self.width, dy: 0), display: false)
        p.makeKeyAndOrderFront(nil)
        NSAnimationContext.runAnimationGroup { ctx in
            ctx.duration = 0.22
            ctx.timingFunction = CAMediaTimingFunction(name: .easeOut)
            p.animator().setFrame(end, display: true)
        }
    }

    func hide() {
        guard let panel, panel.isVisible else { return }
        NSAnimationContext.runAnimationGroup({ ctx in
            ctx.duration = 0.18
            ctx.timingFunction = CAMediaTimingFunction(name: .easeIn)
            panel.animator().setFrame(panel.frame.offsetBy(dx: Self.width, dy: 0), display: true)
        }, completionHandler: { [weak self] in
            Task { @MainActor in self?.panel?.orderOut(nil) }
        })
    }

    private func make(_ model: AppModel) -> NSPanel {
        let p = EdgePanel(contentRect: NSRect(x: 0, y: 0, width: Self.width, height: 600),
                          styleMask: [.nonactivatingPanel, .borderless, .fullSizeContentView],
                          backing: .buffered, defer: false)
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.isMovable = false
        p.backgroundColor = .clear
        p.isOpaque = false
        p.hasShadow = true
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
        p.contentView = NSHostingView(rootView: SideContent(close: { [weak self] in self?.hide() }).environment(model).tint(Theme.ink))
        return p
    }
}

/// Панель без рамки сама по себе не принимает клавиатуру; созвон при этом остаётся активным приложением.
private final class EdgePanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

private struct SideContent: View {
    @Environment(AppModel.self) private var model
    let close: () -> Void

    private var recording: Bool { model.call.rec.state == .recording || model.call.rec.state == .paused }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button(action: close) { Image(systemName: "xmark").font(.caption.weight(.semibold)) }
                    .buttonStyle(.borderless).foregroundStyle(.secondary)
                    .keyboardShortcut(.escape, modifiers: [])
                    .help("Закрыть панель (Esc)")
            }
            .padding(.top, 10)
            .padding(.horizontal, 14)
            RecorderPanel()
            if recording {
                Divider().padding(.horizontal, 14)
                Notebook(compact: true)
            }
            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(.regularMaterial)
        .clipShape(.rect(topLeadingRadius: 12, bottomLeadingRadius: 12))
    }
}
