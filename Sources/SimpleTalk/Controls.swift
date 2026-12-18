import SwiftUI

/// Поле ввода приложения: выше системного, обычный размер шрифта, мягкая подложка и тонкая рамка.
struct FieldStyle: TextFieldStyle {
    var large = false

    func _body(configuration: TextField<Self._Label>) -> some View {
        configuration
            .textFieldStyle(.plain)
            .font(large ? .title3 : .body)
            .padding(.horizontal, large ? 12 : 10)
            .padding(.vertical, large ? 10 : 8)
            .background(Color.primary.opacity(0.05), in: .rect(cornerRadius: 9))
            .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(Color.primary.opacity(0.12)))
    }
}

extension TextFieldStyle where Self == FieldStyle {
    static var field: FieldStyle { FieldStyle() }
    static var bigField: FieldStyle { FieldStyle(large: true) }
}

/// Отметка "сделано": крупный кружок вместо системного чекбокса, в который трудно попасть.
struct Check: View {
    @Binding var on: Bool
    var size: CGFloat = 19

    var body: some View {
        Button { on.toggle() } label: {
            Image(systemName: on ? "checkmark.circle.fill" : "circle")
                .font(.system(size: size))
                .foregroundStyle(on ? AnyShapeStyle(Theme.ink) : AnyShapeStyle(.secondary))
                .contentTransition(.symbolEffect(.replace))
                .frame(width: size + 6, height: size + 6)
                .contentShape(.rect)
        }
        .buttonStyle(.plain)
        // Кружок стоит вровень с первой строкой текста рядом.
        .alignmentGuide(.firstTextBaseline) { d in d[VerticalAlignment.center] + 5 }
        .help(on ? "Отметить как не сделанное" : "Отметить как сделанное")
    }
}

/// Переключатель с подписью в том же виде, что и отметка "сделано".
struct CheckLabel: View {
    let title: String
    @Binding var on: Bool

    var body: some View {
        Button { on.toggle() } label: {
            HStack(spacing: 6) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 17))
                    .foregroundStyle(on ? AnyShapeStyle(Theme.ink) : AnyShapeStyle(.secondary))
                Text(title)
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
    }
}

/// Поиск в боковой панели: на всю её ширину, с крестиком очистки; ⌘F ставит в него курсор.
struct SearchField: View {
    @Binding var text: String
    var prompt = "Поиск по разговорам"
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing: 7) {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField(prompt, text: $text)
                .textFieldStyle(.plain)
                .font(.body)
                .focused($focused)
                .onExitCommand { text = ""; focused = false }
                // Окно ставит курсор в первое поле само; поиску он нужен только по щелчку или ⌘F.
                .onAppear { DispatchQueue.main.async { focused = false } }
            if !text.isEmpty {
                Button { text = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(.secondary) }
                    .buttonStyle(.plain)
                    .help("Очистить")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color.primary.opacity(0.07), in: .rect(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(focused ? Theme.ink.opacity(0.6) : .clear, lineWidth: 1.5))
        .background {
            Button("") { focused = true }.keyboardShortcut("f").hidden()
        }
    }
}

/// Кнопка под длинным списком: SwiftUI строит каждую строку целиком, и тысячи строк сразу занимают гигабайты.
struct MoreButton: View {
    let left: Int
    let action: () -> Void

    var body: some View {
        if left > 0 {
            Button(action: action) {
                Text("Показать ещё \(min(left, 200)) из \(left)").frame(maxWidth: .infinity)
            }
            .controlSize(.large)
            .padding(.top, 8)
        }
    }
}
