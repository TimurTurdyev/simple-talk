import AppKit
import EventKit
import SwiftUI
import TalkCore
import TalkEngine
import UserNotifications

/// Уведомления macOS; клик по уведомлению открывает раздел приложения.
enum Notify {
    static func request() {
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    static func send(title: String, body: String, open: String? = nil) {
        let c = UNMutableNotificationContent()
        c.title = title
        c.body = body
        if let open { c.userInfo = ["open": open] }
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
    }

    /// Markdown выжимки в простой текст для уведомления: без решёток и звёздочек, первые строки.
    static func plain(_ md: String) -> String {
        md.split(separator: "\n").filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("#") }
            .map { $0.trimmingCharacters(in: CharacterSet(charactersIn: "*- ").union(.whitespaces)) }
            .filter { !$0.isEmpty }.prefix(4).joined(separator: "\n")
    }
}

/// Уведомления о своих задачах со временем срока: одно на задачу, снимается, когда сделано, удалено или срок сдвинули.
@MainActor
final class TaskReminders {
    private var planned: [String: String] = [:]
    private var asked = false
    private var cleaned = false

    func update(_ todos: [Todo]) {
        let now = Date()
        var want: [String: (at: Date, text: String)] = [:]
        for t in todos where !t.done && !t.deleted && t.dueTime != nil {
            if let at = t.dueAt, at > now { want[t.id] = (at, t.heading.isEmpty ? "Задача без названия" : t.heading) }
        }
        let next = want.mapValues { "\($0.at.timeIntervalSince1970)|\($0.text)" }
        let center = UNUserNotificationCenter.current()
        if !cleaned {
            // Задачи могли удалить, пока приложение было закрыто: их напоминания от прошлого запуска снимаются.
            cleaned = true
            let keep = Set(want.keys.map { "task:" + $0 })
            center.getPendingNotificationRequests { reqs in
                let stale = reqs.map(\.identifier).filter { $0.hasPrefix("task:") && !keep.contains($0) }
                UNUserNotificationCenter.current().removePendingNotificationRequests(withIdentifiers: stale)
            }
        }
        guard next != planned else { return }
        center.removePendingNotificationRequests(withIdentifiers: planned.keys.filter { next[$0] != planned[$0] }.map { "task:" + $0 })
        if !want.isEmpty && !asked {
            asked = true
            center.requestAuthorization(options: [.alert, .sound]) { granted, _ in
                if !granted { Log.error("напоминания", "нет разрешения на уведомления") }
            }
        }
        for (id, w) in want where planned[id] != next[id] {
            let c = UNMutableNotificationContent()
            c.title = "Срок задачи"
            c.body = w.text
            c.sound = .default
            c.userInfo = ["open": Nav.task(id)]
            let when = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: w.at)
            center.add(UNNotificationRequest(identifier: "task:" + id, content: c,
                                             trigger: UNCalendarNotificationTrigger(dateMatching: when, repeats: false))) { error in
                if let error { Log.error("напоминания", error) }
            }
        }
        planned = next
    }
}

/// Перед встречей из Календаря (за 15 минут) показывает подготовку по её участникам, если с ними уже говорили.
/// Раз в час заодно проверяет, не пора ли считать итог недели.
@MainActor
final class MeetingWatch {
    private weak var model: AppModel?
    private let store = EKEventStore()
    private var timer: Timer?
    private var shown = Set<String>()
    private let panel = PrepPanel()
    private var ticks = 0

    init(model: AppModel) {
        self.model = model
    }

    func start() {
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.tick() }
        }
        tick()
    }

    /// Доступ к Календарю спрашивается, только когда пользователь включил подсказки.
    static func requestAccess() async -> Bool {
        (try? await EKEventStore().requestFullAccessToEvents()) ?? false
    }

    private func tick() {
        guard let model else { return }
        ticks += 1
        if ticks % 60 == 1 { Task { await model.helper.weeklyIfDue() } }
        guard UserDefaults.standard.bool(forKey: "meetingPrep"), EKEventStore.authorizationStatus(for: .event) == .fullAccess,
              model.helper.on else { return }
        let now = Date()
        let events = store.events(matching: store.predicateForEvents(withStart: now, end: now.addingTimeInterval(15 * 60), calendars: nil))
        for e in events where !e.isAllDay && e.startDate > now {
            let id = (e.calendarItemIdentifier) + "-" + String(e.startDate.timeIntervalSince1970)
            guard !shown.contains(id) else { continue }
            let people = Self.match(e, model.people, selfName: model.engine.me.value)
            guard let person = people.first else { continue }
            shown.insert(id)
            Task {
                guard let note = await model.helper.brief(person) else { return }
                panel.show(title: e.title ?? "Встреча", person: person.name, start: e.startDate, text: note.text) {
                    model.selection = Nav.person(person.name)
                    NSApp.activate()
                }
            }
        }
    }

    /// Участники встреч около момента записи, кроме самого пользователя; без доступа к Календарю - никого.
    nonisolated static func attendees(near date: Date) -> [String] {
        guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else { return [] }
        let store = EKEventStore()
        let events = store.events(matching: store.predicateForEvents(withStart: date.addingTimeInterval(-30 * 60),
                                                                     end: date.addingTimeInterval(10 * 60), calendars: nil))
        return events.filter { !$0.isAllDay }.flatMap { $0.attendees ?? [] }.filter { !$0.isCurrentUser }.compactMap(\.name)
    }

    /// Люди из записей, которые есть среди участников встречи или в её названии.
    static func match(_ e: EKEvent, _ people: [Person], selfName: String) -> [Person] {
        let names = (e.attendees ?? []).compactMap { $0.name } + [e.title ?? ""]
        let hay = names.joined(separator: " ").lowercased()
        return people.filter { p in
            guard !p.name.hasPrefix("+"), !p.name.hasPrefix("голос") else { return false }
            let first = String(p.name.lowercased().split(separator: " ").first ?? "")
            return first.count >= 3 && hay.contains(first)
        }
    }
}

/// Окошко подготовки в углу экрана; не забирает фокус.
@MainActor
final class PrepPanel {
    private var panel: NSPanel?

    func show(title: String, person: String, start: Date, text: String, open: @escaping () -> Void) {
        panel?.orderOut(nil)
        let mins = max(0, Int(start.timeIntervalSinceNow / 60))
        let view = PrepView(title: title, person: person, minutes: mins, text: text) { [weak self] go in
            if go { open() }
            self?.panel?.orderOut(nil)
            self?.panel = nil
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
    }
}

private struct PrepView: View {
    let title: String
    let person: String
    let minutes: Int
    let text: String
    let answer: (Bool) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Image(systemName: "person.crop.circle.badge.clock").font(.system(size: 22)).foregroundStyle(Theme.voices[0])
                VStack(alignment: .leading, spacing: 1) {
                    Text("Через \(minutes) мин: \(title)").font(.headline).lineLimit(1)
                    Text("Что помнить о разговорах с: \(person)").font(.callout).foregroundStyle(.secondary)
                }
            }
            ScrollView {
                Text((try? AttributedString(markdown: text, options: .init(interpretedSyntax: .inlineOnlyPreservingWhitespace))) ?? AttributedString(text))
                    .font(.system(size: 13, design: .serif))
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 220)
            HStack {
                Spacer()
                Button("Закрыть") { answer(false) }
                Button("Открыть") { answer(true) }.buttonStyle(.borderedProminent)
            }
        }
        .padding(14)
        .frame(width: 420)
        .background(.regularMaterial, in: .rect(cornerRadius: 14))
    }
}
