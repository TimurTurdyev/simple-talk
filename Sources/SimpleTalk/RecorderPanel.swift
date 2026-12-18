import AppKit
import CoreGraphics
import SwiftUI
import TalkCore
import TalkEngine

/// Запись созвона: источник, уровни, пометки, стоп. Живёт в панели у правого края экрана.
struct RecorderPanel: View {
    @Environment(AppModel.self) private var model
    @Environment(\.openWindow) private var openWindow
    @AppStorage("recApp") private var source = ""
    @AppStorage("permissionExplained") private var explained = false
    @AppStorage("transcribeNow") private var transcribeNow = true
    @State private var apps: [(name: String, bundleID: String)] = []
    @State private var note = ""

    private var rec: RecorderStatus { model.call.rec }
    private var active: Bool { rec.state == .recording || rec.state == .paused }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if active {
                    Text(Format.clock(rec.elapsed)).font(.title3.monospacedDigit())
                }
            }

            if active {
                Meter(label: "Вы", value: rec.mic)
                Meter(label: rec.app.isEmpty ? "Собеседник" : rec.app, value: rec.system)
                if let hint = rec.hint {
                    Label(hint, systemImage: "mic.slash").font(.caption).foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                }
                HStack(spacing: 6) {
                    TextField("Пометка и Enter; время можно задать: 12:30 текст", text: $note)
                        .textFieldStyle(.field)
                        .onSubmit(addNote)
                    Button { model.call.mark() } label: { Image(systemName: "flag.fill").foregroundStyle(.orange) }
                        .help("Флажок: отметить этот момент")
                    Button { model.notesPanel?.toggle() } label: { Image(systemName: "note.text") }
                        .help("Блокнот поверх окон (⌃⌥⌘N)")
                }
                if !recent.isEmpty {
                    VStack(alignment: .leading, spacing: 3) {
                        ForEach(recent, id: \.at) { e in
                            HStack(alignment: .firstTextBaseline, spacing: 6) {
                                Text(Format.clock(e.at)).monospacedDigit().foregroundStyle(.secondary)
                                if e.flag { Image(systemName: "flag.fill").foregroundStyle(.orange) }
                                Text(e.text).lineLimit(1)
                            }
                            .font(.caption)
                        }
                    }
                }
                HStack {
                    Button(rec.state == .paused ? "Продолжить" : "Пауза") { model.call.togglePause() }
                    Spacer()
                    Button("Стоп") { model.call.stopRecording() }
                        .buttonStyle(.borderedProminent)
                        .tint(.red)
                        .help(transcribeNow ? "Остановить и расшифровать" : "Остановить; расшифровка по кнопке в записи")
                }
            } else {
                Picker("Звук собеседника", selection: $source) {
                    Text("Весь звук системы").tag("")
                    if !apps.isEmpty { Divider() }
                    ForEach(apps, id: \.bundleID) { a in Text(a.name).tag(a.bundleID) }
                    if !source.isEmpty && !apps.contains(where: { $0.bundleID == source }) {
                        Text(source).tag(source)
                    }
                }
                if !explained {
                    Text("macOS спросит разрешение \"Запись экрана и системного звука\" и доступ к микрофону. "
                        + "Видео не пишется: нужен только звук собеседника. Запись остаётся на этом Маке.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Button {
                    explained = true
                    model.call.startRecording(app: source.isEmpty ? nil : source)
                } label: {
                    Label("Начать запись", systemImage: "record.circle")
                        .frame(maxWidth: .infinity)
                }
                .buttonStyle(.borderedProminent)
                .disabled(rec.state != .idle)
                Text("⌃⌥⌘R - начать или остановить из любого приложения")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }

            if let e = rec.error {
                Text(e).font(.caption).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }

            PhoneSyncLine(compact: true)

            if let p = model.progress, let r = model.record(p.id) {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text(r.title).font(.caption).lineLimit(1)
                    if p.progress.total > 0 {
                        ProgressView(value: Double(p.progress.done), total: Double(p.progress.total)) {
                            Text(p.progress.stage).font(.caption)
                        }
                    } else {
                        Text(p.progress.stage + "...").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }

            Divider()
            HStack {
                Button("Открыть окно") {
                    openWindow(id: "main")
                    NSApp.activate()
                }
                Spacer()
                Button("Выход") { NSApp.terminate(nil) }
            }
            .buttonStyle(.borderless)
        }
        .padding(14)
        .frame(maxWidth: .infinity, alignment: .leading)
        .task { await loadApps() }
    }

    private var title: String {
        switch rec.state {
        case .idle: return "Запись созвона"
        case .starting: return "Запускаю..."
        case .recording: return "Идёт запись"
        case .paused: return "Пауза"
        case .saving: return "Сохраняю..."
        }
    }

    /// "12:30 текст" ставит пометку на названное время, иначе она встаёт на текущее.
    private func addNote() {
        var text = note.trimmingCharacters(in: .whitespaces)
        var at: Double?
        if let space = text.firstIndex(of: " "), let t = NoteLine.seconds(String(text[..<space])), text[..<space].contains(":") {
            at = t
            text = String(text[space...]).trimmingCharacters(in: .whitespaces)
        }
        model.call.addLiveNote(text, startedAt: at)
        note = ""
    }

    /// Последние три пометки и флажка: видно, что сохранилось.
    private var recent: [(at: Double, text: String, flag: Bool)] {
        let notes = model.call.liveNotes.map { (at: $0.at ?? 0, text: $0.text, flag: false) }
        let flags = model.call.liveMarks.map { (at: $0.at, text: $0.note.isEmpty ? "флажок" : $0.note, flag: true) }
        return Array((notes + flags).sorted { $0.at < $1.at }.suffix(3))
    }

    /// Список приложений требует того же разрешения, что и запись. Спрашиваем список, только если разрешение
    /// уже есть: иначе каждое открытие панели показывало бы запрос macOS.
    private func loadApps() async {
        guard CGPreflightScreenCaptureAccess() else { return }
        apps = (try? await model.call.recorder.apps()) ?? []
    }
}

struct Meter: View {
    let label: String
    let value: Float

    var body: some View {
        HStack {
            Text(label).font(.caption).frame(width: 90, alignment: .leading).lineLimit(1)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(.quaternary)
                    Capsule().fill(value > 0.9 ? Color.red : .green)
                        .frame(width: g.size.width * CGFloat(min(max(value, 0), 1)))
                }
            }
            .frame(height: 6)
        }
    }
}
