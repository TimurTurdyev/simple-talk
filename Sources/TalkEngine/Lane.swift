import Foundation

/// На машине с небольшой памятью модель текста и модели распознавания вместе не помещаются: тяжёлая работа
/// (расшифровка, вызов модели) идёт по очереди. На большой памяти очередь не включается.
public actor Lane {
    public static let shared = Lane()
    public static let needed = ProcessInfo.processInfo.physicalMemory < 20 << 30
    private var busy = false
    private var waiters: [CheckedContinuation<Void, Never>] = []

    public func run<T: Sendable>(_ body: @Sendable () async throws -> T) async throws -> T {
        guard Self.needed else { return try await body() }
        while busy { await withCheckedContinuation { waiters.append($0) } }
        busy = true
        defer {
            busy = false
            let woken = waiters
            waiters = []
            woken.forEach { $0.resume() }
        }
        return try await body()
    }
}
