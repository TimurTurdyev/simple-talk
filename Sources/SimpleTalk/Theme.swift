import AppKit
import SwiftUI
import TalkCore
import TalkEngine

/// Цвета и шрифты приложения. Голос узнаётся по цвету везде: лента, реплики, список.
enum Theme {
    /// Чернильные тона голосов: различимы между собой и не спорят с текстом; в тёмной теме светлее.
    static let voices: [Color] = [
        dynamic(0x3E4BA8, 0x8F9BF0), // чернила
        dynamic(0x3F7F52, 0x7CC791), // мох
        dynamic(0x8E4F86, 0xD291C9), // слива
        dynamic(0xA8742A, 0xE2B266), // охра
        dynamic(0x3F7489, 0x7FBCD2), // сланец
        dynamic(0xA4513C, 0xE39A86), // ржавчина
    ]

    static let recording = Color(nsColor: NSColor(srgbRed: 0.90, green: 0.28, blue: 0.30, alpha: 1))

    /// Цвет человека: один и тот же на карте, в списке и на его странице. Чернила - это вы,
    /// охра занята под сроки и спорные места, поэтому их не берём.
    static func person(_ name: String) -> Color {
        let h = name.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) & 0xFFFF }
        let pool = [voices[1], voices[2], voices[4], voices[5]]
        return pool[h % pool.count]
    }

    /// Акцент приложения - чернила из иконки.
    static let ink = voices[0]

    /// Бумага: фон страниц, холодный белый с уклоном в чернила; в тёмной теме - ночь.
    static let paper = dynamic(0xFAFAFD, 0x191B2B)

    static let months = ["января", "февраля", "марта", "апреля", "мая", "июня", "июля", "августа", "сентября", "октября", "ноября", "декабря"]

    /// "17 октября", а для прошлых лет - "17 октября 2025".
    static func day(_ d: Date) -> String {
        let c = Calendar.current.dateComponents([.year, .month, .day], from: d)
        let thisYear = Calendar.current.component(.year, from: Date())
        return "\(c.day!) \(months[c.month! - 1])" + (c.year! == thisYear ? "" : " \(c.year!)")
    }

    /// "17 октября, 14:30".
    static func when(_ d: Date) -> String {
        day(d) + ", " + Format.time(d)
    }

    /// Слова людей - антиквой PT Serif (вшита в приложение, OFL); без неё - системная New York.
    static let serif = NSFont(name: "PT Serif", size: 12) != nil

    static func voice(_ size: CGFloat, bold: Bool = false) -> Font {
        serif ? .custom(bold ? "PT Serif Bold" : "PT Serif", size: size)
            : .system(size: size, weight: bold ? .bold : .regular, design: .serif)
    }

    /// Текст разговора: расшифровка читается как документ.
    static let transcript = voice(16)
    static let title = voice(24, bold: true)
    static let headline = voice(30, bold: true)

    static func dynamic(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat(hex >> 16 & 0xFF) / 255, green: CGFloat(hex >> 8 & 0xFF) / 255,
                           blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
        })
    }
}

/// Страница раздела: заголовок с подписью и содержимое в колонке читаемой ширины.
struct Page<Content: View, Trailing: View>: View {
    let title: String
    var subtitle: String?
    var width: CGFloat
    @ViewBuilder var trailing: () -> Trailing
    @ViewBuilder var content: () -> Content

    /// width - предел колонки: текст читается в узкой, списки и календарь занимают больше.
    init(_ title: String, subtitle: String? = nil, width: CGFloat = 720,
         @ViewBuilder trailing: @escaping () -> Trailing = { EmptyView() },
         @ViewBuilder content: @escaping () -> Content) {
        self.title = title
        self.subtitle = subtitle
        self.width = width
        self.trailing = trailing
        self.content = content
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 28) {
                HStack(alignment: .firstTextBaseline) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(title).font(Theme.headline).fixedSize(horizontal: false, vertical: true)
                        if let subtitle { Text(subtitle).foregroundStyle(.secondary) }
                    }
                    Spacer(minLength: 16)
                    trailing()
                }
                content()
            }
            .frame(maxWidth: width, alignment: .leading)
            .padding(.horizontal, width > 1000 ? 32 : 48)
            .padding(.top, 36)
            .padding(.bottom, 48)
            .frame(maxWidth: .infinity)
        }
    }
}

/// Подзаголовок раздела внутри страницы.
struct SectionTitle: View {
    let text: String
    var count: Int?

    init(_ text: String, count: Int? = nil) {
        self.text = text
        self.count = count
    }

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            Text(text).font(.system(size: 15, weight: .semibold))
            if let count { Text("\(count)").font(.callout).foregroundStyle(.secondary) }
        }
    }
}

/// Цвет голоса по его месту в записи: первый заговоривший - чернила, второй - мох и так далее.
/// "Я" всегда чернила, а у каждого голоса свой цвет: названный собеседник не должен слиться с "я".
struct VoicePalette {
    private var order: [String: Int] = [:]

    /// me - как в этой записи назван голос "я": с именем он остаётся чернилами.
    init(_ segments: [Seg], me: String? = nil) {
        var speakers: [String] = []
        for s in segments where !s.speaker.isEmpty && !speakers.contains(s.speaker) {
            speakers.append(s.speaker)
        }
        for fixed in ["собеседник", "я", me].compactMap({ $0 }) {
            if let i = speakers.firstIndex(of: fixed) { speakers.insert(speakers.remove(at: i), at: 0) }
        }
        for (i, s) in speakers.enumerated() { order[s] = i }
    }

    func color(_ speaker: String) -> Color {
        guard let i = order[speaker] else { return .secondary }
        return Theme.voices[i % Theme.voices.count]
    }
}

/// Сколько секунд говорил каждый голос.
extension VoicePalette {
    init(_ card: RecordCard) {
        self.init(card.talk.map { Seg(start: 0, end: 0, speaker: $0.speaker, text: "") })
    }
}

func talkTime(_ card: RecordCard) -> [(speaker: String, seconds: Double)] {
    card.talk.map { ($0.speaker, $0.seconds) }
}

func talkTime(_ segments: [Seg]) -> [(speaker: String, seconds: Double)] {
    var sum: [String: Double] = [:]
    var order: [String] = []
    for s in segments where !s.text.trimmingCharacters(in: .whitespaces).isEmpty {
        if sum[s.speaker] == nil { order.append(s.speaker) }
        sum[s.speaker, default: 0] += max(0, s.end - s.start)
    }
    return order.map { ($0, sum[$0]!) }
}

/// Длительность словами: "3 ч 20 мин", "45 мин", "40 с".
extension Theme {
    /// Российский номер группами: +7 900 000-00-01. Остальные - как есть.
    /// Подпись голоса на экране: своя дорожка - "Вы", безымянные метки с заглавной ("Голос 2", "Собеседник").
    static func speaker(_ label: String) -> String {
        if label == "я" { return "Вы" }
        guard label == "собеседник" || label.wholeMatch(of: /голос \d+/) != nil else { return phone(label) }
        return label.prefix(1).uppercased() + label.dropFirst()
    }

    static func phone(_ n: String) -> String {
        let d = n.filter(\.isNumber)
        guard d.count == 11, d.first == "7" || d.first == "8" else { return n }
        let a = Array(d)
        return "+7 \(String(a[1...3])) \(String(a[4...6]))-\(String(a[7...8]))-\(String(a[9...10]))"
    }
}

func spoken(_ seconds: Double) -> String {
    let m = Int(seconds / 60)
    if m >= 60 { return m % 60 == 0 ? "\(m / 60) ч" : "\(m / 60) ч \(m % 60) мин" }
    if m > 0 { return "\(m) мин" }
    return "\(Int(seconds)) с"
}

