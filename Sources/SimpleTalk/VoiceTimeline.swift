import SwiftUI
import TalkCore

/// Лента разговора: у каждого голоса своя дорожка, куски речи - отрезки его цвета, вертикальная линия - где сейчас плеер.
/// Клик или перетаскивание переносит плеер; отметки записи - флажки сверху.
struct VoiceTimeline: View {
    let segments: [Seg]
    let marks: [Mark]
    let duration: Double
    let time: Double
    let palette: VoicePalette
    let seek: (Double) -> Void

    @State private var hover: Double?

    private var lanes: [String] {
        var seen = Set<String>()
        return segments.map(\.speaker).filter { seen.insert($0).inserted }
    }

    private let laneHeight: CGFloat = 9
    private let gap: CGFloat = 5

    var body: some View {
        let lanes = lanes.isEmpty ? [""] : lanes
        let height = CGFloat(lanes.count) * (laneHeight + gap) + 8
        Canvas { ctx, size in
            guard duration > 0 else { return }
            let x = { (t: Double) in CGFloat(t / duration) * size.width }
            for (i, lane) in lanes.enumerated() {
                let y = 8 + CGFloat(i) * (laneHeight + gap)
                ctx.fill(Path(roundedRect: CGRect(x: 0, y: y + laneHeight / 2 - 0.5, width: size.width, height: 1), cornerRadius: 0.5),
                         with: .color(.secondary.opacity(0.18)))
                let color = palette.color(lane)
                for s in segments where s.speaker == lane {
                    let r = CGRect(x: x(s.start), y: y, width: max(1.5, x(s.end) - x(s.start)), height: laneHeight)
                    ctx.fill(Path(roundedRect: r, cornerRadius: 2), with: .color(s.start <= time ? color : color.opacity(0.55)))
                }
            }
            for m in marks {
                var flag = Path()
                flag.move(to: CGPoint(x: x(m.at), y: 0))
                flag.addLine(to: CGPoint(x: x(m.at) + 5, y: 2.5))
                flag.addLine(to: CGPoint(x: x(m.at), y: 5))
                ctx.fill(flag, with: .color(.orange))
            }
            if let h = hover {
                ctx.fill(Path(CGRect(x: x(h) - 0.5, y: 0, width: 1, height: size.height)), with: .color(.secondary.opacity(0.5)))
            }
            ctx.fill(Path(roundedRect: CGRect(x: x(time) - 1, y: 0, width: 2, height: size.height), cornerRadius: 1),
                     with: .color(.primary))
        }
        .frame(height: height)
        .contentShape(.rect)
        .gesture(DragGesture(minimumDistance: 0).onChanged { v in
            guard duration > 0, let w = width else { return }
            seek(min(max(0, Double(v.location.x / w) * duration), duration))
        })
        .onContinuousHover { phase in
            if case .active(let p) = phase, let w = width, duration > 0 {
                hover = Double(p.x / w) * duration
            } else {
                hover = nil
            }
        }
        .background(GeometryReader { g in Color.clear.preference(key: WidthKey.self, value: g.size.width) })
        .onPreferenceChange(WidthKey.self) { width = $0 }
        .overlay(alignment: .topLeading) {
            if let h = hover, let w = width, duration > 0 {
                Text(Format.clock(h))
                    .font(.caption2.monospacedDigit())
                    .padding(.horizontal, 4)
                    .background(.background, in: .rect(cornerRadius: 3))
                    .offset(x: min(max(0, CGFloat(h / duration) * w - 14), w - 40), y: -16)
                    .allowsHitTesting(false)
            }
        }
        .help("Кто когда говорил. Клик - слушать с этого места")
    }

    @State private var width: CGFloat?

    private struct WidthKey: PreferenceKey {
        static let defaultValue: CGFloat? = nil
        static func reduce(value: inout CGFloat?, nextValue: () -> CGFloat?) { value = nextValue() ?? value }
    }
}

/// Доли голосов одной полоской: в списке записей и в легенде.
struct ShareBar: View {
    let shares: [(speaker: String, seconds: Double)]
    let palette: VoicePalette

    var body: some View {
        let total = max(shares.reduce(0) { $0 + $1.seconds }, 0.001)
        GeometryReader { g in
            HStack(spacing: 1.5) {
                ForEach(shares, id: \.speaker) { s in
                    palette.color(s.speaker)
                        .frame(width: max(2, g.size.width * s.seconds / total - 1.5))
                }
            }
        }
        .frame(height: 4)
        .clipShape(.capsule)
    }
}
