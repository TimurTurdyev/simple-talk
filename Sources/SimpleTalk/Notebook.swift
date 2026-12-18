import AppKit
import SwiftUI
import TalkCore
import TalkEngine

/// Блокнот созвона: пометки и флажки по времени записи. Время пометки берётся в момент, когда начали печатать,
/// а не когда нажали Enter: пометку пишут вдогонку сказанному.
struct Notebook: View {
    @Environment(AppModel.self) private var model
    var compact = false
    @State private var draft = ""
    @State private var startedAt: Double?
    /// Только что поставленный флажок: пару секунд рядом с полем видно "Подписать".
    @State private var fresh: Mark?
    @State private var signing = false
    @FocusState private var focused: Bool

    private enum Entry: Identifiable {
        case note(Note)
        case flag(Mark)

        var at: Double {
            switch self {
            case .note(let n): n.at ?? 0
            case .flag(let m): m.at
            }
        }

        var id: String {
            switch self {
            case .note(let n): n.id
            case .flag(let m): "flag-\(m.at)"
            }
        }
    }

    private var entries: [Entry] {
        (model.call.liveNotes.map(Entry.note) + model.call.liveMarks.map(Entry.flag)).sorted { $0.at < $1.at }
    }

    var body: some View {
        let entries = entries
        VStack(alignment: .leading, spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 6) {
                        if entries.isEmpty {
                            Text("Флажок отмечает момент, подписать его можно сразу или потом. "
                                + "Или пишите коротко: \"цена?\", \"сроки уточнить\" - строка встанет в расшифровку на своё время.")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                        ForEach(entries) { e in
                            switch e {
                            case .note(let n):
                                NoteLine(note: n, move: { model.call.moveLiveNote(n.id, at: $0) }) { model.call.editLiveNote(n.id, $0) }.id(e.id)
                            case .flag(let m):
                                FlagLine(mark: m, sign: { model.call.signLiveMark(at: m.at, $0) }, remove: { model.call.removeLiveMark(at: m.at) })
                                    .id(e.id)
                            }
                        }
                    }
                    .padding(compact ? 12 : 0)
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .onChange(of: entries.count) { proxy.scrollTo(entries.last?.id, anchor: .bottom) }
            }
            if let m = fresh {
                HStack(spacing: 8) {
                    Image(systemName: "flag.fill").foregroundStyle(.orange)
                    Text("Отметка · \(Format.clock(m.at))").font(.callout.monospacedDigit())
                    Spacer()
                    Button("Подписать") { signing = true }
                        .buttonStyle(.borderless)
                        .popover(isPresented: $signing) {
                            NamePopover(title: "Подпись к отметке \(Format.clock(m.at))", name: "",
                                        hint: "С подписью отметка встанет в расшифровку текстом на этом месте.", placeholder: "Что здесь",
                                        save: { model.call.signLiveMark(at: m.at, $0); signing = false; fresh = nil },
                                        cancel: { signing = false; fresh = nil })
                        }
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(Color.orange.opacity(0.12), in: .rect(cornerRadius: 9))
                .padding(compact ? 10 : 0)
                .padding(.top, compact ? 0 : 8)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            HStack(spacing: 8) {
                Text(startedAt.map(Format.clock) ?? "   ")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
                TextField("Пометка и Enter", text: $draft)
                    .textFieldStyle(.plain)
                    .font(Theme.voice(15))
                    .focused($focused)
                    .onSubmit(add)
                    .onChange(of: draft) { old, new in
                        if old.isEmpty && !new.isEmpty {
                            Task { startedAt = await model.call.recordingTime() }
                        } else if new.isEmpty {
                            startedAt = nil
                        }
                    }
                Button { model.call.mark() } label: { Image(systemName: "flag.fill") }
                    .buttonStyle(.borderless)
                    .foregroundStyle(.orange)
                    .help("Флажок: отметить этот момент без текста")
            }
            .padding(10)
            .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 10))
            .padding(compact ? 10 : 0)
            .padding(.top, compact ? 0 : 10)
        }
        .animation(.easeOut(duration: 0.2), value: fresh?.at)
        .onChange(of: model.call.liveMarks.count) { old, new in
            guard new > old, let m = model.call.liveMarks.max(by: { $0.at < $1.at }) else { return }
            fresh = m
            Task {
                try? await Task.sleep(for: .seconds(4))
                // Пока открыто окошко подписи, подсказку не убираем.
                if fresh?.at == m.at && !signing { fresh = nil }
            }
        }
        // Окно сначала должно стать ключевым, поэтому фокус - следующим проходом.
        .onAppear { DispatchQueue.main.async { focused = true } }
        .onChange(of: model.call.notesFocus) { DispatchQueue.main.async { focused = true } }
    }

    private func add() {
        model.call.addLiveNote(draft, startedAt: startedAt)
        draft = ""
        startedAt = nil
        focused = true
    }
}

/// Флажок в блокноте: время и подпись. Подписать - и он станет пометкой на том же месте; удалить, если поставлен зря.
struct FlagLine: View {
    let mark: Mark
    let sign: (String) -> Void
    let remove: () -> Void
    @State private var hover = false
    @State private var signing = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(Format.clock(mark.at))
                .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
            Button { signing = true } label: {
                // Значок по содержимому, как на телефоне: без текста - флажок, с текстом - заметка.
                Label(mark.note.isEmpty ? "флажок" : mark.note, systemImage: mark.note.isEmpty ? "flag.fill" : "pencil.line")
                    .font(.callout)
                    .foregroundStyle(mark.note.isEmpty ? AnyShapeStyle(.orange) : AnyShapeStyle(Theme.ink))
            }
            .buttonStyle(.plain)
            .help("Подписать флажок")
            .popover(isPresented: $signing) {
                NamePopover(title: "Подпись к флажку \(Format.clock(mark.at))", name: mark.note,
                            hint: "С подписью флажок станет пометкой на этом месте записи.", placeholder: "Что здесь",
                            save: { sign($0); signing = false }, cancel: { signing = false })
            }
            Spacer(minLength: 0)
            if hover {
                Button(action: remove) { Image(systemName: "trash") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Убрать флажок")
            }
        }
        .onHover { hover = $0 }
        .contextMenu {
            Button("Подписать...") { signing = true }
            Button("Убрать флажок", role: .destructive, action: remove)
        }
    }
}

/// Строка пометки: время слева, текст правится по клику; пустой текст удаляет пометку.
struct NoteLine: View {
    let note: Note
    var toTask: (() -> Void)?
    /// Перенос на другую секунду; nil - время у пометки не правится.
    var move: ((Double?) -> Void)?
    let save: (String) -> Void
    @State private var text = ""
    @State private var clock = ""
    @State private var hover = false
    @FocusState private var focused: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            if move != nil {
                TextField("--:--", text: $clock)
                    .textFieldStyle(.plain)
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing).frame(width: 38)
                    .onSubmit(moveTo)
                    .help("Время пометки: впишите 12:30 или сотрите, чтобы пометка была без времени")
            } else {
                Text(note.at.map(Format.clock) ?? "")
                    .font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 38, alignment: .trailing)
            }
            Image(systemName: "pencil.line").font(.callout).foregroundStyle(Theme.ink)
            TextField("", text: $text, axis: .vertical)
                .textFieldStyle(.plain)
                .font(Theme.voice(15))
                .focused($focused)
                .onSubmit { save(text) }
                .onChange(of: focused) { _, f in if !f && text != note.text { save(text) } }
            if hover {
                Button { save("") } label: { Image(systemName: "trash") }
                    .buttonStyle(.borderless).foregroundStyle(.secondary).help("Удалить пометку")
            }
        }
        .onHover { hover = $0 }
        .onAppear {
            text = note.text
            clock = note.at.map(Format.clock) ?? ""
        }
        .onChange(of: note.at) { _, at in clock = at.map(Format.clock) ?? "" }
        .contextMenu {
            if let toTask { Button("Сделать задачей", action: toTask) }
            Button("Удалить пометку", role: .destructive) { save("") }
        }
    }

    private func moveTo() {
        let t = clock.trimmingCharacters(in: .whitespaces)
        if t.isEmpty {
            move?(nil)
        } else if let at = Self.seconds(t) {
            move?(at)
        } else {
            clock = note.at.map(Format.clock) ?? ""
        }
    }

    /// "12:30" или "1:02:03" -> секунды; непонятное - nil.
    static func seconds(_ s: String) -> Double? {
        let parts = s.split(separator: ":").map { Double($0.trimmingCharacters(in: .whitespaces)) }
        guard !parts.isEmpty, parts.count <= 3, parts.allSatisfy({ $0 != nil }) else { return nil }
        return parts.reduce(0) { $0 * 60 + $1! }
    }
}

/// Панель, которая принимает клавиатуру, не делая приложение активным: созвон остаётся на переднем плане.
private final class KeyPanel: NSPanel {
    override var canBecomeKey: Bool { true }
}

/// Плавающий блокнот поверх созвона (⌃⌥⌘N).
@MainActor
final class NotesPanel {
    private var panel: NSPanel?
    private weak var model: AppModel?

    init(model: AppModel) {
        self.model = model
    }

    func toggle() {
        if let panel, panel.isVisible {
            panel.orderOut(nil)
            return
        }
        guard let model else { return }
        let p = panel ?? make(model)
        panel = p
        p.makeKeyAndOrderFront(nil)
        model.call.notesFocus += 1
    }

    private func make(_ model: AppModel) -> NSPanel {
        let p = KeyPanel(contentRect: NSRect(x: 0, y: 0, width: 360, height: 400),
                         styleMask: [.titled, .closable, .resizable, .fullSizeContentView, .nonactivatingPanel],
                         backing: .buffered, defer: false)
        p.title = "Пометки"
        p.titleVisibility = .hidden
        p.titlebarAppearsTransparent = true
        p.isMovableByWindowBackground = true
        p.isFloatingPanel = true
        p.becomesKeyOnlyIfNeeded = false
        p.level = .floating
        p.hidesOnDeactivate = false
        p.isReleasedWhenClosed = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        p.contentView = NSHostingView(rootView: PanelContent().environment(model).tint(Theme.ink))
        if let screen = NSScreen.main?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: screen.maxX - 380, y: screen.minY + 80))
        }
        return p
    }

    private struct PanelContent: View {
        @Environment(AppModel.self) private var model

        var body: some View {
            if model.call.rec.state == .recording || model.call.rec.state == .paused {
                VStack(spacing: 0) {
                    HStack(spacing: 8) {
                        Circle().fill(Theme.recording).frame(width: 8, height: 8).opacity(model.call.rec.state == .paused ? 0.4 : 1)
                        Text(Format.clock(model.call.rec.elapsed)).font(.title3.monospacedDigit())
                        Text(model.call.rec.state == .paused ? "пауза" : model.call.rec.app.isEmpty ? "весь звук" : model.call.rec.app)
                            .foregroundStyle(.secondary).lineLimit(1)
                        Spacer()
                    }
                    .padding(.leading, 76)
                    .padding(.trailing, 14)
                    .frame(height: 28)
                    Divider()
                    Notebook(compact: true)
                }
            } else {
                VStack(spacing: 12) {
                    Text("Запись не идёт").font(.headline)
                    Text("Пометки привязываются ко времени записи. Начните запись - и пишите сюда по ходу созвона.")
                        .multilineTextAlignment(.center).foregroundStyle(.secondary)
                    Button("Записать созвон") { model.call.startRecording(app: UserDefaults.standard.string(forKey: "recApp")) }
                        .buttonStyle(.borderedProminent)
                }
                .padding(24)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
    }
}

/// Пометки на полях расшифровки: под репликой, которая звучала, когда пометку писали; ниже - что дописал помощник.
struct MarginNotes: View {
    let notes: [Note]
    let seek: (Double) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(notes) { n in
                Button { if let at = n.at { seek(at) } } label: {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: "pencil.line").font(.caption)
                            Text(n.text).font(.system(size: 13, weight: .medium))
                        }
                        .foregroundStyle(Theme.ink)
                        if let e = n.enhanced, !e.isEmpty {
                            Text(e).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                        }
                    }
                    .padding(.horizontal, 10)
                    .padding(.vertical, 7)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Theme.ink.opacity(0.06), in: .rect(cornerRadius: 8))
                    .contentShape(.rect)
                }
                .buttonStyle(.plain)
                .help(n.at.map { "Пометка в \(Format.clock($0)) - слушать с этого места" } ?? "")
            }
        }
        .padding(.leading, 70)
        .padding(.trailing, 10)
        .padding(.bottom, 6)
    }
}

/// Заметки в инспекторе записи: все пометки списком, добавить новую, дописать заново.
struct RecordNotes: View {
    @Environment(AppModel.self) private var model
    let record: Record
    let player: Player
    @State private var draft = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                SectionTitle("Заметки", count: record.notes.isEmpty ? nil : record.notes.count)
                Spacer()
                if model.helper.enhancing.contains(record.id) {
                    ProgressView().controlSize(.small)
                } else if record.notes.contains(where: { $0.at != nil }) {
                    Button("Дописать") { model.helper.enhance(record.id) }
                        .buttonStyle(.plain).foregroundStyle(Theme.ink)
                        .help("Помощник допишет пометки по тому, что прозвучало рядом с ними")
                }
            }
            ForEach(record.notes) { n in
                NoteLine(note: n, toTask: { model.addTodo(n.text, record: record.id, at: n.at) },
                         move: { model.moveNote(record.id, note: n.id, at: $0) }) {
                    model.editNote(record.id, note: n.id, $0)
                }
            }
            TextField(player.time > 0 ? "Заметка к \(Format.clock(player.time))" : "Заметка", text: $draft)
                .textFieldStyle(.field)
                .onSubmit {
                    model.addNote(record.id, draft, at: player.time > 0 ? player.time : nil)
                    draft = ""
                }
        }
    }
}
