import SwiftUI
import TalkCore
import TalkEngine

/// Лента-знак: две дорожки с репликами; в пустых разделах - заглушка, в окне записи - живая.
struct LaneMark: View {
    var opacity: Double = 1

    var body: some View {
        Canvas { ctx, size in
            let lanes: [(CGFloat, [(CGFloat, CGFloat)], Color)] = [
                (0, [(0, 0.22), (0.30, 0.38), (0.58, 0.80)], Theme.voices[0]),
                (20, [(0.24, 0.29), (0.40, 0.56), (0.82, 1)], Theme.voices[1]),
            ]
            for (y, spans, color) in lanes {
                ctx.fill(Path(CGRect(x: 0, y: y + 5, width: size.width, height: 2)), with: .color(.secondary.opacity(0.15)))
                for (a, b) in spans {
                    ctx.fill(Path(roundedRect: CGRect(x: a * size.width, y: y, width: (b - a) * size.width, height: 12), cornerRadius: 4),
                             with: .color(color.opacity(opacity)))
                }
            }
        }
        .frame(height: 32)
        .accessibilityHidden(true)
    }
}

/// Пустой раздел: лента-заглушка, что здесь появится и откуда, и одно действие.
struct EmptyState<Action: View>: View {
    let title: String
    let text: String
    @ViewBuilder var action: () -> Action

    init(_ title: String, _ text: String, @ViewBuilder action: @escaping () -> Action = { EmptyView() }) {
        self.title = title
        self.text = text
        self.action = action
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            LaneMark(opacity: 0.35).frame(maxWidth: 260)
            Text(title).font(.system(size: 17, weight: .semibold))
            Text(text).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            action()
        }
        .frame(maxWidth: 460, alignment: .leading)
        .padding(.vertical, 12)
    }
}

/// Быстрый переход (⌘K): записи, люди, разделы и вопрос помощнику из одного поля.
struct QuickOpen: View {
    @Environment(AppModel.self) private var model
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var pick = 0
    @FocusState private var focused: Bool

    struct Item: Identifiable {
        var id: String
        var icon: String
        var title: String
        var detail: String
        var go: () -> Void
    }

    private var items: [Item] {
        let q = query.trimmingCharacters(in: .whitespaces)
        var out: [Item] = []
        let sections: [(String, String, String)] = [("Обзор", "square.grid.2x2", Nav.overview), ("Спросить", "text.bubble", Nav.ask),
                                                    ("Задачи", "checklist", Nav.promises), ("Люди", "person.2", Nav.people),
                                                    ("Календарь", "calendar", Nav.calendar), ("Итоги недели", "text.badge.checkmark", Nav.week)]
        for (t, icon, tag) in sections where q.isEmpty || t.localizedCaseInsensitiveContains(q) {
            out.append(Item(id: tag, icon: icon, title: t, detail: "раздел") { model.selection = tag })
        }
        for p in model.people where !q.isEmpty && p.name.localizedCaseInsensitiveContains(q) {
            out.append(Item(id: "p" + p.name, icon: "person.crop.circle", title: p.name,
                            detail: "\(p.records.count) \(plural(p.records.count, "разговор", "разговора", "разговоров"))") {
                model.selection = Nav.person(p.name)
            })
        }
        let found = model.search(q)
        for r in model.records where found?.contains(r.id) ?? true {
            out.append(Item(id: r.id, icon: "waveform", title: r.title, detail: Theme.when(r.recorded)) { model.selection = r.id })
            if out.count > 14 { break }
        }
        if q.count > 3 {
            out.append(Item(id: "ask", icon: "sparkles", title: "Спросить: \(q)", detail: "помощник ответит по всем разговорам") {
                model.selection = Nav.ask
                model.helper.ask(q)
            })
        }
        return out
    }

    var body: some View {
        let list = items
        VStack(spacing: 0) {
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Запись, человек или вопрос", text: $query)
                    .textFieldStyle(.plain)
                    .font(.system(size: 18))
                    .focused($focused)
                    .onSubmit { open(list) }
                    .onChange(of: query) { pick = 0 }
            }
            .padding(16)
            Divider()
            ScrollViewReader { proxy in
                ScrollView {
                    LazyVStack(spacing: 2) {
                        ForEach(Array(list.enumerated()), id: \.element.id) { i, item in
                            HStack(spacing: 12) {
                                Image(systemName: item.icon).frame(width: 20).foregroundStyle(i == pick ? .white : Theme.ink)
                                Text(item.title).lineLimit(1)
                                Spacer()
                                Text(item.detail).font(.caption).foregroundStyle(i == pick ? .white.opacity(0.8) : .secondary)
                            }
                            .padding(.horizontal, 12)
                            .padding(.vertical, 8)
                            .foregroundStyle(i == pick ? .white : .primary)
                            .background(i == pick ? Theme.ink : .clear, in: .rect(cornerRadius: 7))
                            .contentShape(.rect)
                            .onTapGesture { pick = i; open(list) }
                            .id(i)
                        }
                    }
                    .padding(8)
                }
                .onChange(of: pick) { _, p in proxy.scrollTo(p) }
            }
            .frame(height: 340)
        }
        .frame(width: 560)
        .onAppear { focused = true }
        .onKeyPress(.downArrow) { pick = min(pick + 1, max(list.count - 1, 0)); return .handled }
        .onKeyPress(.upArrow) { pick = max(pick - 1, 0); return .handled }
        .onKeyPress(.escape) { dismiss(); return .handled }
    }

    private func open(_ list: [Item]) {
        guard list.indices.contains(pick) else { return }
        list[pick].go()
        dismiss()
    }
}

/// Идущая запись в окне: две дорожки растут по уровням микрофона и собеседника, время, пауза, отметки.
struct LiveRecordingView: View {
    @Environment(AppModel.self) private var model
    @AppStorage("transcribeNow") private var transcribeNow = true

    var body: some View {
        let rec = model.call.rec
        VStack(alignment: .leading, spacing: 28) {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 10) {
                        Circle().fill(Theme.recording).frame(width: 12, height: 12).opacity(rec.state == .paused ? 0.35 : 1)
                        Text(rec.state == .paused ? "Пауза" : rec.state == .saving ? "Сохраняю запись" : "Идёт запись")
                            .font(Theme.headline)
                    }
                    Text(rec.app.isEmpty ? "микрофон и весь звук системы" : "микрофон и \(rec.app)").foregroundStyle(.secondary)
                }
                Spacer()
                Text(Format.clock(rec.elapsed)).font(.system(size: 44, weight: .light).monospacedDigit())
            }
            LiveLanes(levels: model.call.levels)
                .frame(height: 84)
            HStack(spacing: 18) {
                Label("Вы", systemImage: "circle.fill").foregroundStyle(Theme.voices[0])
                Label(rec.app.isEmpty ? "Собеседник" : rec.app, systemImage: "circle.fill").foregroundStyle(Theme.voices[1])
            }
            .font(.callout)
            .labelStyle(DotLabel())
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    SectionTitle("Пометки", count: model.call.liveNotes.count + model.call.liveMarks.count == 0 ? nil
                                 : model.call.liveNotes.count + model.call.liveMarks.count)
                    Spacer()
                    Button { model.notesPanel?.toggle() } label: { Label("Поверх окон", systemImage: "macwindow.on.rectangle") }
                        .help("Плавающий блокнот поверх созвона (⌃⌥⌘N)")
                }
                .buttonStyle(.borderless)
                Notebook()
                    .frame(minHeight: 180, maxHeight: 320)
            }
            HStack {
                Button(rec.state == .paused ? "Продолжить" : "Пауза") { model.call.togglePause() }
                    .controlSize(.large)
                Spacer()
                Button { model.call.stopRecording() } label: {
                    Label(transcribeNow ? "Стоп и расшифровать" : "Стоп", systemImage: "stop.fill")
                }
                    .controlSize(.large)
                    .buttonStyle(.borderedProminent)
                    .tint(Theme.recording)
            }
        }
        .frame(maxWidth: 720)
        .padding(48)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    }

}

struct DotLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 6) {
            configuration.icon.font(.system(size: 8))
            configuration.title.foregroundStyle(.secondary)
        }
    }
}

/// Две дорожки по уровням звука: где громче порога - реплика. Новое справа, старое уезжает влево.
struct LiveLanes: View {
    let levels: [(mic: Float, sys: Float)]

    var body: some View {
        Canvas { ctx, size in
            let laneH = (size.height - 16) / 2
            for (i, y) in [CGFloat(0), laneH + 16].enumerated() {
                ctx.fill(Path(CGRect(x: 0, y: y + laneH / 2 - 1, width: size.width, height: 2)), with: .color(.secondary.opacity(0.15)))
                let color = Theme.voices[i]
                let step: CGFloat = 3
                let count = Int(size.width / step)
                let tail = levels.suffix(count * 3)
                // По три замера на столбик: 10 замеров в секунду, столбик - 0.3 с.
                let cols = stride(from: 0, to: tail.count, by: 3).map { k -> Float in
                    let chunk = tail.dropFirst(k).prefix(3)
                    return chunk.map { i == 0 ? $0.mic : $0.sys }.max() ?? 0
                }
                let x0 = size.width - CGFloat(cols.count) * step
                for (k, v) in cols.enumerated() where v > 0.02 {
                    let h = max(6, min(laneH, CGFloat(v).squareRoot() * laneH))
                    ctx.fill(Path(roundedRect: CGRect(x: x0 + CGFloat(k) * step, y: y + (laneH - h) / 2, width: step - 0.8, height: h),
                                  cornerRadius: 1.2), with: .color(color))
                }
            }
        }
        .accessibilityLabel("Уровни звука: вы и собеседник")
    }
}
