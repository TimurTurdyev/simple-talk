import SwiftUI
import TalkCore
import TalkEngine

/// "Спросить разговоры": вопрос по всем записям, ответ только по найденным отрывкам, со ссылками на места.
struct AskView: View {
    @Environment(AppModel.self) private var model
    @State private var question = ""
    @FocusState private var focused: Bool

    /// Примеры из своих данных: с кем недавно говорили и какие есть темы. Имя ставится через двоеточие,
    /// чтобы не склонять его ("с Борисом Зуевым").
    private var examples: [String] {
        var out = ["Что я обещал сделать на этой неделе?"]
        if let p = model.people.filter({ !$0.name.hasPrefix("+") }).max(by: { $0.last < $1.last }) {
            out.append("\(p.name): о чём договорились в последний раз?")
        }
        if let t = model.topics.first(where: { !$0.archived }) {
            out.append("Что решили по теме \u{AB}\(t.name)\u{BB}?")
        }
        out.append("Кто просил перезвонить и когда?")
        return out
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 36) {
                        if model.helper.answers.isEmpty && model.helper.asking == nil {
                            intro
                        }
                        ForEach(Array(model.helper.answers.enumerated()), id: \.offset) { i, a in
                            AnswerView(answer: a).id(i)
                        }
                        if !model.helper.answers.isEmpty && model.helper.asking == nil {
                            more
                        }
                        if let q = model.helper.asking {
                            VStack(alignment: .leading, spacing: 10) {
                                Text(q).font(.system(size: 17, weight: .semibold))
                                    .padding(.horizontal, 14).padding(.vertical, 9)
                                    .background(Theme.ink.opacity(0.08), in: .rect(cornerRadius: 12))
                                HStack(spacing: 8) {
                                    ProgressView().controlSize(.small)
                                    Text("Ищу по разговорам...").foregroundStyle(.secondary)
                                }
                            }
                            .id("asking")
                        }
                    }
                    .frame(maxWidth: 760, alignment: .leading)
                    .padding(.horizontal, 48)
                    .padding(.vertical, 36)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: model.helper.answers.count) { _, n in
                    withAnimation { proxy.scrollTo(n - 1, anchor: .top) }
                }
                .onChange(of: model.helper.asking) { _, q in
                    if q != nil { withAnimation { proxy.scrollTo("asking", anchor: .bottom) } }
                }
            }
            HStack(alignment: .bottom, spacing: 10) {
                TextField("Спросите о своих разговорах", text: $question, axis: .vertical)
                    .textFieldStyle(.plain)
                    .font(.system(size: 15))
                    .lineLimit(1...5)
                    .focused($focused)
                    .onSubmit(send)
                    .padding(.vertical, 4)
                Button(action: send) {
                    Image(systemName: "arrow.up").font(.system(size: 14, weight: .bold)).foregroundStyle(.white)
                        .frame(width: 30, height: 30)
                        .background(canSend ? Theme.ink : Color.secondary.opacity(0.4), in: .circle)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .help("Спросить (Return)")
            }
            .padding(.leading, 16)
            .padding(.trailing, 8)
            .padding(.vertical, 8)
            .background(Theme.paper, in: .rect(cornerRadius: 18))
            .overlay(RoundedRectangle(cornerRadius: 18).strokeBorder(focused ? Theme.ink.opacity(0.55) : Color.primary.opacity(0.14), lineWidth: focused ? 1.5 : 1))
            .shadow(color: .black.opacity(0.06), radius: 8, y: 2)
            .frame(maxWidth: 760)
            .padding(.horizontal, 48)
            .padding(.top, 10)
            .padding(.bottom, 18)
            .frame(maxWidth: .infinity)
        }
        .onAppear { focused = true }
    }

    private var intro: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Спросите о своих разговорах").font(Theme.headline)
            Text("Ответ строится только по вашим записям, у каждого утверждения - ссылка на место, где это прозвучало. "
                + "Всё считается на этом Маке.")
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            VStack(alignment: .leading, spacing: 8) {
                Text("Например").font(.callout).foregroundStyle(.secondary)
                ForEach(examples, id: \.self) { e in
                    ExampleQuestion(text: e) {
                        question = e
                        send()
                    }
                }
            }
            .padding(.top, 10)
        }
    }

    /// После ответа: что ещё спросить и как начать заново.
    private var more: some View {
        let asked = Set(model.helper.answers.map(\.question))
        let left = examples.filter { !asked.contains($0) }
        return VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(left.isEmpty ? "Спросите своё" : "Ещё спросить").font(.callout).foregroundStyle(.secondary)
                Spacer()
                Button("Начать заново") { model.helper.clearAnswers() }.buttonStyle(.link)
            }
            ForEach(left, id: \.self) { e in
                ExampleQuestion(text: e) {
                    question = e
                    send()
                }
            }
        }
        .frame(maxWidth: 520)
    }

    private var canSend: Bool {
        !question.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && model.helper.asking == nil
    }

    private func send() {
        guard canSend else { return }
        model.helper.ask(question)
        question = ""
    }
}

/// Готовый вопрос: щелчок задаёт его сразу.
private struct ExampleQuestion: View {
    let text: String
    let action: () -> Void
    @State private var hover = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                Image(systemName: "text.bubble").foregroundStyle(Theme.ink)
                Text(text).foregroundStyle(.primary)
                Spacer(minLength: 8)
                Image(systemName: "arrow.up.right").font(.caption.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 11)
            .background(Color.primary.opacity(hover ? 0.06 : 0.03), in: .rect(cornerRadius: 10))
            .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Color.primary.opacity(0.07)))
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .frame(maxWidth: 520, alignment: .leading)
        .onHover { hover = $0 }
    }
}

struct AnswerView: View {
    @Environment(AppModel.self) private var model
    let answer: Assistant.Answer

    /// Ссылки [n] в ответе - щелчком на место в записи.
    private var linked: AttributedString {
        var out = AttributedString(answer.text)
        for m in answer.text.matches(of: /\[(\d+)\]/) {
            guard let n = Int(m.1), n >= 1, n <= answer.sources.count, let r = Range(m.range, in: out) else { continue }
            out[r].link = URL(string: "cite://\(n)")
            out[r].foregroundColor = Theme.ink
        }
        return out
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(answer.question).font(.system(size: 17, weight: .semibold))
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Theme.ink.opacity(0.08), in: .rect(cornerRadius: 12))
            Text(linked)
                .font(Theme.transcript)
                .lineSpacing(4)
                .textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
                .environment(\.openURL, OpenURLAction { url in
                    guard let n = Int(url.host() ?? ""), n >= 1, n <= answer.sources.count else { return .discarded }
                    let s = answer.sources[n - 1]
                    model.open(s.record, at: s.passage.start)
                    return .handled
                })
            // Ответа нет, но поиск что-то нашёл: показываем ближайшие места, пусть человек проверит сам.
            let shown = answer.cited.isEmpty ? Array(answer.sources.indices.prefix(3)).map { $0 + 1 } : answer.cited
            if answer.cited.isEmpty {
                Text(answer.sources.isEmpty
                     ? "По записям ничего не нашлось. Попробуйте назвать человека, тему или день: \"что обсуждали с Глебом про поставку\"."
                     : "Точного ответа нет. Ближе всего по смыслу эти места:")
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if !shown.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(shown, id: \.self) { n in
                        let s = answer.sources[n - 1]
                        Button { model.open(s.record, at: s.passage.start) } label: {
                            HStack(alignment: .firstTextBaseline, spacing: 10) {
                                Text("[\(n)]").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                                VStack(alignment: .leading, spacing: 2) {
                                    Text("\(model.record(s.record).map(model.title) ?? s.title), \(Theme.day(s.date)), \(Format.clock(s.passage.start))")
                                        .font(.callout.weight(.medium))
                                    Text(s.passage.text.replacingOccurrences(of: "\n", with: " "))
                                        .font(.callout)
                                        .foregroundStyle(.secondary)
                                        .lineLimit(2)
                                }
                            }
                            .padding(10)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .background(Theme.ink.opacity(0.06), in: .rect(cornerRadius: 10))
                            .contentShape(.rect)
                        }
                        .buttonStyle(.plain)
                        .help("Открыть запись на этом месте")
                    }
                }
            }
        }
    }
}
