import Foundation
import Testing
@testable import TalkModels

@Suite struct EchoCancelTests {
    /// Речеподобный сигнал: шумовые слоги по 0.2-0.5 с с паузами, как реплики.
    static func voice(_ n: Int, seed: UInt64) -> [Float] {
        var g = SystemRandomNumberGenerator.Seeded(seed)
        var out = [Float](repeating: 0, count: n)
        var i = 0
        while i < n {
            let len = Int.random(in: 3200...8000, using: &g)
            let amp = Float.random(in: 0.05...0.2, using: &g)
            for j in i..<min(n, i + len) { out[j] = amp * Float.random(in: -1...1, using: &g) }
            i += len + Int.random(in: 1600...6400, using: &g)
        }
        return out
    }

    static func energy(_ x: [Float]) -> Double { x.reduce(0) { $0 + Double($1 * $1) } }

    @Test func removesEchoKeepsOwnVoice() {
        let rate = 16000, n = rate * 40
        // Первые 30 с говорит собеседник, с 20-й секунды - сам человек: 10 с вместе, потом только он.
        var far = Self.voice(n, seed: 2), near = Self.voice(n, seed: 1)
        for i in (30 * rate)..<n { far[i] = 0 }
        for i in 0..<(20 * rate) { near[i] = 0 }
        // Колонка -> комната -> микрофон: задержка 30 мс, отражения, эхо на 6 дБ тише собеседника.
        var echo = [Float](repeating: 0, count: n)
        for (d, g) in [(480, Float(0.5)), (560, -0.2), (900, 0.12), (2400, 0.05)] {
            for i in d..<n { echo[i] += far[i - d] * g }
        }
        let mic = zip(near, echo).map { $0 + $1 }
        guard let clean = EchoCancel.clean(mic: mic, far: far) else {
            Issue.record("эхо не замечено")
            return
        }
        func db(_ a: Range<Int>, _ x: [Float], _ y: [Float]) -> Double {
            10 * log10(Self.energy(Array(x[a])) / Self.energy(Array(y[a])))
        }
        // Говорит только собеседник: от эха почти ничего не осталось.
        let farOnly = (2 * rate)..<(18 * rate)
        #expect(db(farOnly, echo, clean) > 25, "эхо ослаблено на \(db(farOnly, echo, clean)) дБ")
        // Говорит только сам человек: его речь не тронута.
        let nearOnly = (31 * rate)..<(39 * rate)
        let diff = zip(clean, near).map { $0 - $1 }
        #expect(db(nearOnly, near, diff) > 20, "своя речь изменилась на \(-db(nearOnly, near, diff)) дБ")
    }

    @Test func noEchoLeavesTrackAlone() {
        let n = 16000 * 40
        let near = Self.voice(n, seed: 3), far = Self.voice(n, seed: 4)
        #expect(EchoCancel.clean(mic: near, far: far) == nil, "в наушниках эха нет: дорожка как есть")
    }
}

extension SystemRandomNumberGenerator {
    /// Повторяемый генератор для тестов (SplitMix64).
    struct Seeded: RandomNumberGenerator {
        var state: UInt64
        init(_ seed: UInt64) { state = seed }
        mutating func next() -> UInt64 {
            state &+= 0x9E37_79B9_7F4A_7C15
            var z = state
            z = (z ^ (z >> 30)) &* 0xBF58_476D_1CE4_E5B9
            z = (z ^ (z >> 27)) &* 0x94D0_49BB_1331_11EB
            return z ^ (z >> 31)
        }
    }
}
