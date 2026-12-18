import SwiftUI
import TalkCore
import TalkEngine

/// Карта связей: в центре вы, вокруг люди. Чем ближе к центру, тем недавнее был разговор;
/// чем крупнее точка, тем больше говорили. Линии между людьми - общие разговоры. Клик - страница человека.
struct RelationsMap: View {
    @Environment(AppModel.self) private var model
    let people: [Person]
    @State private var hover: String?

    struct Node {
        var person: Person
        var point: CGPoint
        var radius: CGFloat
        var color: Color
        /// Подпись справа от точки или слева: так соседние подписи не наезжают друг на друга.
        var labelRight: Bool
    }

    /// Полуоси колец: карта шире, чем выше, и люди раскладываются по эллипсу, а не теснятся в круге посередине.
    static func axes(_ size: CGSize) -> CGSize {
        CGSize(width: max(size.width / 2 - 120, 60), height: max(size.height / 2 - 30, 60))
    }

    var body: some View {
        GeometryReader { g in
            let nodes = layout(in: g.size)
            let center = CGPoint(x: g.size.width / 2, y: g.size.height / 2)
            ZStack {
                Canvas { ctx, size in
                    // Кольца давности: неделя, месяц, давнее.
                    let ax = Self.axes(size)
                    for (k, label) in [(0.5, "неделя"), (0.78, "месяц"), (1.0, "давно")] {
                        let rx = ax.width * k, ry = ax.height * k
                        ctx.stroke(Path(ellipseIn: CGRect(x: center.x - rx, y: center.y - ry, width: 2 * rx, height: 2 * ry)),
                                   with: .color(.secondary.opacity(0.12)), style: StrokeStyle(lineWidth: 1, dash: [3, 4]))
                        ctx.draw(Text(label).font(.caption2).foregroundStyle(.tertiary), at: CGPoint(x: center.x, y: center.y + ry + 2),
                                 anchor: .top)
                    }
                    // От вас к каждому: толщина - сколько разговоров.
                    for n in nodes {
                        var p = Path()
                        p.move(to: center)
                        p.addLine(to: n.point)
                        let w = min(1 + CGFloat(n.person.records.count) * 0.6, 5)
                        ctx.stroke(p, with: .color(n.color.opacity(hover == n.person.name ? 0.7 : 0.22)), lineWidth: w)
                    }
                    // Люди, которые были в одном разговоре.
                    for (i, a) in nodes.enumerated() {
                        for b in nodes[(i + 1)...] where !Set(a.person.records).isDisjoint(with: b.person.records) {
                            var p = Path()
                            p.move(to: a.point)
                            p.addLine(to: b.point)
                            ctx.stroke(p, with: .color(.secondary.opacity(0.35)), style: StrokeStyle(lineWidth: 1, dash: [2, 3]))
                        }
                    }
                }
                // Вы.
                ZStack {
                    Circle().fill(Theme.ink).frame(width: 34, height: 34)
                    Text("Вы").font(.caption.weight(.semibold)).foregroundStyle(.white)
                }
                .position(center)
                ForEach(nodes, id: \.person.name) { n in
                    NodeView(node: n, highlighted: hover == n.person.name)
                        .position(n.point)
                        .onHover { hover = $0 ? n.person.name : (hover == n.person.name ? nil : hover) }
                        .onTapGesture { model.selection = Nav.person(n.person.name) }
                }
            }
        }
        .frame(height: people.count <= 5 ? 300 : 400)
        .background(Theme.ink.opacity(0.03), in: .rect(cornerRadius: 14))
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Карта связей")
    }

    /// Раскладка по кругу: угол - по порядку, расстояние - по давности последнего разговора.
    private func layout(in size: CGSize) -> [Node] {
        let center = CGPoint(x: size.width / 2, y: size.height / 2)
        let ax = Self.axes(size)
        let maxTalk = max(people.map(\.seconds).max() ?? 1, 1)
        let n = max(people.count, 1)
        return people.enumerated().map { i, p in
            let days = max(0, Date().timeIntervalSince(p.last) / 86400)
            // До недели - внутреннее кольцо, до месяца - среднее, дальше - внешнее.
            // Центр свободен под "Вы": неделя - от 0.3 до 0.5 радиуса, месяц - до 0.78, давнее - до края.
            let k: Double = days <= 7 ? 0.3 + days / 7 * 0.2 : days <= 30 ? 0.5 + (days - 7) / 23 * 0.28 : min(0.95, 0.78 + (days - 30) / 120 * 0.17)
            let angle = Double(i) / Double(n) * 2 * .pi - .pi / 2 + (n.isMultiple(of: 2) ? 0.3 : 0)
            let point = CGPoint(x: center.x + CGFloat(cos(angle) * k) * ax.width, y: center.y + CGFloat(sin(angle) * k) * ax.height)
            let radius = 7 + CGFloat((p.seconds / maxTalk).squareRoot()) * 13
            return Node(person: p, point: point, radius: radius, color: Theme.person(p.name), labelRight: cos(angle) >= -0.01)
        }
    }
}

private struct NodeView: View {
    let node: RelationsMap.Node
    let highlighted: Bool

    var body: some View {
        let open = (node.person.mine + node.person.theirs).filter(\.promise.open).count
        let d = node.radius * 2
        // Точка стоит ровно в своей позиции, подпись сбоку поверх: на размер и центр она не влияет.
        ZStack(alignment: .topTrailing) {
            Circle().fill(node.color).frame(width: d, height: d)
                .overlay(Circle().stroke(Color.primary.opacity(highlighted ? 0.6 : 0), lineWidth: 2))
            if open > 0 {
                Text("\(open)").font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                    .frame(minWidth: 15, minHeight: 15)
                    .background(Theme.voices[3], in: .circle)
                    .offset(x: 5, y: -5)
            }
        }
        .overlay(alignment: node.labelRight ? .leading : .trailing) {
            Text(Theme.phone(node.person.name)).font(.caption.weight(highlighted ? .semibold : .regular)).lineLimit(1).fixedSize()
                .offset(x: node.labelRight ? d + 6 : -(d + 6))
        }
        .contentShape(.circle)
        .help("\(node.person.records.count) \(plural(node.person.records.count, "разговор", "разговора", "разговоров")), \(spoken(node.person.seconds)), последний \(Theme.day(node.person.last))")
    }
}

/// Пульс отношений: с кем ритм разговоров сбился - пора связаться.
struct PulseBlock: View {
    @Environment(AppModel.self) private var model
    let people: [Person]
    @State private var all = false

    var body: some View {
        let rows = people.compactMap { p in Rhythm.of(p.dates).map { (p, $0) } }
            .sorted { ($0.1.overdue ? 0 : 1, -$0.1.sinceDays / max($0.1.usualDays, 1)) < ($1.1.overdue ? 0 : 1, -$1.1.sinceDays / max($1.1.usualDays, 1)) }
        if !rows.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                let late = rows.filter { $0.1.overdue }.count
                HStack(alignment: .firstTextBaseline, spacing: 10) {
                    SectionTitle("Пульс")
                    if late > 0 {
                        Text("пора связаться: \(late)").font(.callout).foregroundStyle(Theme.voices[3])
                    }
                }
                ForEach(rows.prefix(all ? rows.count : 8), id: \.0.name) { p, r in
                    Button { model.selection = Nav.person(p.name) } label: {
                        HStack(spacing: 12) {
                            Circle().fill(r.overdue ? Theme.voices[3] : Theme.voices[1]).frame(width: 8, height: 8)
                            Text(Theme.phone(p.name)).font(.system(size: 14, weight: .medium))
                            Text(r.overdue
                                 ? "обычно \(r.usualText), а не говорили \(Int(r.sinceDays)) \(plural(Int(r.sinceDays), "день", "дня", "дней"))"
                                 : "в ритме: \(r.usualText)")
                                .foregroundStyle(r.overdue ? Theme.voices[3] : Color.secondary)
                            Spacer()
                        }
                        .contentShape(.rect)
                    }
                    .buttonStyle(.plain)
                }
                if rows.count > 8 && !all {
                    Button("Все: \(rows.count)") { all = true }.buttonStyle(.link)
                }
                Text("Ритм виден, когда с человеком было хотя бы три разговора в разные дни.")
                    .font(.caption).foregroundStyle(.tertiary)
            }
        }
    }
}

/// Сколько говорите вы и сколько он - по всем разговорам с ним.
struct TalkBalance: View {
    let person: Person

    var body: some View {
        let total = person.myTalk + person.theirTalk
        if total > 0 {
            let mine = person.myTalk / total
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    Text("Вы говорите \(Int((mine * 100).rounded()))%")
                    Spacer()
                    Text("\(person.name.hasPrefix("+") ? "Собеседник" : person.name) \(100 - Int((mine * 100).rounded()))%")
                }
                .font(.callout)
                GeometryReader { g in
                    HStack(spacing: 2) {
                        Theme.voices[0].frame(width: g.size.width * mine)
                        Theme.voices[1]
                    }
                }
                .frame(height: 8)
                .clipShape(.capsule)
            }
        }
    }
}
