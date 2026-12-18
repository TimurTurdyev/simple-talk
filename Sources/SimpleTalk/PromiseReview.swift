import SwiftUI
import TalkCore
import TalkEngine

/// Разбор предложений помощника как входящих: по разговорам, у каждого дела фраза, откуда оно взято.
/// Клавиши: стрелки - по списку, Return - в список, Delete - не задача, пробел - послушать это место.
struct PromiseReview: View {
    @Environment(AppModel.self) private var model
    let groups: [(record: RecordCard, promises: [Promise])]
    /// С какой группы начинаются старые предложения: над ней заголовок; nil - старых нет.
    var oldFrom: Int? = nil
    @State private var picked: String?
    /// Длинные созвоны свёрнуты: лишнего там большинство, их проще убрать целиком.
    @State private var opened: Set<String> = []
    @State private var player: (record: String, player: Player)?
    @State private var playingAt: String?
    @FocusState private var focused: Bool

    /// Видимые дела по порядку: по ним ходят стрелки.
    private var visible: [(record: RecordCard, promise: Promise)] {
        groups.flatMap { g in folded(g.record) ? [] : g.promises.map { (g.record, $0) } }
    }

    private func folded(_ r: RecordCard) -> Bool { SuggestedFold.folds(r) && !opened.contains(r.id) }

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 22) {
            ForEach(Array(groups.enumerated()), id: \.element.record.id) { i, g in
                if i == oldFrom {
                    let n = groups[i...].reduce(0) { $0 + $1.promises.count }
                    SectionTitle("Старые", count: n).padding(.top, 8)
                }
                ReviewGroup(record: g.record, promises: g.promises, folded: folded(g.record), picked: picked, playing: playingAt,
                            toggle: { opened.formSymmetricDifference([g.record.id]) },
                            pick: { picked = $0; focused = true },
                            play: play, decide: decide,
                            rejectAll: { for p in g.promises { model.setPromiseState(g.record.id, promise: p.id, state: "rejected") } })
            }
        }
        .focusable()
        .focusEffectDisabled()
        .focused($focused)
        .onAppear {
            focused = true
            if picked == nil { picked = visible.first?.promise.id }
        }
        .onDisappear { player?.player.stop() }
        .onKeyPress(.downArrow) { move(1) }
        .onKeyPress(.upArrow) { move(-1) }
        .onKeyPress(.return) { decideKey("accepted") }
        .onKeyPress(.delete) { decideKey("rejected") }
        .onKeyPress(.space) {
            guard let row = current else { return .ignored }
            play(row.record, row.promise)
            return .handled
        }
    }

    private var current: (record: RecordCard, promise: Promise)? {
        visible.first { $0.promise.id == picked }
    }

    private func move(_ d: Int) -> KeyPress.Result {
        let ids = visible.map(\.promise.id)
        guard !ids.isEmpty else { return .ignored }
        let i = picked.flatMap { ids.firstIndex(of: $0) } ?? -1
        picked = ids[min(max(i + d, 0), ids.count - 1)]
        return .handled
    }

    private func decideKey(_ state: String) -> KeyPress.Result {
        guard let row = current else { return .ignored }
        decide(row.record, row.promise, state)
        return .handled
    }

    /// После решения выбор переходит на следующее дело: решённое из списка уходит.
    private func decide(_ r: RecordCard, _ p: Promise, _ state: String) {
        let ids = visible.map(\.promise.id)
        if let i = ids.firstIndex(of: p.id) {
            picked = i + 1 < ids.count ? ids[i + 1] : i > 0 ? ids[i - 1] : nil
        }
        model.setPromiseState(r.id, promise: p.id, state: state)
    }

    /// Звук с места фразы; повторное нажатие на том же деле - пауза.
    private func play(_ r: RecordCard, _ p: Promise) {
        picked = p.id
        if let current = player, current.record == r.id {
            if playingAt == p.id, current.player.playing {
                current.player.toggle()
                return
            }
        } else {
            player?.player.stop()
            player = (r.id, Player(files: r.files))
        }
        let at = model.full(r.id).flatMap { Prompts.evidence(Format.replies($0.view.segments), for: p)?.at } ?? p.at
        player?.player.seek(max(0, at - 0.5))
        playingAt = p.id
    }
}

/// Один разговор в разборе: шапка с названием и "Убрать все", под ней дела с фразами.
private struct ReviewGroup: View {
    @Environment(AppModel.self) private var model
    let record: RecordCard
    let promises: [Promise]
    let folded: Bool
    let picked: String?
    let playing: String?
    let toggle: () -> Void
    let pick: (String) -> Void
    let play: (RecordCard, Promise) -> Void
    let decide: (RecordCard, Promise, String) -> Void
    let rejectAll: () -> Void
    @State private var quotes: [String: (speaker: String, at: Double, text: String)] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 8) {
                if SuggestedFold.folds(record) {
                    Button(action: toggle) {
                        Image(systemName: folded ? "chevron.right" : "chevron.down").font(.caption.weight(.semibold))
                            .foregroundStyle(.secondary).frame(width: 12)
                    }
                    .buttonStyle(.plain)
                }
                Button { model.open(record.id, at: promises.first?.at ?? 0) } label: {
                    Text(model.title(record)).font(.system(size: 15, weight: .semibold))
                }
                .buttonStyle(.plain)
                .help("Открыть запись")
                Text("\(Theme.when(record.recorded)), \(promises.count) \(plural(promises.count, "предложение", "предложения", "предложений"))")
                    .font(.callout).foregroundStyle(.secondary)
                Spacer(minLength: 8)
                if promises.count > 1 {
                    Button("Убрать все", action: rejectAll)
                        .buttonStyle(.bordered).controlSize(.small)
                        .help("Все предложения этого разговора - не задачи; вернуть можно в списке \"Все\"")
                }
            }
            if folded {
                Button(action: toggle) {
                    Text("Длинный созвон: среди предложений много лишнего. Показать по одному")
                        .font(.callout).foregroundStyle(Theme.ink)
                }
                .buttonStyle(.plain)
                .padding(.leading, 20)
            } else {
                ForEach(promises) { p in
                    ReviewRow(record: record, promise: p, quote: quotes[p.id], picked: picked == p.id, playing: playing == p.id,
                              pick: { pick(p.id) }, play: { play(record, p) }, decide: { decide(record, p, $0) })
                }
            }
        }
        .task(id: folded ? "" : record.textHash + "\(promises.count)") {
            guard !folded, let r = model.full(record.id) else { return }
            let replies = Format.replies(r.view.segments)
            var out: [String: (speaker: String, at: Double, text: String)] = [:]
            for p in promises { out[p.id] = Prompts.evidence(replies, for: p) }
            quotes = out
        }
    }
}

private struct ReviewRow: View {
    @Environment(AppModel.self) private var model
    let record: RecordCard
    let promise: Promise
    let quote: (speaker: String, at: Double, text: String)?
    let picked: Bool
    let playing: Bool
    let pick: () -> Void
    let play: () -> Void
    let decide: (String) -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Image(systemName: "sparkle").foregroundStyle(Theme.voices[3])
            VStack(alignment: .leading, spacing: 6) {
                (Text(model.who(promise.who, in: record) + "  ").fontWeight(.semibold) + Text(promise.full))
                    .font(Theme.transcript)
                    .fixedSize(horizontal: false, vertical: true)
                if let q = quote {
                    Button(action: play) {
                        HStack(alignment: .firstTextBaseline, spacing: 6) {
                            Image(systemName: playing ? "speaker.wave.2.fill" : "play.fill").font(.caption2).foregroundStyle(Theme.ink)
                            Text(Format.clock(q.at)).font(.caption.monospacedDigit()).foregroundStyle(Theme.ink)
                            (Text(model.who(q.speaker, in: record) + ": ").foregroundStyle(.secondary)
                                + Text("\u{AB}\(q.text)\u{BB}"))
                                .font(Theme.voice(14))
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                    .help("Послушать это место (пробел)")
                }
                if let due = promise.dueLabel(said: record.recorded) {
                    Label(due, systemImage: "calendar").font(.caption).foregroundStyle(Theme.voices[3])
                }
            }
            Spacer(minLength: 12)
            HStack(spacing: 6) {
                Button("В список") { decide("accepted") }.buttonStyle(.borderedProminent)
                Button("Не задача") { decide("rejected") }.buttonStyle(.bordered)
            }
            .controlSize(.small)
        }
        .padding(.vertical, 10)
        .padding(.horizontal, 12)
        .background(picked ? Theme.ink.opacity(0.08) : .clear, in: .rect(cornerRadius: 10))
        .overlay(alignment: .leading) {
            if picked { Theme.ink.frame(width: 3).clipShape(.capsule).padding(.vertical, 8) }
        }
        .contentShape(.rect)
        .onTapGesture(perform: pick)
    }
}
