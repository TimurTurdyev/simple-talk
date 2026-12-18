import Foundation

/// Даты в ISO 8601 с миллисекундами: отметки времени с телефона приходят в мс и сравниваются "чьё позже", усечённые
/// до секунды они проигрывали своему же оригиналу. Читаются и старые файлы, где долей секунды нет.
enum ISODate {
    static let style = Date.ISO8601FormatStyle(includingFractionalSeconds: true)

    static func encode(_ d: Date, _ encoder: Encoder) throws {
        // Форматтер долей секунды отбрасывает хвост, и .583 выходит .582; миллисекунды дописываем сами.
        var (s, ms) = Int64((d.timeIntervalSince1970 * 1000).rounded()).quotientAndRemainder(dividingBy: 1000)
        if ms < 0 { (s, ms) = (s - 1, ms + 1000) }
        var c = encoder.singleValueContainer()
        try c.encode(String(Date(timeIntervalSince1970: Double(s)).formatted(.iso8601).dropLast()) + String(format: ".%03dZ", ms))
    }

    static func decode(_ decoder: Decoder) throws -> Date {
        let c = try decoder.singleValueContainer()
        let s = try c.decode(String.self)
        guard let d = try? style.parse(s) else { throw DecodingError.dataCorruptedError(in: c, debugDescription: "не дата ISO 8601: \(s)") }
        return d
    }
}

extension JSONDecoder {
    /// Даты в ISO 8601, как пишут хранилище, API и рекордер.
    public static let iso: JSONDecoder = {
        let d = JSONDecoder()
        d.dateDecodingStrategy = .custom(ISODate.decode)
        return d
    }()
}

extension JSONEncoder {
    public static let iso: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .custom(ISODate.encode)
        return e
    }()

    /// Для файлов, которые читает человек: с отступами и стабильным порядком ключей.
    public static let pretty: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .custom(ISODate.encode)
        return e
    }()

    /// Для API: стабильный порядок ключей без отступов.
    public static let wire: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        e.dateEncodingStrategy = .custom(ISODate.encode)
        return e
    }()
}
