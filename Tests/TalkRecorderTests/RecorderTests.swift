import Foundation
import Testing
import TalkCore
import TalkEngine
@testable import TalkRecorder

/// Сырые float32 48 кГц моно: seconds секунд синуса или тишины.
func writeTrack(_ url: URL, seconds: Double, tone: Bool) throws {
    let n = Int(seconds * 48000)
    let samples = (0..<n).map { tone ? Float(sin(Double($0) * 2 * .pi * 440 / 48000)) * 0.5 : 0 }
    try samples.withUnsafeBufferPointer { Data(buffer: $0) }.write(to: url)
}

func probe(_ file: URL) async throws -> (channels: Int, duration: Double) {
    let out = try await Exec.run("ffprobe", ["-v", "error", "-show_entries", "stream=channels:format=duration", "-of", "default=nw=1", file.path])
    var channels = 0, duration = 0.0
    for line in String(decoding: out, as: UTF8.self).split(separator: "\n") {
        let kv = line.split(separator: "=")
        if kv.first == "channels" { channels = Int(kv[1]) ?? 0 }
        if kv.first == "duration" { duration = Double(kv[1]) ?? 0 }
    }
    return (channels, duration)
}

@Suite(.enabled(if: Exec.has("ffmpeg") && Exec.has("ffprobe"), "нужны ffmpeg и ffprobe"))
struct RecorderTests {
    func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("rec-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    @Test func mixKeepsLongerTrack() async throws {
        let dir = try tempDir()
        // Звук собеседника пришёл не весь: дорожка системы короче, но запись должна быть по длинной.
        try writeTrack(dir.appendingPathComponent("mic.f32"), seconds: 3, tone: true)
        try writeTrack(dir.appendingPathComponent("sys.f32"), seconds: 1, tone: true)
        let out = try #require(try await Mixer.mix(dir, to: dir.appendingPathComponent("a.m4a")))
        let p = try await probe(out)
        #expect(p.channels == 2)
        #expect(abs(p.duration - 3) < 0.1, "длительность \(p.duration)")
    }

    @Test func missingSystemTrackStillSaves() async throws {
        let dir = try tempDir()
        try writeTrack(dir.appendingPathComponent("mic.f32"), seconds: 2, tone: true)
        let out = try #require(try await Mixer.mix(dir, to: dir.appendingPathComponent("a.m4a")))
        #expect(try await probe(out).channels == 2)
    }

    @Test func emptyRecordingIsDropped() async throws {
        let dir = try tempDir()
        try writeTrack(dir.appendingPathComponent("mic.f32"), seconds: 0.01, tone: false)
        #expect(try await Mixer.mix(dir, to: dir.appendingPathComponent("a.m4a")) == nil)
    }

    @Test func recoversInterruptedRecording() async throws {
        let root = try tempDir()
        let dir = root.appendingPathComponent("2026-10-19_15-00-00")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try writeTrack(dir.appendingPathComponent("mic.f32"), seconds: 2, tone: true)
        try writeTrack(dir.appendingPathComponent("sys.f32"), seconds: 2, tone: true)
        let started = try #require(CallRecorder.date(dir))
        try Session(started: started, app: "Телемост", marks: [Mark(at: 1, note: "счёт")], saved: false).save(dir)

        let saved = root.appendingPathComponent("2026-10-19_14-00-00")
        try FileManager.default.createDirectory(at: saved, withIntermediateDirectories: true)
        try writeTrack(saved.appendingPathComponent("mic.f32"), seconds: 1, tone: true)
        try Session(started: started, app: "", marks: [], saved: true).save(saved)
        #expect(Session.unfinished(in: root).map(\.lastPathComponent) == [dir.lastPathComponent], "сохранённую запись не трогаем")

        let engine = Engine(store: try Store(dir: root.appendingPathComponent("records"))) { _, _ in Transcript() }
        let recs = await CallRecorder(engine: engine, root: root).recover()
        let r = try #require(recs.first)
        #expect(recs.count == 1)
        #expect(r.title == "Созвон 19.10.2026 15:00 (Телемост)")
        #expect(r.marks == [Mark(at: 1, note: "счёт")])
        #expect(r.settings.stereo && r.status == .queued)
        #expect(FileManager.default.fileExists(atPath: r.files[0]))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("mic.f32").path), "сырые дорожки удалены")
        #expect(Session.unfinished(in: root).isEmpty)
    }
}

@Suite struct CallRuleTests {
    @Test func startsAfterHoldEndsAfterRelease() {
        let zoom = MicUsers.App(bundleID: "us.zoom.xos", name: "zoom.us", pid: 10)
        let chrome = MicUsers.App(bundleID: "com.google.Chrome", name: "Chrome", pid: 11)
        var rule = CallRule(startAfter: 5, endAfter: 15)
        let t0 = Date()
        #expect(rule.update([zoom], at: t0) == nil)
        #expect(rule.update([], at: t0.addingTimeInterval(2)) == nil, "короткое касание микрофона - не созвон")
        #expect(rule.update([zoom], at: t0.addingTimeInterval(3)) == nil)
        #expect(rule.update([zoom, chrome], at: t0.addingTimeInterval(9)) == .started(zoom))
        #expect(rule.update([chrome], at: t0.addingTimeInterval(10)) == nil, "второе приложение созвон не подменяет")
        #expect(rule.update([zoom], at: t0.addingTimeInterval(12)) == nil, "вернулся - отсчёт конца сброшен")
        #expect(rule.update([], at: t0.addingTimeInterval(20)) == nil)
        #expect(rule.update([], at: t0.addingTimeInterval(36)) == .ended(zoom))
        #expect(rule.call == nil)
    }
}
