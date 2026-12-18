import AppKit
import Observation
import SwiftUI
import TalkCore
import TalkEngine

/// Звонок, который идёт на телефоне, и заметки к нему с Мака.
@MainActor @Observable
final class PhoneCallState {
    var call: PhoneCall
    var notes: [String] = []
    /// Заметки, набранные до того, как телефон назвал файл записи: уйдут, когда он появится.
    @ObservationIgnored var waiting: [(String, Date)] = []

    init(_ call: PhoneCall) {
        self.call = call
    }

    var ended: Bool { call.ended_ms != nil }
}

/// Окно звонка с телефона: Мак перед глазами, пока телефон у уха. Кто это, что ему передать, открытые обещания,
/// прошлый разговор и заметки по ходу, которые потом встанут в расшифровку.
@MainActor
final class PhoneCallPanel {
    private weak var model: AppModel?
    private var panel: NSPanel?
    private var state: PhoneCallState?

    init(model: AppModel) {
        self.model = model
    }

    func handle(_ call: PhoneCall) {
        guard let model else { return }
        if let state, state.call.call_id == call.call_id {
            state.call = call
            flush(state, model)
            return
        }
        guard call.ended_ms == nil else { return }
        let s = PhoneCallState(call)
        state = s
        show(PhoneCallView(state: s, info: CallInfo(call, model: model), add: { [weak self, weak s] text in
            guard let s, let model = self?.model else { return }
            s.notes.append(text)
            s.waiting.append((text, Date()))
            self?.flush(s, model)
        }, close: { [weak self] in self?.close() }))
    }

    private func flush(_ s: PhoneCallState, _ model: AppModel) {
        guard s.call.file != nil else { return }
        for (text, at) in s.waiting { model.engine.addCallNote(text, call: s.call, at: at) }
        s.waiting = []
    }

    private func show(_ view: PhoneCallView) {
        panel?.orderOut(nil)
        let host = NSHostingView(rootView: view)
        host.frame.size = host.fittingSize
        let p = NSPanel(contentRect: host.frame, styleMask: [.nonactivatingPanel, .titled, .closable, .fullSizeContentView],
                        backing: .buffered, defer: false)
        p.titlebarAppearsTransparent = true
        p.titleVisibility = .hidden
        p.contentView = host
        p.isFloatingPanel = true
        p.level = .floating
        p.hidesOnDeactivate = false
        p.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        if let screen = NSScreen.main?.visibleFrame {
            p.setFrameOrigin(NSPoint(x: screen.maxX - host.frame.width - 16, y: screen.maxY - host.frame.height - 12))
        }
        p.orderFrontRegardless()
        panel = p
    }

    private func close() {
        if let state, let model { flush(state, model) }
        panel?.orderOut(nil)
        panel = nil
        state = nil
    }
}

/// Что показать о собеседнике: собирается один раз в начале звонка.
struct CallInfo {
    var name: String
    var known: Bool
    /// Свои задачи и заметки об этом человеке: "вернуть дрель", "спросить про отпуск".
    var own: [String]
    /// "Кто: что" по всем разговорам, где дело касается этого человека.
    var pass: [String]
    var theirs: [Person.Ref]
    var mine: [Person.Ref]
    var last: String?
    var lastDate: Date?

    @MainActor
    init(_ call: PhoneCall, model: AppModel) {
        let digits = { (s: String) in String(s.filter(\.isNumber).suffix(10)) }
        let number = call.number ?? ""
        let byNumber = number.isEmpty ? nil : model.people.first { p in p.numbers.contains { digits($0) == digits(number) } }
        // Звонок мессенджера приходит без номера, только с именем: человек находится по нему, если такой ровно один.
        let byName = call.contact.map { c in model.people.filter { Glossary.samePerson($0.name, c) } }
        let person = byNumber ?? (byName?.count == 1 ? byName?.first : nil)
        name = Theme.phone(person?.name ?? call.contact ?? model.engine.contacts.name(number) ?? (number.isEmpty ? call.app ?? "Скрытый номер" : number))
        known = person != nil || call.contact != nil
        let who = Todo.Person(name: person?.name ?? call.contact ?? "", numbers: (person?.numbers ?? []) + (number.isEmpty ? [] : [number]))
        own = model.todos.filter { !$0.done && $0.person?.same(who) == true }
            .sorted { ($0.dueDate ?? .distantFuture) < ($1.dueDate ?? .distantFuture) }
            .prefix(5)
            .map { t in t.heading + (t.dueDate.map { " (\(Theme.day($0))" + (t.dueTime.map { ", \($0)" } ?? "") + ")" } ?? "") }
        pass = (known ? People.about(name, in: model.records) : []).map { ref in
            let who = Voices.speaker(ref.promise.who, model.record(ref.record)?.names ?? [:])
            return "\(who): \(ref.promise.what)"
        }
        // Отклонённые и сомнительные предложения во время звонка только мешают.
        theirs = Array((person?.theirs ?? []).filter(\.promise.open).prefix(5))
        mine = Array((person?.mine ?? []).filter(\.promise.open).prefix(5))
        let card = person?.records.first.flatMap { model.record($0) }
        last = card.map { Notify.plain($0.summary) }.flatMap { $0.isEmpty ? nil : String($0.split(separator: "\n").first ?? "") }
        lastDate = card?.recorded
    }
}

private struct PhoneCallView: View {
    let state: PhoneCallState
    let info: CallInfo
    let add: (String) -> Void
    let close: () -> Void
    @State private var draft = ""
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Image(systemName: state.call.direction == "in" ? "phone.arrow.down.left" : "phone.arrow.up.right")
                    .foregroundStyle(Theme.voices[1])
                VStack(alignment: .leading, spacing: 1) {
                    Text(info.name).font(.headline).lineLimit(1)
                    TimelineView(.periodic(from: .now, by: 1)) { t in
                        Text(status(t.date)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("Закрыть", action: close).controlSize(.small)
            }
            if !info.own.isEmpty {
                block("Не забыть", info.own)
            }
            if !info.pass.isEmpty {
                block("Передать или спросить", info.pass)
            }
            if !info.theirs.isEmpty {
                block("\(info.name): обещания", info.theirs.map { line($0.promise) })
            }
            if !info.mine.isEmpty {
                block("Вы обещали", info.mine.map { line($0.promise) })
            }
            if let last = info.last {
                block("В прошлый раз" + (info.lastDate.map { ", " + Format.date($0) } ?? ""), [last])
            }
            if info.own.isEmpty && info.pass.isEmpty && info.theirs.isEmpty && info.mine.isEmpty && info.last == nil {
                Text(info.known ? "Открытых дел нет." : "С этим номером ещё не говорили.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Divider()
            ForEach(Array(state.notes.enumerated()), id: \.offset) { _, n in
                Label(n, systemImage: "note.text").font(.callout)
            }
            TextField(state.ended ? "Заметка к звонку" : "Заметка по ходу разговора", text: $draft)
                .textFieldStyle(.roundedBorder)
                .focused($focused)
                .onSubmit {
                    let t = draft.trimmingCharacters(in: .whitespaces)
                    guard !t.isEmpty else { return }
                    add(t)
                    draft = ""
                }
            Text("Заметки встанут в расшифровку этого звонка, когда запись придёт с телефона.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(14)
        .frame(width: 400)
    }

    private func status(_ now: Date) -> String {
        let start = Date(timeIntervalSince1970: Double(state.call.started_ms ?? Int(now.timeIntervalSince1970 * 1000)) / 1000)
        let end = state.call.ended_ms.map { Date(timeIntervalSince1970: Double($0) / 1000) }
        let sec = Int(max(0, (end ?? now).timeIntervalSince(start)))
        let time = String(format: "%d:%02d", sec / 60, sec % 60)
        return end == nil ? "Идёт звонок, \(time)" : "Звонок закончился, \(time)"
    }

    private func line(_ p: Promise) -> String {
        p.what + (p.dueWords.isEmpty ? "" : " (\(p.dueWords))")
    }

    private func block(_ title: String, _ lines: [String]) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.caption.weight(.semibold)).foregroundStyle(.secondary)
            ForEach(Array(lines.enumerated()), id: \.offset) { _, l in
                Text("- " + l).font(.callout).fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
