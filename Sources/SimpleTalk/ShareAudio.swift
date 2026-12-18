import AppKit
import SwiftUI
import TalkEngine

/// Отправить звук записи или отрывка: сжать в привычный формат и скопировать файл для чата,
/// отдать системному "Поделиться" или сохранить.
struct ShareAudio: View {
    @Environment(AppModel.self) private var model
    let record: Record
    var range: ClosedRange<Double>?
    let name: String
    /// Узкое место (инспектор): короткие подписи и значки.
    var narrow = false
    @AppStorage("shareFormat") private var format = Clip.Format.mp3.rawValue
    @State private var busy: String?
    @State private var copied = false

    private var chosen: Clip.Format { Clip.Format(rawValue: format) ?? .mp3 }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { controls }
            VStack(alignment: .leading, spacing: 6) { controls }
        }
        .disabled(!record.missing.isEmpty)
    }

    @ViewBuilder private var controls: some View {
        Picker("Формат", selection: $format) {
            ForEach(Clip.Format.allCases, id: \.rawValue) { Text($0.title).tag($0.rawValue) }
        }
        .labelsHidden()
        .fixedSize()
        .help("MP3 откроется у любого собеседника, M4A чуть меньше и чище")
        if let busy {
            ProgressView().controlSize(.small)
            Text(busy).foregroundStyle(.secondary)
        } else if narrow {
            Button { copy() } label: { Label(copied ? "Скопировано" : "Для чата", systemImage: copied ? "checkmark" : "doc.on.doc") }
                .help("Скопировать файл для чата: вставьте его через ⌘V")
            Button { share() } label: { Image(systemName: "square.and.arrow.up") }.help("Поделиться...")
            Button { save() } label: { Image(systemName: "square.and.arrow.down") }.help("Сохранить...")
        } else {
            Button(copied ? "Скопировано" : "Скопировать для чата") { copy() }
                .help("Файл попадёт в буфер обмена: вставьте его в чат через ⌘V")
            Button("Поделиться...") { share() }
            Button("Сохранить...") { save() }
        }
    }

    private func convert(_ label: String, then: @escaping @MainActor (URL) -> Void) {
        busy = label
        Task {
            defer { busy = nil }
            do {
                then(try await Clip.temporary(name: Vault.safe(name), files: record.files, range: range, format: chosen))
            } catch {
                model.fail(error)
            }
        }
    }

    private func copy() {
        convert("Сжимаю...") { url in
            Self.paste(url)
            copied = true
            Task {
                try? await Task.sleep(for: .seconds(2))
                copied = false
            }
        }
    }

    /// Файл в буфер обмена: Telegram, WhatsApp и Почта вставляют его как вложение.
    static func paste(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([url as NSURL])
    }

    private func share() {
        convert("Сжимаю...") { url in
            guard let view = NSApp.keyWindow?.contentView else { return }
            let at = view.convert(view.window?.mouseLocationOutsideOfEventStream ?? .zero, from: nil)
            NSSharingServicePicker(items: [url]).show(relativeTo: NSRect(origin: at, size: .init(width: 1, height: 1)), of: view, preferredEdge: .minY)
        }
    }

    private func save() {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = Vault.safe(name) + "." + chosen.rawValue
        panel.allowedContentTypes = [chosen == .mp3 ? .mp3 : .mpeg4Audio]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = "Сохраняю..."
        Task {
            defer { busy = nil }
            do {
                try await Clip.export(files: record.files, range: range, format: chosen, to: url)
                NSWorkspace.shared.activateFileViewerSelecting([url])
            } catch {
                model.fail(error)
            }
        }
    }
}
