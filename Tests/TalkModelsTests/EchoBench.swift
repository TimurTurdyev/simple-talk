import Foundation
import Testing
@testable import TalkModels

/// Сколько стоит подавление эха на длинном созвоне: ECHO_BENCH=<минуты> swift test -c release -Xswiftc -enable-testing --filter echoBench
@Test(.enabled(if: ProcessInfo.processInfo.environment["ECHO_BENCH"] != nil))
func echoBench() {
    let minutes = Int(ProcessInfo.processInfo.environment["ECHO_BENCH"] ?? "") ?? 10
    let n = 16000 * 60 * minutes
    let near = EchoCancelTests.voice(n, seed: 5), far = EchoCancelTests.voice(n, seed: 6)
    var mic = near
    for i in 480..<n { mic[i] += far[i - 480] * 0.4 }
    let t = Date()
    let out = EchoCancel.clean(mic: mic, far: far)
    print(String(format: "подавление эха, %d мин: %.1f с, дорожка %@", minutes, Date().timeIntervalSince(t), out == nil ? "без изменений" : "очищена"))
}
