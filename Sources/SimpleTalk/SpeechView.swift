import AppKit
import SwiftUI
import TalkCore
import TalkEngine
import UniformTypeIdentifiers

/// "Как вы говорите": доля речи, темп, перебивания, слова-паразиты - за разговор или за месяц.
struct SpeechBlock: View {
    let stats: SpeechStats
    var hours: Double?
    var compact = false

    var body: some View {
        if compact { table } else { tiles }
    }

    /// На обзоре - крупными цифрами; доля речи там уже есть полосой выше.
    private var tiles: some View {
        VStack(alignment: .leading, spacing: 12) {
            SectionTitle("Как вы говорите")
            HStack(spacing: 12) {
                if let wpm = stats.wordsPerMinute {
                    StatTile(value: "\(Int(wpm.rounded()))", label: "слов в минуту" + (wpm > 170 ? ", быстро" : wpm < 100 ? ", неторопливо" : ""))
                }
                StatTile(value: "\(stats.interrupted)", label: "перебили собеседника")
                StatTile(value: "\(stats.interruptedBy)", label: "перебили вас")
                if stats.longest > 0 { StatTile(value: spoken(stats.longest), label: "самый длинный монолог") }
            }
            if let f = stats.fillersPer100, !stats.topFillers.isEmpty {
                Text("Слова-паразиты: \(String(format: "%.1f", f)) на сотню слов, чаще всего "
                    + stats.topFillers.map { "\"\($0.word)\" \($0.count)" }.joined(separator: ", "))
                    .foregroundStyle(.secondary)
            }
            if let hours {
                Text("За последние 30 дней, \(spoken(hours * 3600)) разговоров с раздельными голосами.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
    }

    private var table: some View {
        VStack(alignment: .leading, spacing: compact ? 6 : 12) {
            SectionTitle("Как вы говорите")
            Grid(alignment: .leading, horizontalSpacing: 18, verticalSpacing: 6) {
                if let share = stats.share {
                    row("Доля речи", "\(Int((share * 100).rounded()))%")
                }
                if let wpm = stats.wordsPerMinute {
                    row("Темп", "\(Int(wpm.rounded())) слов в минуту" + (wpm > 170 ? ", быстро" : wpm < 100 ? ", неторопливо" : ""))
                }
                row("Перебили", perHour(stats.interrupted, "собеседника"))
                row("Вас перебили", perHour(stats.interruptedBy, nil))
                if stats.longest > 0 { row("Самый длинный монолог", spoken(stats.longest)) }
                if let f = stats.fillersPer100, !stats.topFillers.isEmpty {
                    row("Слова-паразиты", "\(String(format: "%.1f", f)) на сотню слов: "
                        + stats.topFillers.map { "\"\($0.word)\" \($0.count)" }.joined(separator: ", "))
                }
            }
            .font(compact ? .callout : .body)
        }
    }

    private func row(_ k: String, _ v: String) -> some View {
        GridRow {
            Text(k).foregroundStyle(.secondary)
            Text(v)
        }
    }

    private func perHour(_ n: Int, _ whom: String?) -> String {
        guard let hours, hours > 0.1, !compact else { return "\(n) \(plural(n, "раз", "раза", "раз"))" }
        return "\(n) \(plural(n, "раз", "раза", "раз")), \(String(format: "%.1f", Double(n) / hours)) в час"
    }
}

/// Отрывок разговора: выбрать реплики, скопировать текст, сохранить звук.
struct ShareClipSheet: View {
    @Environment(\.dismiss) private var dismiss
    let record: Record
    // Снимок: если запись поменяется, пока окно открыто, номера реплик не уедут за край.
    @State private var replies: [Reply]
    @State private var from: Int
    @State private var to: Int

    init(record: Record, replies: [Reply], from: Int, to: Int) {
        self.record = record
        _replies = State(initialValue: replies)
        _from = State(initialValue: from)
        _to = State(initialValue: to)
    }

    private var picked: [Reply] { Array(replies[min(from, to)...max(from, to)]) }

    private var text: String {
        "\(record.title), \(Theme.when(record.recorded))\n\n" + picked.map {
            "[\(Format.clock($0.start))] " + ($0.speaker.isEmpty ? "" : "\($0.speaker): ") + $0.text
        }.joined(separator: "\n")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Отрывок").font(.headline)
            HStack {
                Picker("С", selection: $from) { ForEach(replies.indices, id: \.self) { Text(label($0)).tag($0) } }
                Picker("по", selection: $to) { ForEach(replies.indices, id: \.self) { Text(label($0)).tag($0) } }
            }
            ScrollView {
                Text(text).font(Theme.voice(14)).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(height: 200)
            .padding(10)
            .background(Color.primary.opacity(0.04), in: .rect(cornerRadius: 8))
            HStack {
                Text("\(Format.clock(picked.first!.start)) - \(Format.clock(picked.last!.end))").foregroundStyle(.secondary)
                Spacer()
                Button("Скопировать текст") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                }
            }
            Divider()
            HStack {
                ShareAudio(record: record, range: (picked.first!.start - 0.3)...(picked.last!.end + 0.3),
                           name: "\(record.title) \(Format.clock(picked.first!.start).replacingOccurrences(of: ":", with: "."))")
                Spacer()
                Button("Закрыть") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 560)
    }

    private func label(_ i: Int) -> String {
        "\(Format.clock(replies[i].start)) \(replies[i].speaker): \(replies[i].text.prefix(30))"
    }
}
