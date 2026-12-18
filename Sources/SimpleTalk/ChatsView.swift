import AppKit
import SwiftUI
import TalkCore
import TalkEngine

/// Низ боковой панели: выгрузка Telegram нового чата ждёт ответа, разбирать ли её.
struct ChatExportLine: View {
    @Environment(AppModel.self) private var model
    @State private var open: ChatInfo?

    var body: some View {
        let waiting = model.sources.waitingChats
        if let first = waiting.first {
            HStack(spacing: 8) {
                Label(waiting.count == 1 ? "Выгрузка Telegram: \(first.log.name)" : "Выгрузки Telegram ждут ответа: \(waiting.count)",
                      systemImage: "paperplane")
                    .lineLimit(1)
                Spacer()
                Button("Разобрать...") { open = first }.buttonStyle(.borderless)
            }
            .font(.caption)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(.bar)
            .sheet(item: $open) { ChatSheet(info: $0) { open = nil } }
        }
    }
}

/// Чат из выгрузки: кем подписать голоса, тема, куда класть текст для агента; новый - разбирать или не трогать.
struct ChatSheet: View {
    @Environment(AppModel.self) private var model
    let info: ChatInfo
    let close: () -> Void
    @State private var names: [String: String] = [:]
    @State private var topic: String?
    @State private var folder: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(info.log.name).font(.title2.weight(.semibold))
                Text(summary).foregroundStyle(.secondary)
            }
            if !info.voiceSenders.isEmpty {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Голосовые подпишутся так").font(.headline)
                    Grid(alignment: .leading, horizontalSpacing: 10, verticalSpacing: 6) {
                        ForEach(info.voiceSenders, id: \.from) { s in
                            GridRow(alignment: .top) {
                                Text(s.name).foregroundStyle(.secondary).lineLimit(1)
                                VStack(alignment: .leading, spacing: 4) {
                                    TextField("Имя", text: Binding(get: { names[s.from] ?? "" }, set: { names[s.from] = $0 }))
                                        .textFieldStyle(.roundedBorder).frame(width: 220)
                                    NameHint(name: names[s.from] ?? "", except: nil) { names[s.from] = $0 }.frame(width: 260, alignment: .leading)
                                }
                            }
                        }
                    }
                    Text("Запись голосового встанет к этому человеку, а голос запомнится. Себя подпишите \"я\".")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            LabeledContent("Тема") {
                Picker("Тема", selection: $topic) {
                    Text("Без темы").tag(String?.none)
                    ForEach(model.topics.filter { !$0.archived }) { t in Text(t.name).tag(Optional(t.id)) }
                }
                .labelsHidden().frame(width: 220)
            }
            VStack(alignment: .leading, spacing: 6) {
                LabeledContent("Текст для агента") {
                    HStack {
                        Text(folder.map(short) ?? "только в папке выгрузки").lineLimit(1).truncationMode(.middle)
                            .foregroundStyle(folder == nil ? .secondary : .primary)
                        if folder != nil { Button("Убрать") { folder = nil } }
                        Button("Выбрать...") { pick() }
                    }
                }
                Text("Вся переписка одним файлом, голосовые текстом; новые выгрузки дописываются в него сами. "
                    + "В каждой выгрузке рядом с result.json ещё ляжет chat.md с её сообщениями.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                if info.decision == .ask {
                    Button("Не трогать") { finish(.no) }
                        .help("Выгрузки этого чата приложение больше не замечает; передумать можно в настройках")
                }
                Spacer()
                Button("Отмена", action: close).keyboardShortcut(.cancelAction)
                Button(info.decision == .ask ? "Разбирать" : "Сохранить") { finish(.yes) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 480)
        .onAppear {
            names = Dictionary(info.voiceSenders.map { ($0.from, info.name($0.from, $0.name)) }, uniquingKeysWith: { a, _ in a })
            topic = info.topic
            folder = info.folder
        }
    }

    private var summary: String {
        let n = info.log.messages.count, v = info.voices
        var parts = [info.log.isPersonal ? "личный чат" : "группа",
                     "\(n) \(plural(n, "сообщение", "сообщения", "сообщений"))"]
        if let a = info.log.messages.first?.date, let b = info.log.messages.last?.date {
            parts.append(Format.date(a) == Format.date(b) ? Format.date(a) : "\(Format.date(a)) - \(Format.date(b))")
        }
        if !v.isEmpty {
            let len = v.compactMap(\.duration).reduce(0, +)
            parts.append("\(v.count) \(plural(v.count, "голосовое", "голосовых", "голосовых")) на \(Format.clock(len))")
        }
        return parts.joined(separator: " · ")
    }

    private func short(_ path: String) -> String {
        path.replacingOccurrences(of: NSHomeDirectory(), with: "~")
    }

    private func pick() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.message = "Папка, где агент будет читать переписку \"\(info.log.name)\""
        if panel.runModal() == .OK, let url = panel.url { folder = url.path }
    }

    private func finish(_ decision: ChatInfo.Decision) {
        let changed = names.filter { info.name($0.key, "") != $0.value }
        model.sources.decide(info.id, decision, names: changed, topic: .some(topic), folder: .some(folder))
        close()
    }
}

/// Настройки: слежение за выгрузками и все чаты, которые приложение видело.
struct ChatsSettings: View {
    @Environment(AppModel.self) private var model
    @State private var open: ChatInfo?

    var body: some View {
        Section {
            Toggle("Следить за выгрузками Telegram", isOn: Binding(get: { model.sources.chatWatchOn }, set: { model.sources.setChatWatch($0) }))
            ForEach(model.sources.chats) { c in
                HStack {
                    Image(systemName: c.decision == .no ? "nosign" : "paperplane").foregroundStyle(.secondary)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(c.log.name)
                        Text(status(c)).font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    switch c.decision {
                    case .ask:
                        Button("Разобрать...") { open = c }
                    case .yes:
                        Button("Показать текст") {
                            NSWorkspace.shared.activateFileViewerSelecting([model.engine.chats.textFile(c.id)])
                        }
                        Button("Настроить...") { open = c }
                    case .no:
                        Button("Разбирать") { model.sources.decide(c.id, .yes) }
                            .help("Возьмётся со следующей выгрузки этого чата")
                    }
                }
            }
        } header: {
            Text("Переписки Telegram")
        } footer: {
            Text("Выгрузите чат в Telegram Desktop (чат -> ... -> Экспорт истории чата, формат JSON, с голосовыми) - "
                + "приложение заметит её в папке \(ChatWatcher.folder.path.replacingOccurrences(of: NSHomeDirectory(), with: "~")). "
                + "Новый чат сначала спросит. Голосовые расшифруются и встанут к людям, переписка целиком ляжет текстом для агента. "
                + "Выгрузку из другого места можно перетащить в окно.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .sheet(item: $open) { ChatSheet(info: $0) { open = nil } }
    }

    private func status(_ c: ChatInfo) -> String {
        switch c.decision {
        case .ask: return "ждёт ответа"
        case .no: return "не трогать"
        case .yes:
            let n = c.log.messages.count, v = c.voices.count
            let g = c.gaps.count
            return "\(n) \(plural(n, "сообщение", "сообщения", "сообщений")), \(v) \(plural(v, "голосовое", "голосовых", "голосовых"))"
                + (g > 0 ? ", возможен пропуск между выгрузками: \(g)" : "")
                + (c.folder.map { ", текст в " + $0.replacingOccurrences(of: NSHomeDirectory(), with: "~") } ?? "")
        }
    }
}
