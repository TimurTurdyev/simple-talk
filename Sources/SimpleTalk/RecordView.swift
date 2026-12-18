import AppKit
import SwiftUI
import TalkCore
import TalkEngine
import UniformTypeIdentifiers

/// Страница записи: посередине разговор как документ, внизу плеер с лентой голосов, справа инспектор.
struct RecordView: View {
    @Environment(AppModel.self) private var model
    let record: Record

    /// Карточка этой записи: по ней название, речь и обещания считаются так же, как в списках.
    private var card: RecordCard { model.record(record.id) ?? RecordCard(record) }
    @State private var player: Player
    @State private var editing: Reply?
    @State private var sharing: Reply?
    @State private var compressing = false
    @State private var searching = false
    @State private var title: String
    @State private var d: Derived
    /// Реплики со словами из поиска по порядку.
    @State private var found: [Int] = []
    @AppStorage("inspector") private var inspector = true
    /// Узкое окно: инспектор прячется сам, чтобы разговору осталась читаемая колонка; открыть его можно кнопкой.
    @State private var narrow = false
    @State private var narrowOpen = false
    /// Настоящая ширина инспектора: его растягивают шире 350, и окно на границе считалось то узким, то широким.
    @State private var inspectorWidth: CGFloat = 350

    private var inspectorShown: Bool { inspector && (!narrow || narrowOpen) }

    private func toggleInspector() {
        if narrow {
            narrowOpen = !inspectorShown
            if narrowOpen { inspector = true }
        } else {
            inspector.toggle()
        }
    }

    init(record: Record) {
        self.record = record
        _player = State(initialValue: Player(files: record.files))
        _title = State(initialValue: record.title)
        _d = State(initialValue: Derived(record))
    }

    /// Всё, что выводится из записи. Тело страницы пересчитывается с каждым тиком плеера,
    /// поэтому считаем один раз на изменение записи.
    struct Derived {
        let view: Transcript
        let replies: [Reply]
        let palette: VoicePalette
        /// Флажки перед репликой, которая звучала в тот момент; как и пометки, без реплик - отдельным списком.
        let marks: [Int: [Mark]]
        let margin: [Int: [Note]]
        let shares: [String: Double]
        let missing: [String]
        /// Метки голосов с учётом правок, по порядку появления.
        let voices: [String]
        /// Где прозвучали договорённости и открытые вопросы выжимки.
        let summaryAt: [String: Double]

        init(_ r: Record) {
            view = r.view
            replies = Format.replies(view.segments)
            let summary = view.summary
            let items = ["Договорились", Summary.maybeAgreed, "Не решили"].flatMap { Summary.section(summary, $0) }
            let at = Summary.times(items, in: replies, of: view.segments)
            summaryAt = Dictionary(zip(items, at).compactMap { i, t in t.map { (i, $0) } }, uniquingKeysWith: { a, _ in a })
            palette = VoicePalette(view.segments, me: r.names["я"])
            var marks: [Int: [Mark]] = [:]
            if !replies.isEmpty {
                for m in view.marks { marks[replies.lastIndex { $0.start <= m.at } ?? 0, default: []].append(m) }
            }
            self.marks = marks
            margin = Notes.place(r.notes, in: replies)
            shares = Dictionary(talkTime(view.segments).map { ($0.speaker, $0.seconds) }, uniquingKeysWith: +)
            missing = r.missing
            var seen = Set<String>()
            voices = (r.result?.segments ?? []).indices.compactMap { i in
                let v = r.edits[String(i)]?.speaker ?? r.result?.segments[i].speaker ?? ""
                return v.isEmpty || !seen.insert(v).inserted ? nil : v
            }
        }
    }

    private var view: Transcript { d.view }
    private var replies: [Reply] { d.replies }
    private var palette: VoicePalette { d.palette }

    var body: some View {
        VStack(spacing: 0) {
            document
            if record.result != nil {
                PlayerBar(player: player, segments: view.segments, marks: view.marks,
                          duration: view.duration, palette: palette)
                    .disabled(!d.missing.isEmpty)
            }
        }
        .onChange(of: record) { _, r in
            d = Derived(r)
            found = locate(model.query)
        }
        .task(id: model.query) { found = locate(model.query) }
        .onDisappear { player.stop() }
        .task(id: model.pendingSeek?.at) {
            if let p = model.pendingSeek, p.id == record.id {
                player.seek(max(0, p.at - 1))
                model.pendingSeek = nil
            }
        }
        .sheet(item: $sharing) { r in
            let i = replies.firstIndex(of: r) ?? 0
            ShareClipSheet(record: record, replies: replies, from: i, to: min(i + 2, replies.count - 1))
        }
        .sheet(item: $editing) { r in
            EditReplySheet(reply: r, voices: voices, names: record.names, current: rawSpeaker(r.first)) { text, speaker in
                model.edit(record.id, reply: r, text: text, speaker: speaker)
            }
        }
        .toolbar { toolbar }
        .navigationTitle(model.title(card))
        .navigationSubtitle(Theme.when(record.recorded))
        // Открытый кнопкой не сбрасываем: после нажатия в инспекторе ширины на миг меняются, и он закрывался.
        .onGeometryChange(for: Bool.self) { $0.size.width + (inspectorShown ? inspectorWidth : 0) < 900 } action: { narrow = $0 }
        .inspector(isPresented: Binding(get: { inspectorShown }, set: { v in
            if !v { if narrow { narrowOpen = false } else { inspector = false } }
        })) {
            RecordInspector(record: record, derived: d, voices: voices, player: player)
                .inspectorColumnWidth(min: 300, ideal: 350, max: 460)
                .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { inspectorWidth = $0 }
        }
    }

    // MARK: документ

    private var document: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: 0) {
                    TextField("Название", text: $title, axis: .vertical)
                        .textFieldStyle(.plain)
                        .font(Theme.title)
                        // У звонка без своего названия - имя номера, а не "Входящий +7...".
                        .onAppear { title = model.title(card) }
                        .onSubmit { model.retitle(record.id, title) }
                    Text(info)
                        .foregroundStyle(.secondary)
                        .padding(.top, 4)
                        .padding(.bottom, 16)
                    notices
                    if record.status == .done {
                        if replies.isEmpty {
                            unplaced
                        } else {
                            transcript(proxy)
                        }
                    }
                }
                .frame(maxWidth: 700, alignment: .leading)
                .padding(.horizontal, 36)
                .padding(.top, 14)
                .padding(.bottom, 32)
                .frame(maxWidth: .infinity)
            }
            .background(KeyCatcher { key in
                switch key {
                case .space: player.toggle()
                case .left: player.skip(-5)
                case .right: player.skip(5)
                case .down: step(1, proxy)
                case .up: step(-1, proxy)
                case .enter: if let i = currentIndex { editing = replies[i] }
                }
            })
        }
    }

    private var currentIndex: Int? {
        player.time > 0 ? replies.lastIndex { $0.start <= player.time + 0.05 } : nil
    }

    /// К соседней реплике: звук с её начала, страница к ней.
    private func step(_ d: Int, _ proxy: ScrollViewProxy) {
        guard !replies.isEmpty else { return }
        let i = min(max((currentIndex ?? -1) + d, 0), replies.count - 1)
        player.seek(replies[i].start, play: player.playing)
        withAnimation { proxy.scrollTo(i, anchor: .center) }
    }

    private var info: String {
        var parts = [Theme.when(record.recorded)]
        if let d = record.result?.duration { parts.append(spoken(d)) }
        if let m = record.meta, m.isCall {
            parts.append(m.direction == "call" ? (m.number.isEmpty ? "звонок" : "звонок с " + Theme.phone(m.number))
                         : (m.direction == "in" ? "входящий от " : "исходящий на ") + Theme.phone(m.number))
        }
        if let m = record.meta, !m.isCall { parts.append("диктофон телефона") }
        if let c = record.chat { parts.append("голосовое из Telegram, " + (model.engine.chats.get(c.chat)?.log.name ?? "чат")) }
        if record.meta?.incomplete == true { parts.append("запись оборвалась") }
        if record.settings.stereo { parts.append("своя запись созвона") }
        return parts.joined(separator: "  ·  ")
    }

    @ViewBuilder
    private var notices: some View {
        if !d.missing.isEmpty {
            Notice(text: searching ? "Ищу файл записи на Маке..." : "Файл записи не найден ни на старом месте, ни поиском по имени",
                   icon: "questionmark.folder") {
                Button("Найти файл...") { locate() }
            }
            .task(id: record.id) {
                searching = true
                await model.engine.findMoved(record.id)
                searching = false
            }
        }
        switch record.status {
        case .queued:
            Notice(text: "В очереди на расшифровку", icon: "clock") {
                Button("Убрать из очереди") { model.cancel(record.id) }
            }
        case .running:
            let p = model.progress?.id == record.id ? model.progress?.progress : nil
            VStack(alignment: .leading, spacing: 10) {
                Text(p?.stage.capitalizedFirst ?? "Готовлю").font(.headline)
                if let p, p.total > 0 {
                    ProgressView(value: Double(p.done), total: Double(p.total))
                    Text("\(p.done) из \(p.total) кусков").font(.caption).foregroundStyle(.secondary)
                } else {
                    ProgressView().progressViewStyle(.linear)
                }
                Button("Остановить") { model.cancel(record.id) }.padding(.top, 4)
            }
            .padding(18)
            .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
        case .failed:
            Notice(text: record.error ?? "Расшифровка не удалась", icon: "exclamationmark.triangle") {
                Button("Расшифровать заново") { model.retry(record.id) }
            }
        case .canceled:
            Notice(text: "Запись сохранена, расшифровки пока нет", icon: "waveform") {
                Button("Расшифровать") { model.retry(record.id) }
            }
        case .done:
            if let c = model.confirmed, c.record == record.id {
                Notice(text: "\(Theme.speaker(c.label)) подписан: \(c.name).", icon: "checkmark.circle") {
                    Button("Отменить") { model.undoConfirm() }
                }
            }
            ForEach(record.guesses.sorted { $0.key < $1.key }, id: \.key) { label, g in
                Notice(text: GuessText.line(label, g, record, contacts: model.engine.contacts.all), icon: "person.wave.2") {
                    Button("Да") { model.confirmGuess(record.id, voice: label, name: g.name) }
                        .help("Подписать голос и запомнить его")
                    Button("Не он") { model.rejectGuess(record.id, voice: label) }
                }
            }
            if !model.namesChecked.contains(record.id), let m = model.engine.misnamed(record), let name = record.names[m.voice] {
                Notice(text: "Похоже, имена перепутаны: \(name) " + (m.source.flatMap { model.record($0) }.map { "в разговоре \(Theme.when($0.recorded))" } ?? "в других записях")
                       + " звучит как \(Theme.speaker(m.other).lowercased()), а подписан \(Theme.speaker(m.voice).lowercased()).", icon: "arrow.left.arrow.right") {
                    if let source = m.source {
                        Button("Послушать там") { model.selection = source }
                    }
                    Button(record.names[m.other] == nil ? "Переставить имя" : "Поменять местами") { model.swapNames(record.id, m.voice, m.other) }
                    Button("Всё верно") { model.checkNames(record.id) }
                }
            }
        }
    }

    /// Речи не нашлось, а флажки и пометки есть: показываем их по времени, чтобы ничего не потерялось.
    private var unplaced: some View {
        VStack(alignment: .leading, spacing: 10) {
            Notice(text: "Речи в записи не нашлось: возможно, микрофон был слишком тихим или звук не шёл", icon: "waveform.slash") {
                Button("Расшифровать заново") { model.retry(record.id) }
            }
            ForEach(view.marks, id: \.at) { m in markRow(m) }
            if !record.notes.isEmpty { MarginNotes(notes: record.notes) { player.seek($0) } }
        }
    }

    private func markRow(_ m: Mark) -> some View {
        MarkRow(mark: m, play: { player.seek(m.at) }, sign: { model.signMark(record.id, at: m.at, $0) },
                remove: { model.removeMark(record.id, at: m.at) })
    }

    private func transcript(_ proxy: ScrollViewProxy) -> some View {
        let current = player.time > 0 ? replies.lastIndex { $0.start <= player.time + 0.05 } : nil
        let palette = palette, replies = replies, margin = d.margin, hit = Set(found)
        return LazyVStack(alignment: .leading, spacing: 2) {
            ForEach(Array(replies.enumerated()), id: \.offset) { i, r in
                ForEach(d.marks[i] ?? [], id: \.at) { m in
                    markRow(m)
                }
                ReplyRow(reply: r, color: palette.color(r.speaker), current: i == current,
                         sameSpeaker: i > 0 && replies[i - 1].speaker == r.speaker,
                         query: hit.contains(i) ? model.query : "") {
                    player.seek(r.start)
                } edit: { editing = r } share: { sharing = r } voice: { close in
                    let label = rawSpeaker(r.first)
                    return AnyView(VoicePopover(record: record, label: label, color: palette.color(r.speaker),
                                                share: (d.shares[r.speaker] ?? 0) / max(d.shares.values.reduce(0, +), 0.001),
                                                player: player) { new in
                        if let new { model.rename(record.id, voice: label, to: new) }
                        close()
                    }.environment(model))
                }
                .id(i)
                if let notes = margin[i] {
                    MarginNotes(notes: notes) { player.seek($0) }
                }
            }
        }
        .onChange(of: current) { _, i in
            // Текст едет за звуком, пока он играет; на паузе страницу можно листать свободно.
            guard player.playing, let i else { return }
            withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(i, anchor: .center) }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nextUnsure)) { _ in
            let from = current ?? -1
            if let next = replies.indices.first(where: { $0 > from && !replies[$0].unsure.isEmpty })
                ?? replies.indices.first(where: { !replies[$0].unsure.isEmpty }) {
                player.seek(replies[next].start, play: false)
                withAnimation { proxy.scrollTo(next, anchor: .center) }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: .nextFound)) { _ in
            let from = current ?? -1
            if let next = found.first(where: { $0 > from }) ?? found.first {
                player.seek(replies[next].start, play: false)
                withAnimation { proxy.scrollTo(next, anchor: .center) }
            }
        }
        // Открыли запись из поиска: сразу к первому найденному месту.
        .onChange(of: found.first) { _, i in
            if let i, player.time == 0 { proxy.scrollTo(i, anchor: .center) }
        }
    }

    private func locate(_ query: String) -> [Int] {
        query.isEmpty ? [] : replies.indices.filter { !Stemmer.hits(query, in: replies[$0].text).isEmpty }
    }

    // MARK: панель инструментов

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        ToolbarItemGroup(placement: .primaryAction) {
            if !found.isEmpty {
                Button { NotificationCenter.default.post(name: .nextFound, object: nil) } label: {
                    Label("Следующее найденное", systemImage: "text.magnifyingglass")
                }
                .help("Следующее место со словами \"\(model.query)\": найдено в \(found.count) \(plural(found.count, "реплике", "репликах", "репликах")) (⌘G)")
                .keyboardShortcut("g", modifiers: .command)
            }
            if replies.contains(where: { !$0.unsure.isEmpty }) {
                Button { NotificationCenter.default.post(name: .nextUnsure, object: nil) } label: {
                    Label("Следующее спорное место", systemImage: "questionmark.bubble")
                }
                .help("Следующее место, где модели разошлись (⌘')")
                .keyboardShortcut("'", modifiers: .command)
            }
            if record.result != nil {
                Menu {
                    Section("Текст") {
                        ForEach(Format.allCases, id: \.self) { f in
                            Button(f.title) { export(f) }
                        }
                    }
                    if d.missing.isEmpty {
                        Section("Звук для чата") {
                            ForEach(Clip.Format.allCases, id: \.self) { f in
                                Button("Скопировать \(f.title)") { copyAudio(f) }
                            }
                        }
                    }
                } label: {
                    if compressing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Выгрузить", systemImage: "square.and.arrow.up")
                    }
                }
                .help("Выгрузить текст в Word, Markdown, субтитры или скопировать звук, чтобы вставить в чат")
            }
            Button { toggleInspector() } label: { Label("Инспектор", systemImage: "sidebar.trailing") }
                .help("Голоса, выжимка, обещания (⌘⌥I)")
                .keyboardShortcut("i", modifiers: [.command, .option])
        }
    }

    // MARK: голоса и действия

    /// Метки голосов в записи с учётом правок, по порядку появления.
    private var voices: [String] { d.voices }

    /// Метка голоса куска до переименования.
    private func rawSpeaker(_ i: Int) -> String {
        record.edits[String(i)]?.speaker ?? record.result?.segments[i].speaker ?? ""
    }

    private func export(_ f: Format) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = record.title.replacingOccurrences(of: "/", with: "-") + "." + f.fileExtension
        if let t = f.contentType { panel.allowedContentTypes = [t] }
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try f.render(view).write(to: url)
        } catch {
            model.fail(error)
        }
    }

    private func copyAudio(_ f: Clip.Format) {
        compressing = true
        Task {
            defer { compressing = false }
            do {
                ShareAudio.paste(try await Clip.temporary(name: Vault.safe(record.title), files: record.files, format: f))
            } catch {
                model.fail(error)
            }
        }
    }

    private func locate() {
        let panel = NSOpenPanel()
        panel.allowsMultipleSelection = record.files.count > 1
        panel.message = "Где теперь лежит " + record.files.map { ($0 as NSString).lastPathComponent }.joined(separator: ", ")
        if panel.runModal() == .OK { model.relocate(record.id, to: panel.urls) }
    }
}

extension Notification.Name {
    static let nextUnsure = Notification.Name("simpletalk.nextUnsure")
    static let nextFound = Notification.Name("simpletalk.nextFound")
}

extension String {
    var capitalizedFirst: String { prefix(1).uppercased() + dropFirst() }
}

/// Сообщение над текстом: что не так и что с этим сделать.
struct Notice<Action: View>: View {
    let text: String
    let icon: String
    @ViewBuilder var action: () -> Action

    var body: some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.title3).foregroundStyle(.secondary)
            Text(text).fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 12)
            action()
        }
        .padding(14)
        .background(.quaternary.opacity(0.4), in: .rect(cornerRadius: 10))
        .padding(.bottom, 16)
    }
}

/// Плеер внизу окна: крупная кнопка, лента голосов как перемотка, время и скорость.
struct PlayerBar: View {
    let player: Player
    let segments: [Seg]
    let marks: [Mark]
    let duration: Double
    let palette: VoicePalette

    var body: some View {
        VStack(spacing: 0) {
            Divider()
            HStack(spacing: 18) {
                HStack(spacing: 12) {
                    Button { player.skip(-10) } label: { Image(systemName: "gobackward.10").font(.system(size: 15)) }
                        .help("Назад на 10 с")
                    Button { player.toggle() } label: {
                        Image(systemName: player.playing ? "pause.circle.fill" : "play.circle.fill")
                            .font(.system(size: 34))
                            .foregroundStyle(Theme.ink)
                    }
                    .help(player.playing ? "Пауза (пробел)" : "Слушать (пробел)")
                    Button { player.skip(10) } label: { Image(systemName: "goforward.10").font(.system(size: 15)) }
                        .help("Вперёд на 10 с")
                }
                .buttonStyle(.borderless)
                VStack(spacing: 4) {
                    VoiceTimeline(segments: segments, marks: marks, duration: player.duration > 0 ? player.duration : duration,
                                  time: player.time, palette: palette) { player.seek($0, play: player.playing) }
                    HStack {
                        Text(Format.clock(player.time)).fixedSize()
                        Spacer(minLength: 4)
                        Text(Format.clock(player.duration > 0 ? player.duration : duration)).fixedSize()
                    }
                    .font(.caption2.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                Menu {
                    ForEach([Float(1), 1.25, 1.5, 2], id: \.self) { r in
                        Button { player.rate = r } label: {
                            Text(r == 1 ? "Обычная" : "×\(String(format: r == 1.25 ? "%.2f" : "%.1f", r))")
                        }
                    }
                } label: {
                    Text(player.rate == 1 ? "×1" : "×\(String(format: player.rate == 1.25 ? "%.2f" : "%.1f", player.rate))")
                        .font(.callout.monospacedDigit())
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .help("Скорость")
                if let e = player.error {
                    Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange).help(e)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 12)
        }
        .background(.bar)
    }
}

/// Инспектор записи: голоса с переименованием на месте, выжимка, обещания, сведения.
struct RecordInspector: View {
    @Environment(AppModel.self) private var model
    let record: Record
    let derived: RecordView.Derived
    let voices: [String]
    let player: Player

    /// Карточка этой записи: по ней название, речь и обещания считаются так же, как в списках.
    private var card: RecordCard { model.record(record.id) ?? RecordCard(record) }

    var body: some View {
        let view = derived.view, palette = derived.palette, shares = derived.shares
        let total = max(shares.values.reduce(0, +), 0.001)
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                if let m = record.meta, m.isCall {
                    CallerRow(number: m.number)
                }
                // Безымянные голоса - дело на сейчас: от имён зависят обещания и люди. Названные уходят вниз.
                if unnamed { voicesBlock(palette: palette, shares: shares, total: total) }
                if record.result != nil {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack {
                            SectionTitle("Выжимка")
                            Spacer()
                            if model.helper.summarizing.contains(record.id) {
                                ProgressView().controlSize(.small)
                            } else {
                                Button(view.summary.isEmpty ? "Написать" : "Переписать") { model.helper.summarize(record.id) }
                                    .buttonStyle(.plain).foregroundStyle(Theme.ink)
                                    .disabled(!Worker.appleSilicon)
                            }
                        }
                        let summary = view.summary.trimmingCharacters(in: .whitespacesAndNewlines)
                        if !summary.isEmpty {
                            SummaryBox(text: summary, compact: true, folded: true, times: derived.summaryAt) { player.seek($0) }
                        } else {
                            Text(HelperModel.light ? HelperModel.lightNote : !model.helper.on ? "Выжимку пишет помощник: включите его в настройках."
                                : "О чём говорили, о чём договорились, задачи.")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                    }
                }
                if record.result != nil {
                    RecordNotes(record: record, player: player)
                }
                if let sp = model.speech(card) {
                    SpeechBlock(stats: sp, compact: true)
                }
                if let promises = record.promises, !promises.isEmpty {
                    VStack(alignment: .leading, spacing: 4) {
                        SectionTitle("Обещания", count: promises.filter(\.open).count)
                        RecheckButton(record: card, suggested: promises.filter(\.suggested).count)
                        let fold = SuggestedFold.folds(card)
                        let sure = promises.filter { $0.doubt != true || !$0.suggested }
                        ForEach(sure.filter { !fold || !$0.suggested }) { p in PromiseRow(record: card, promise: p, inRecord: true, compact: true) }
                        if fold { SuggestedFold(record: card, promises: sure.filter(\.suggested), inRecord: true) }
                        SuggestedFold(record: card, promises: promises.filter { $0.suggested && $0.doubt == true }, inRecord: true,
                                      title: "Помощник сомневается")
                    }
                }
                if record.result != nil && !HelperModel.light {
                    FindAbout(record: record, player: player)
                }
                TopicBlock(card: card)
                ParticipantsBlock(record: record, card: card)
                if !unnamed && !voices.isEmpty { voicesBlock(palette: palette, shares: shares, total: total) }
                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle("Сведения")
                    Grid(alignment: .leadingFirstTextBaseline, horizontalSpacing: 12, verticalSpacing: 6) {
                        detail("Когда", Theme.when(record.recorded))
                        if let d = record.result?.duration { detail("Длительность", Format.clock(d)) }
                        if let m = record.result?.models, !m.isEmpty { detail("Модель", m.joined(separator: " + ")) }
                        detail("Файл", record.files.map { ($0 as NSString).lastPathComponent }.joined(separator: ", "))
                    }
                    .font(.callout)
                    HStack(spacing: 8) {
                        Button {
                            NSWorkspace.shared.activateFileViewerSelecting(record.files.map { URL(fileURLWithPath: $0) })
                        } label: { Label("В Finder", systemImage: "folder") }
                        Button { model.retry(record.id) } label: { Label("Расшифровать заново", systemImage: "arrow.clockwise") }
                    }
                    .padding(.top, 2)
                }
                VStack(alignment: .leading, spacing: 10) {
                    SectionTitle("Отправить звук")
                    ShareAudio(record: record, name: record.title, narrow: true)
                }
            }
            .padding(.horizontal, 16)
            .padding(.top, 60)
            .padding(.bottom, 16)
        }
        // Безопасная зона под панелью инструментов у инспектора выше самой панели: разделы начинались далеко внизу.
        // Кладём от верха окна и отступаем на высоту панели.
        .ignoresSafeArea(.container, edges: .top)
    }

    /// Есть голос без имени, кроме своего "я": его стоит назвать.
    private var unnamed: Bool {
        voices.contains { $0 != stereoSpeakers[0] && (record.names[$0] ?? "").isEmpty }
    }

    private func voicesBlock(palette: VoicePalette, shares: [String: Double], total: Double) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionTitle("Голоса")
            ForEach(voices, id: \.self) { v in
                VoiceRow(record: record, label: v, player: player, color: palette.color(record.names[v] ?? v),
                         share: (shares[record.names[v] ?? v] ?? 0) / total)
            }
            if unnamed {
                Text("Назовите голос - и в других разговорах приложение предложит это имя.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
    }

    private func detail(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v).textSelection(.enabled).lineLimit(3)
        }
    }
}

/// Голос в инспекторе: цвет, имя (правится на месте), доля речи, отметка узнавания.
struct VoiceRow: View {
    @Environment(AppModel.self) private var model
    let record: Record
    let label: String
    let player: Player
    let color: Color
    let share: Double
    @State private var naming = false

    var body: some View {
        // Своя дорожка записи созвона - это вы, называть её не обязательно.
        let name = record.names[label] ?? (label == stereoSpeakers[0] ? "Вы" : "")
        VStack(alignment: .leading, spacing: 4) {
            Button { naming = true } label: {
                HStack(spacing: 8) {
                    Circle().fill(color).frame(width: 12, height: 12)
                    Text(name.isEmpty ? "Назвать: \(label)" : name)
                        .font(.body.weight(name.isEmpty ? .regular : .medium))
                        .foregroundStyle(name.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    if record.recognized.contains(label) {
                        Image(systemName: "waveform.badge.checkmark").foregroundStyle(.secondary)
                    } else {
                        Image(systemName: "square.and.pencil").foregroundStyle(color)
                    }
                    Text(share > 0 && share < 0.005 ? "<1%" : "\(Int((share * 100).rounded()))%").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                        .frame(width: 38, alignment: .trailing)
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                .background(color.opacity(0.12), in: .rect(cornerRadius: 10))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $naming, arrowEdge: .leading) {
                VoicePopover(record: record, label: label, color: color, share: share, player: player) { new in
                    if let new { model.rename(record.id, voice: label, to: new) }
                    naming = false
                }
            }
            if let g = record.guesses[label], record.names[label] == nil {
                HStack(spacing: 6) {
                    Text("Похоже: \(g.name)" + (GuessText.channel(g, meta: record.meta, stereo: record.settings.stereo, label, contacts: model.engine.contacts.all).map { ", \($0)" } ?? "") + "?")
                        .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                    Spacer(minLength: 4)
                    Button("Да") { model.confirmGuess(record.id, voice: label, name: g.name) }
                    Button("Не он") { model.rejectGuess(record.id, voice: label) }
                }
                .controlSize(.small)
                .padding(.horizontal, 12)
            }
        }
    }
}

/// Как сказать о догадке без склонения имени: "Голос 1: похоже, это Борис Зуев (знаком по звонкам)".
enum GuessText {
    /// Откуда знаком человек, если не по тому же каналу, что этот голос: такой догадке доверия меньше.
    /// Хозяин номера звонка знаком по контактам, какой бы ни был канал.
    static func channel(_ g: Guess, meta: Meta?, stereo: Bool, _ label: String, contacts: [String: String]) -> String? {
        if let n = meta?.number, !n.isEmpty, contacts[n]?.caseInsensitiveCompare(g.name) == .orderedSame { return "номер из контактов" }
        guard g.kind != Engine.voiceKind(meta, stereo: stereo, label) else { return nil }
        switch g.kind {
        case .call: return "знаком по звонкам"
        case .online: return "знаком по онлайн-созвонам"
        case .mic: return "знаком по записям с микрофона"
        }
    }

    static func line(_ label: String, _ g: Guess, _ r: Record, contacts: [String: String]) -> String {
        "\(Theme.speaker(label)): похоже, это \(g.name)"
            + (channel(g, meta: r.meta, stereo: r.settings.stereo, label, contacts: contacts).map { " (\($0))" } ?? "") + ". Подписать?"
    }
}

/// Кто это за голос: послушать его самые длинные реплики, выбрать себя, звонящего или знакомого, или вписать имя.
struct VoicePopover: View {
    @Environment(AppModel.self) private var model
    let record: Record
    let label: String
    let color: Color
    let share: Double
    let player: Player
    /// nil - закрыли, ничего не меняя.
    let done: (String?) -> Void
    @State private var name = ""
    @FocusState private var focused: Bool

    struct Sample: Identifiable {
        var start: Double
        var end: Double
        var text: String
        var id: Double { start }
    }

    /// Две-три самые длинные реплики голоса, но не длиннее 12 с: по ним и узнают.
    private var samples: [Sample] {
        let segs = record.result?.segments ?? []
        var out: [Sample] = []
        for (i, s) in segs.enumerated() where (record.edits[String(i)]?.speaker ?? s.speaker) == label {
            let text = record.edits[String(i)]?.text ?? s.text
            guard text.split(separator: " ").count >= 3 else { continue }
            out.append(Sample(start: s.start, end: min(s.end, s.start + 12), text: text))
        }
        return Array(out.sorted { $0.end - $0.start > $1.end - $1.start }.prefix(3)).sorted { $0.start < $1.start }
    }

    /// Готовые имена: я, звонящий по номеру, недавние люди. Без повторов и без уже выбранного.
    private var choices: [(title: String, name: String)] {
        let me = model.engine.me.value
        var out: [(String, String)] = []
        if let g = record.guesses[label] { out.append(("Похоже: \(g.name)", g.name)) }
        out.append(("Это я", me.isEmpty ? "я" : me))
        if let n = record.meta?.number, let caller = model.engine.contacts.name(n), !caller.isEmpty {
            out.append((caller, caller))
        }
        for p in model.people.prefix(6) where !out.contains(where: { $0.1 == p.name }) && !People.isSelf(p.name, selfName: me) {
            out.append((p.name, p.name))
        }
        return Array(out.prefix(5))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                Circle().fill(color).frame(width: 14, height: 14)
                Text("Кто это?").font(.title3.weight(.semibold))
                Text(record.names[label] ?? label).foregroundStyle(.secondary)
                Spacer()
                Text("\(Int((share * 100).rounded()))% разговора").font(.callout).foregroundStyle(.secondary)
            }

            section("Послушать") {
                if samples.isEmpty {
                    Text("У этого голоса нет длинных реплик.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(samples) { s in
                    Button { player.play(from: s.start, to: s.end) } label: {
                        HStack(alignment: .firstTextBaseline, spacing: 10) {
                            Image(systemName: "play.circle.fill").font(.title3).foregroundStyle(color)
                            Text(Format.clock(s.start)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            Text(s.text).font(Theme.voice(14)).lineLimit(2).multilineTextAlignment(.leading)
                            Spacer(minLength: 0)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
            }

            section("Выбрать") {
                FlowRow(spacing: 8) {
                    ForEach(choices, id: \.name) { c in
                        Button(c.title) { done(c.name) }
                            .buttonStyle(.bordered)
                            .controlSize(.large)
                    }
                }
            }

            section("Другое имя") {
                TextField("Имя", text: $name)
                    .textFieldStyle(.bigField)
                    .focused($focused)
                    .onSubmit { done(name.trimmingCharacters(in: .whitespaces).isEmpty ? nil : name) }
                NameHint(name: name, except: record.names[label]) { name = $0 }
                Text("Имя встанет вместо метки \"\(label)\" во всём разговоре, а в других записях этот голос будет предложен.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }

            HStack {
                Spacer()
                Button("Отмена") { player.stop(); done(nil) }.keyboardShortcut(.cancelAction)
                Button("Сохранить") { done(name.trimmingCharacters(in: .whitespaces).isEmpty ? nil : name) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
                    .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 420)
        .onAppear { name = record.names[label] ?? "" }
    }

    private func section(_ title: String, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 10))
    }
}

/// Кнопки в строку с переносом, когда не помещаются.
struct FlowRow: Layout {
    var spacing: CGFloat = 8

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, line: CGFloat = 0, widest: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > 0 && x + size.width > width { y += line + spacing; x = 0; line = 0 }
            x += size.width + spacing
            line = max(line, size.height)
            widest = max(widest, x - spacing)
        }
        return CGSize(width: min(widest, width), height: y + line)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, line: CGFloat = 0
        for s in subviews {
            let size = s.sizeThatFits(.unspecified)
            if x > bounds.minX && x + size.width > bounds.maxX { y += line + spacing; x = bounds.minX; line = 0 }
            s.place(at: CGPoint(x: x, y: y), proposal: .unspecified)
            x += size.width + spacing
            line = max(line, size.height)
        }
    }
}

/// Окошко с одним полем имени. Поля прямо в инспекторе не получали курсор по щелчку, у окошка своё окно.
struct NamePopover: View {
    let title: String
    @State var name: String
    let hint: String
    var placeholder = "Имя"
    /// Имя человека: под полем - люди с похожим именем.
    var person = false
    var except: String?
    let save: (String) -> Void
    var cancel: (() -> Void)?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(title).font(.title3.weight(.semibold))
            TextField(placeholder, text: $name)
                .textFieldStyle(.bigField)
                .focused($focused)
                .onSubmit { save(name) }
            if person { NameHint(name: name, except: except) { name = $0 } }
            Text(hint).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack {
                Spacer()
                if let cancel { Button("Отмена", action: cancel).keyboardShortcut(.cancelAction) }
                Button("Сохранить") { save(name) }
                    .keyboardShortcut(.defaultAction)
                    .buttonStyle(.borderedProminent)
            }
            .controlSize(.large)
        }
        .padding(20)
        .frame(width: 340)
        .onAppear { focused = true }
    }
}

/// Клавиши плеера на странице записи. Ловятся на уровне окна и только когда курсор не в поле ввода:
/// фокусируемая страница отнимала щелчки у полей, а горячая клавиша пробела съедала пробел в именах.
struct KeyCatcher: NSViewRepresentable {
    enum Key { case space, left, right, up, down, enter }
    let handle: (Key) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.view = view
        context.coordinator.monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak coordinator = context.coordinator] event in
            guard let c = coordinator, let window = c.view?.window, event.window === window,
                  event.modifierFlags.intersection([.command, .option, .control]).isEmpty,
                  !(window.firstResponder is NSText), window.attachedSheet == nil,
                  let key = Self.key(event.keyCode) else { return event }
            // Вверх и вниз в боковом списке листают записи - их не трогаем.
            if window.firstResponder is NSTableView, key == .up || key == .down { return event }
            c.handle(key)
            return nil
        }
        return view
    }

    func updateNSView(_ view: NSView, context: Context) {
        context.coordinator.handle = handle
    }

    static func dismantleNSView(_ view: NSView, coordinator: Coordinator) {
        if let m = coordinator.monitor { NSEvent.removeMonitor(m) }
    }

    func makeCoordinator() -> Coordinator { Coordinator(handle: handle) }

    final class Coordinator {
        var handle: (Key) -> Void
        weak var view: NSView?
        var monitor: Any?
        init(handle: @escaping (Key) -> Void) { self.handle = handle }
    }

    static func key(_ code: UInt16) -> Key? {
        switch code {
        case 49: .space
        case 123: .left
        case 124: .right
        case 125: .down
        case 126: .up
        case 36, 76: .enter
        default: nil
        }
    }
}

/// Номер звонка: имя для него собирает все звонки с этого номера к одному человеку.
struct CallerRow: View {
    @Environment(AppModel.self) private var model
    let number: String
    @State private var naming = false

    var body: some View {
        let name = model.engine.contacts.name(number) ?? ""
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Кто звонил")
            Button { naming = true } label: {
                HStack(spacing: 8) {
                    Image(systemName: "phone.fill").foregroundStyle(Theme.ink)
                    Text(name.isEmpty ? "Назвать \(Theme.phone(number))" : name)
                        .font(.body.weight(name.isEmpty ? .regular : .medium))
                        .foregroundStyle(name.isEmpty ? .secondary : .primary)
                        .lineLimit(1)
                    Spacer(minLength: 4)
                    Image(systemName: "square.and.pencil").foregroundStyle(Theme.ink)
                }
                .padding(.vertical, 10)
                .padding(.horizontal, 12)
                .background(Theme.ink.opacity(0.08), in: .rect(cornerRadius: 10))
                .contentShape(.rect)
            }
            .buttonStyle(.plain)
            .popover(isPresented: $naming, arrowEdge: .leading) {
                NamePopover(title: "Кто звонил?", name: name, hint: "Все звонки с \(number) соберутся к этому человеку.",
                            save: { model.nameNumber(number, $0); naming = false }, cancel: { naming = false })
            }
            if !name.isEmpty { Text(Theme.phone(number)).font(.caption).foregroundStyle(.tertiary) }
        }
    }
}

struct ReplyRow: View {
    let reply: Reply
    let color: Color
    let current: Bool
    var sameSpeaker = false
    /// Запрос поиска, если в реплике есть его слова.
    var query = ""
    let play: () -> Void
    let edit: () -> Void
    var share: (() -> Void)?
    /// Окошко "кто это" для голоса реплики; аргумент закрывает окошко.
    var voice: ((@escaping () -> Void) -> AnyView)?
    @State private var hover = false
    @State private var naming = false

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Button(action: play) {
                Text(Format.clock(reply.start)).font(.caption.monospacedDigit())
                    .foregroundStyle(hover || current ? Theme.ink : Color.secondary)
            }
            .buttonStyle(.plain)
            .frame(width: 44, alignment: .trailing)
            .help("Слушать с этого места")
            VStack(alignment: .leading, spacing: 2) {
                if !reply.speaker.isEmpty && !sameSpeaker {
                    Button { naming = true } label: {
                        Text(Theme.speaker(reply.speaker)).font(.system(size: 13, weight: .semibold)).foregroundStyle(color)
                    }
                    .buttonStyle(.plain)
                    .disabled(voice == nil)
                    .help("Назвать этот голос: имя встанет во всём разговоре")
                    .popover(isPresented: $naming, arrowEdge: .bottom) {
                        voice? { naming = false }
                    }
                }
                Text(Disputes.marked(reply.text, reply.unsure, found: query))
                    .font(Theme.transcript)
                    .lineSpacing(3)
                    .textSelection(.enabled)
                    .help(reply.unsure.isEmpty ? "" : "Модели разошлись: " + reply.unsure.joined(separator: "; "))
            }
            Spacer(minLength: 0)
        }
        .padding(.top, sameSpeaker ? 1 : 7)
        .padding(.bottom, 6)
        .padding(.horizontal, 10)
        .background(alignment: .leading) {
            if current {
                ZStack(alignment: .leading) {
                    color.opacity(0.08)
                    color.frame(width: 3)
                }
                .clipShape(.rect(cornerRadius: 4))
            } else if hover {
                Color.primary.opacity(0.03).clipShape(.rect(cornerRadius: 4))
            }
        }
        .contentShape(.rect)
        .onHover { hover = $0 }
        .onTapGesture(count: 2, perform: edit)
        .contextMenu {
            Button("Слушать отсюда", action: play)
            Button("Править...", action: edit)
            if let share { Button("Поделиться отрывком...", action: share) }
            if !reply.unsure.isEmpty {
                Button("Скопировать варианты") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(reply.unsure.joined(separator: "\n"), forType: .string)
                }
            }
        }
    }
}

struct MarkRow: View {
    let mark: Mark
    let play: () -> Void
    var sign: ((String) -> Void)?
    var remove: (() -> Void)?
    @State private var hover = false
    @State private var signing = false

    var body: some View {
        HStack(spacing: 10) {
            Button(action: play) {
                Label("отметка \(Format.clock(mark.at))" + (mark.note.isEmpty ? "" : ": \(mark.note)"),
                      systemImage: mark.note.isEmpty ? "flag.fill" : "pencil.line")
                    .font(.caption)
            }
            .buttonStyle(.plain)
            .foregroundStyle(mark.note.isEmpty ? AnyShapeStyle(.orange) : AnyShapeStyle(Theme.ink))
            .help("Слушать с этого места")
            if hover, sign != nil {
                Button("Подписать") { signing = true }.buttonStyle(.borderless).font(.caption)
            }
            if hover, let remove {
                Button(action: remove) { Image(systemName: "trash") }.buttonStyle(.borderless).font(.caption)
                    .foregroundStyle(.secondary).help("Убрать флажок")
            }
        }
        .padding(.vertical, 6)
        .padding(.leading, 70)
        .onHover { hover = $0 }
        // Окошко - на строке, а не на кнопке "Подписать": та видна только под мышью и закрыла бы его с собой.
        .popover(isPresented: $signing, arrowEdge: .bottom) {
            NamePopover(title: "Подпись к флажку \(Format.clock(mark.at))", name: mark.note,
                        hint: "С подписью флажок станет пометкой на полях у этого места.", placeholder: "Что здесь",
                        save: { sign?($0); signing = false }, cancel: { signing = false })
        }
        .contextMenu {
            if sign != nil { Button("Подписать...") { signing = true } }
            if let remove { Button("Убрать флажок", role: .destructive, action: remove) }
        }
    }
}

struct SummaryBox: View {
    let text: String
    var compact = false
    /// Выжимка записи: сверху "Коротко", пересказ и первые договорённости, открытые вопросы и цифры - по нажатию.
    /// "Договорились" верны в три четверти строк, "Не решили" - в четверть, и показывать их одинаково нельзя.
    var folded = false
    /// Где прозвучал пункт: время справа, по нажатию - слушать с этого места.
    var times: [String: Double] = [:]
    /// Перемотка; пункт слушается за секунду до найденного места, абзац пересказа - ровно с начала отрезка.
    var seek: ((Double) -> Void)?
    @State private var allAgreed = false
    @State private var maybeShown = false
    @State private var openShown = false
    @State private var restShown = false

    static let shown = 5

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            if folded {
                foldedBody
            } else {
                ForEach(Array(lines.enumerated()), id: \.offset) { _, line in row(line) }
            }
        }
        .font(compact ? .callout : Theme.transcript)
        .lineSpacing(3)
        .textSelection(.enabled)
        .padding(compact ? 0 : 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(compact ? Color.clear : Theme.ink.opacity(0.05), in: .rect(cornerRadius: 10))
    }

    @ViewBuilder private var foldedBody: some View {
        let parts = Summary.sections(text)
        let agreed = Summary.section(text, "Договорились")
        let declined = Summary.section(text, "Решили не делать")
        let maybe = Summary.section(text, Summary.maybeAgreed)
        let open = Summary.section(text, "Не решили")
        let rest = parts.filter { !["Коротко", "Пересказ", "Договорились", "Решили не делать", Summary.maybeAgreed, "Не решили"].contains($0.title) }
        ForEach(Array(Self.parse(parts.first { $0.title == "Коротко" }?.lines ?? []).enumerated()), id: \.offset) { _, line in row(line) }
        // Пересказ - главное в выжимке, он не прячется.
        ForEach(Array(Self.parse(parts.first { $0.title == "Пересказ" }?.lines ?? []).enumerated()), id: \.offset) { _, line in row(line) }
        if !agreed.isEmpty {
            row(.heading("Договорились"))
            ForEach(Array((allAgreed ? agreed : Array(agreed.prefix(Self.shown))).enumerated()), id: \.offset) { _, t in row(.bullet(t)) }
            if agreed.count > Self.shown {
                fold(allAgreed ? "Свернуть" : "Ещё \(agreed.count - Self.shown)", open: $allAgreed)
            }
        }
        if !declined.isEmpty {
            row(.heading("Решили не делать"))
            ForEach(Array(declined.enumerated()), id: \.offset) { _, t in row(.bullet(t)) }
        }
        if !maybe.isEmpty {
            fold("\(Summary.maybeAgreed): \(maybe.count)", note: "проверьте по записи", open: $maybeShown)
            if maybeShown {
                ForEach(Array(maybe.enumerated()), id: \.offset) { _, t in row(.bullet(t)) }
            }
        }
        if !open.isEmpty {
            fold("Возможно, не решили: \(open.count)", note: "проверьте по записи", open: $openShown)
            if openShown {
                ForEach(Array(open.enumerated()), id: \.offset) { _, t in row(.bullet(t)) }
            }
        }
        if !rest.isEmpty {
            fold(rest.map(\.title).joined(separator: ", "), open: $restShown)
            if restShown {
                ForEach(Array(rest.enumerated()), id: \.offset) { _, s in
                    if rest.count > 1 { row(.heading(s.title)) }
                    ForEach(Array(Self.parse(s.lines).enumerated()), id: \.offset) { _, line in row(line) }
                }
            }
        }
    }

    private func fold(_ title: String, note: String = "", open: Binding<Bool>) -> some View {
        Button { open.wrappedValue.toggle() } label: {
            HStack(alignment: .firstTextBaseline, spacing: 6) {
                Image(systemName: open.wrappedValue ? "chevron.down" : "chevron.right").font(.caption2.weight(.semibold))
                Text(title) + Text(note.isEmpty ? "" : ", " + note).foregroundStyle(.tertiary)
            }
            .foregroundStyle(.secondary)
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .padding(.top, 4)
    }

    @ViewBuilder private func row(_ line: Line) -> some View {
        switch line {
        case .heading(let t):
            Text(inline(t)).font(.system(size: compact ? 11 : 13, weight: .semibold)).foregroundStyle(.secondary)
                .padding(.top, 6)
        case .bullet(let t):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Text("•").foregroundStyle(.secondary)
                Text(inline(t)).frame(maxWidth: .infinity, alignment: .leading)
                if let seek, let at = times[t.trimmingCharacters(in: .whitespaces)] {
                    clock(at) { seek(max(0, at - 1)) }
                }
            }
        case .timed(let at, let t):
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                clock(at) { seek?(at) }
                Text(inline(t)).frame(maxWidth: .infinity, alignment: .leading)
            }
        case .text(let t):
            Text(inline(t))
        }
    }

    private func clock(_ at: Double, action: @escaping () -> Void) -> some View {
        Button(Format.clock(at), action: action)
            .buttonStyle(.plain)
            .font(.caption.monospacedDigit())
            .foregroundStyle(.secondary)
            .help("Слушать с этого места")
            .disabled(seek == nil)
    }

    enum Line {
        case heading(String), bullet(String), text(String)
        /// Абзац пересказа длинной встречи: время начала отрезка и текст.
        case timed(Double, String)
    }

    private static func parse(_ lines: some Sequence<some StringProtocol>) -> [Line] {
        lines.compactMap { raw in
            let l = raw.trimmingCharacters(in: .whitespaces)
            if l.isEmpty { return nil }
            if l.hasPrefix("#") { return .heading(l.drop { $0 == "#" }.trimmingCharacters(in: .whitespaces)) }
            if l.hasPrefix("- ") || l.hasPrefix("* ") { return .bullet(String(l.dropFirst(2))) }
            if let m = l.firstMatch(of: /^\[(\d+):(\d\d)(?::(\d\d))?\]\s+(\S.*)$/) {
                let (h, m2, s) = (Int(m.1)!, Int(m.2)!, m.3.flatMap { Int($0) })
                return .timed(Double(s.map { h * 3600 + m2 * 60 + $0 } ?? h * 60 + m2), String(m.4))
            }
            return .text(l)
        }
    }

    private var lines: [Line] {
        let all = Self.parse(text.split(separator: "\n"))
        // В инспекторе раздел уже назван "Выжимка": первый заголовок выжимки ("Коротко") лишний.
        if compact, case .heading = all.first { return Array(all.dropFirst()) }
        return all
    }

    private func inline(_ s: String) -> AttributedString {
        (try? AttributedString(markdown: s, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(s)
    }
}

/// Места, где модели услышали разное: "взятое / другое".
enum Disputes {
    /// Текст реплики, где спорные слова подчёркнуты точками, а слова из поиска подсвечены.
    static func marked(_ text: String, _ unsure: [String], found query: String = "") -> AttributedString {
        var out = AttributedString(text)
        for r in Stemmer.hits(query, in: text) {
            if let ar = Range(r, in: out) { out[ar].backgroundColor = Color.yellow.opacity(0.45) }
        }
        let disputed = Set(unsure.flatMap { ($0.components(separatedBy: " / ").first ?? "").split(separator: " ").map(String.init) })
        guard !disputed.isEmpty else { return out }
        var from = text.startIndex
        for word in text.split(separator: " ") {
            guard let r = text.range(of: word, range: from..<text.endIndex) else { continue }
            from = r.upperBound
            if disputed.contains(Vote.norm(String(word))), let ar = Range(r, in: out) {
                out[ar].underlineStyle = Text.LineStyle(pattern: .dot, color: .orange)
            }
        }
        return out
    }

    /// Ставит вариант на место взятых слов, сохраняя заглавную и знак после слова.
    static func replace(_ chosen: String, with alt: String, in text: String) -> String {
        let want = chosen.split(separator: " ").map(String.init)
        var words = text.split(separator: " ", omittingEmptySubsequences: false).map(String.init)
        guard !want.isEmpty, words.count >= want.count else { return text }
        for i in 0...(words.count - want.count) where (0..<want.count).allSatisfy({ Vote.norm(words[i + $0]) == want[$0] }) {
            let first = words[i], last = words[i + want.count - 1]
            var put = alt
            if first.first(where: \.isLetter)?.isUppercase == true { put = put.prefix(1).uppercased() + put.dropFirst() }
            let tail = String(last.reversed().prefix { !$0.isLetter && !$0.isNumber }.reversed())
            words.replaceSubrange(i..<(i + want.count), with: [put + tail])
            return words.joined(separator: " ")
        }
        return text
    }
}

struct EditReplySheet: View {
    @Environment(\.dismiss) private var dismiss
    let reply: Reply
    let voices: [String]
    let names: [String: String]
    let current: String
    /// Текст и новая метка голоса; nil - голос не меняли.
    let save: (String, String?) -> Void
    @State private var text: String
    @State private var speaker: String

    init(reply: Reply, voices: [String], names: [String: String], current: String, save: @escaping (String, String?) -> Void) {
        self.reply = reply
        self.voices = voices
        self.names = names
        self.current = current
        self.save = save
        _text = State(initialValue: reply.text)
        _speaker = State(initialValue: current)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Реплика \(Format.clock(reply.start))").font(.headline)
            if !reply.unsure.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Модели разошлись. Нажмите вариант, чтобы поставить его в текст; исправленное имя запомнится в словаре.")
                        .font(.caption).foregroundStyle(.secondary)
                    ForEach(Array(reply.unsure.enumerated()), id: \.offset) { _, entry in
                        let parts = entry.components(separatedBy: " / ")
                        HStack(spacing: 6) {
                            Text(parts[0]).underline(pattern: .dot, color: .orange)
                            Image(systemName: "arrow.right").font(.caption).foregroundStyle(.secondary)
                            ForEach(parts.dropFirst(), id: \.self) { alt in
                                Button(alt) { text = Disputes.replace(parts[0], with: alt, in: text) }
                            }
                        }
                    }
                }
            }
            TextEditor(text: $text)
                .font(.body)
                .frame(minHeight: 120)
            if voices.count > 1 {
                Picker("Кто говорит", selection: $speaker) {
                    ForEach(voices, id: \.self) { v in Text(names[v] ?? v).tag(v) }
                }
            }
            HStack {
                Spacer()
                Button("Отмена", role: .cancel) { dismiss() }
                Button("Сохранить") {
                    save(text, speaker == current ? nil : speaker)
                    dismiss()
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(20)
        .frame(width: 520)
    }
}

extension Format {
    var title: String {
        switch self {
        case .md: return "Markdown (.md)"
        case .txt: return "Текст (.txt)"
        case .srt: return "Субтитры SRT"
        case .vtt: return "Субтитры WebVTT"
        case .json: return "JSON"
        case .docx: return "Word (.docx)"
        }
    }

    var contentType: UTType? {
        UTType(filenameExtension: fileExtension)
    }
}

/// "Было что-то про...": место в записи по теме и дело из него одним щелчком.
struct FindAbout: View {
    @Environment(AppModel.self) private var model
    let record: Record
    let player: Player
    @State private var topic = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionTitle("Найти место в записи")
            HStack(spacing: 6) {
                TextField("Например: смета, договаривались про сроки", text: $topic)
                    .textFieldStyle(.field)
                    .onSubmit { model.helper.find(record.id, about: topic) }
                    .help("Вспомнить место в записи: \"смета\", \"договаривались про сроки\"")
                if model.helper.finding.contains(record.id) {
                    ProgressView().controlSize(.small)
                }
            }
            if let hits = model.helper.found[record.id] {
                if hits.isEmpty {
                    Text("Про это в записи не нашлось.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(Array(hits.enumerated()), id: \.offset) { _, h in
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        Button(Format.clock(h.at)) { player.seek(h.at) }
                            .buttonStyle(.borderless).font(.caption.monospacedDigit())
                        VStack(alignment: .leading, spacing: 3) {
                            Text(h.quote).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                            if !h.what.isEmpty {
                                HStack(spacing: 8) {
                                    Text((h.who.isEmpty ? "" : h.who + ": ") + h.what + (h.due.isEmpty ? "" : " (\(h.due))"))
                                        .font(.callout).fixedSize(horizontal: false, vertical: true)
                                    Button("Сделать задачей") {
                                        model.addPromise(record.id, who: h.who, what: h.what, due: h.due, at: h.at)
                                        model.helper.clearFound(record.id)
                                    }
                                    .controlSize(.small)
                                }
                            }
                        }
                    }
                }
            }
        }
    }
}

/// Участники записи: по голосовой книге и номеру, плюс добавленные руками; приглашённые из календаря только предлагаются.
struct ParticipantsBlock: View {
    @Environment(AppModel.self) private var model
    let record: Record
    let card: RecordCard
    @State private var draft = ""
    @State private var invited: [String] = []

    private var manual: [String] { record.people.filter { !$0.deleted }.map(\.name) }

    private var auto: [String] {
        People.participants(card, contacts: model.engine.contacts.all, selfName: model.engine.me.value)
            .filter { a in !manual.contains { Glossary.samePerson($0, a) } }
    }

    private var suggested: [String] {
        invited.filter { i in !(auto + manual).contains { Glossary.samePerson($0, i) } && !People.isSelf(i, selfName: model.engine.me.value) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Участники")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 140), spacing: 6, alignment: .leading)], alignment: .leading, spacing: 6) {
                ForEach(auto, id: \.self) { chip($0, removable: false) }
                ForEach(manual, id: \.self) { chip($0, removable: true) }
                ForEach(suggested, id: \.self) { name in
                    Button { model.setPeople(record.id, add: [name]) } label: { Label(name, systemImage: "plus") }
                        .buttonStyle(.bordered).controlSize(.small)
                        .help("Приглашён на событие календаря в это время")
                }
            }
            TextField("Добавить участника", text: $draft)
                .textFieldStyle(.field).frame(maxWidth: 260)
                .onSubmit {
                    model.setPeople(record.id, add: [draft])
                    draft = ""
                }
            NameHint(name: draft) { draft = $0 }
        }
        .font(.callout)
        .task(id: record.id) { invited = MeetingWatch.attendees(near: record.recorded) }
    }

    private func chip(_ name: String, removable: Bool) -> some View {
        HStack(spacing: 4) {
            Button(name) { model.selection = Nav.person(name) }.buttonStyle(.plain)
            if removable {
                Button { model.setPeople(record.id, remove: [name]) } label: { Image(systemName: "xmark").font(.caption2) }
                    .buttonStyle(.plain).foregroundStyle(.secondary).help("Убрать участника")
            }
        }
        .padding(.horizontal, 8).padding(.vertical, 3)
        .background(.quaternary.opacity(0.5), in: Capsule())
    }
}

/// Тема записи: выбрать, завести новую с людьми этой записи, принять предложенную по людям.
struct TopicBlock: View {
    @Environment(AppModel.self) private var model
    let card: RecordCard
    @State private var naming = false
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionTitle("Тема")
            HStack(spacing: 10) {
                Menu {
                    ForEach(model.topics.filter { !$0.archived }) { t in
                        Button(t.name) { model.setTopic(card.id, t.id) }
                    }
                    if !model.topics.isEmpty { Divider() }
                    Button("Новая тема...") { naming = true }
                    if card.topic != nil { Button("Без темы") { model.setTopic(card.id, nil) } }
                } label: {
                    Text(model.topic(card.topic)?.name ?? "Без темы")
                }
                .fixedSize()
                if let t = model.topic(card.topic) {
                    Button("Все записи темы") { model.selection = Nav.topic(t.id) }
                        .buttonStyle(.plain).foregroundStyle(Theme.ink)
                } else if let s = model.suggestedTopic(card) {
                    Text("Похоже на \"\(s.name)\": те же люди").foregroundStyle(.secondary)
                    Button("Да") { model.setTopic(card.id, s.id) }.controlSize(.small)
                }
            }
            if naming {
                HStack(spacing: 8) {
                    TextField("Название темы, например \"Гарантия\"", text: $name).textFieldStyle(.field).onSubmit(create)
                    Button("Создать", action: create).disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
                    Button("Отмена") { naming = false; name = "" }
                }
                Text("Люди этой записи войдут в тему: следующие разговоры с ними Мак предложит отнести к ней.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private func create() {
        model.newTopic(name, for: card.id)
        naming = false
        name = ""
    }
}

/// "Проверить внимательнее": модель перечитывает каждое предложение с размышлениями, лишних становится меньше.
struct RecheckButton: View {
    @Environment(AppModel.self) private var model
    let record: RecordCard
    let suggested: Int

    var body: some View {
        if let p = model.helper.rechecking[record.id] {
            HStack(spacing: 8) {
                ProgressView().controlSize(.small)
                Text(p.total > 0 ? "Проверяю предложения: \(p.done) из \(p.total)" : "Проверяю предложения...")
                    .font(.callout).foregroundStyle(.secondary)
            }
        } else if suggested > 0 && model.helper.on {
            Button("Проверить внимательнее") { model.helper.recheck(record.id) }
                .buttonStyle(.plain).foregroundStyle(Theme.ink).font(.callout)
                .help("Модель перечитает каждое предложение с размышлениями, сомнительные свернёт в \"Помощник сомневается\". Долго: на длинный созвон - десятки минут.")
        }
    }
}
