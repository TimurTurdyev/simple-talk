import Foundation
import TalkCore

/// Исправления хозяина из его правок: распознанное слово -> как он его написал. Живёт рядом с записями.
public final class FixBook: Sendable {
    private let file: URL
    private let map: Shared<[String: String]>

    public init(file: URL) {
        self.file = file
        map = Shared((try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode([String: String].self, from: $0) } ?? [:])
    }

    public var all: [String: String] { map.value }

    public func learn(old: String, new: String) {
        let pairs = Fixes.pairs(old: old, new: new)
        guard !pairs.isEmpty else { return }
        let data = map.withLock { m -> Data? in
            for (heard, right) in pairs {
                m[heard] = right
                // Вернул слово как было: прежнее исправление больше не нужно.
                m.removeValue(forKey: Vote.norm(right))
            }
            return try? JSONEncoder().encode(m)
        }
        try? data?.save(to: file)
    }
}
