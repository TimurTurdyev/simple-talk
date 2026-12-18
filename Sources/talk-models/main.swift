import Foundation
import Synchronization
import TalkModels

// Проверка распознавания в движке: talk-models <папка модели> <ref.json набора> <куда гипотезы> [--int8]
// Гипотезы - {файл: текст}, как у замеров на Python, чтобы сравнить построчно.
// talk-models vad <silero_vad.onnx> <звук> - куски речи, как get_speech_timestamps в воркере.

let args = CommandLine.arguments

/// Каналы файла по 16 кГц, не больше двух.
func channels(_ file: URL) throws -> [[Float]] {
    let probe = Process()
    probe.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    probe.arguments = ["ffprobe", "-v", "error", "-select_streams", "a:0", "-show_entries", "stream=channels", "-of", "csv=p=0", file.path]
    let pp = Pipe()
    probe.standardOutput = pp
    try probe.run()
    let text = String(decoding: pp.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    probe.waitUntilExit()
    let n = min(Int(text.split(separator: ",").first.map(String.init) ?? "1") ?? 1, 2)
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = ["ffmpeg", "-nostdin", "-v", "error", "-i", file.path, "-map", "0:a:0", "-f", "s16le", "-acodec", "pcm_s16le",
                   "-ac", String(n), "-ar", "16000", "-"]
    let pipe = Pipe()
    p.standardOutput = pipe
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let samples = data.withUnsafeBytes { raw in raw.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
    return (0..<n).map { c in stride(from: c, to: samples.count, by: n).map { samples[$0] } }
}

func json(_ value: Any) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: value, options: [.sortedKeys]), as: UTF8.self)
}

// talk-models chunks <silero_vad.onnx> <звук> - куски распознавания по VAD, как chunks() воркера.
if args.count > 1 && args[1] == "chunks" {
    let vad = try SileroVAD(model: URL(fileURLWithPath: args[2]))
    let pcm = try load(URL(fileURLWithPath: args[3]))
    let spans = SileroVAD.speech(try vad.probabilities(Cutting.louder(pcm)), length: pcm.count, Cutting.vadOptions)
    let chunks = Cutting.chunks(spans, total: Double(pcm.count) / 16000)
    print(json(chunks.map { [$0.start, $0.end, $0.from ?? NSNull(), $0.to ?? NSNull()] as [Any] }))
    exit(0)
}
// talk-models diarize <папка выгрузки> <звук> - реплики по голосам, как diarize() воркера на transformers.
if args.count > 1 && args[1] == "diarize" {
    let d = try Diarizer(dir: URL(fileURLWithPath: args[2]))
    let pcm = try load(URL(fileURLWithPath: args[3]))
    let t0 = Date()
    let turns = Cutting.ordered(try d.speech(pcm))
    FileHandle.standardError.write(String(format: "разбивка %.1f с\n", Date().timeIntervalSince(t0)).data(using: .utf8)!)
    print(json(turns.map { [$0.start, $0.end, $0.voice] as [Any] }))
    exit(0)
}
// talk-models voiceprint <модель> <звук> <с> <до> - отпечаток куска.
if args.count > 1 && args[1] == "voiceprint" {
    let v = try Voiceprint(model: URL(fileURLWithPath: args[2]))
    let pcm = try load(URL(fileURLWithPath: args[3]))
    let a = Int(Double(args[4])! * 16000), b = min(pcm.count, Int(Double(args[5])! * 16000))
    print(json(try v(pcm[a..<b])))
    exit(0)
}
// talk-models asr <папка моделей> <звук> <mono|stereo|auto> [--diarize] [--int8] [--other] - запрос asr целиком.
if args.count > 1 && args[1] == "asr" {
    let files = ModelFiles(root: URL(fileURLWithPath: args[2]), int8: args.contains("--int8"))
    let ch = try channels(URL(fileURLWithPath: args[3]))
    let names = ["я", "собеседник"]
    let split = args[4]
    var tracks: [Speech.Track]
    if ch.count == 2, split == "stereo" || (split == "auto" && Cutting.separated(ch[0], ch[1])) {
        tracks = [(names[0], ch[0]), (names[1], ch[1])]
    } else {
        tracks = [("", ch.count == 2 ? zip(ch[0], ch[1]).map { ($0 + $1) / 2 } : ch[0])]
    }
    let req = SpeechRequest(models: ["v3_e2e_rnnt", "v3_rnnt"], names: names, diarize: args.contains("--diarize"),
                            diarizeOther: args.contains("--other"))
    let t0 = Date()
    let stages = Mutex<[String: Date]>([:])
    let res = try Speech.transcribe(tracks, req, files: files) { stage, _, _ in
        stages.withLock { if $0[stage] == nil { $0[stage] = Date() } }
    }
    let marks = stages.withLock { $0 }.sorted { $0.value < $1.value }
    for (i, m) in marks.enumerated() {
        let next = i + 1 < marks.count ? marks[i + 1].value : Date()
        FileHandle.standardError.write(String(format: "  %@ %.1f с\n", m.key, next.timeIntervalSince(m.value)).data(using: .utf8)!)
    }
    var usage = rusage()
    getrusage(RUSAGE_SELF, &usage)
    FileHandle.standardError.write(String(format: "%.1f с, пик %d МБ\n", Date().timeIntervalSince(t0), usage.ru_maxrss / 1024 / 1024).data(using: .utf8)!)
    print(json(["duration": res.duration, "voices": res.voices,
                "chunks": res.chunks.map { ["start": $0.start, "end": $0.end, "speaker": $0.speaker, "hyps": $0.hyps] as [String: Any] }]))
    exit(0)
}
// talk-models embed <папка e5> <texts.json> [--vectors] - номера кусков токенизатора и векторы, как embed воркера.
if args.count > 1 && args[1] == "embed" {
    let dir = URL(fileURLWithPath: args[2])
    let texts = try JSONDecoder().decode([String].self, from: Data(contentsOf: URL(fileURLWithPath: args[3])))
    let tok = try Unigram(file: dir.appendingPathComponent("tokenizer.json"))
    var out: [String: Any] = ["ids": texts.map { t -> [Int] in
        let ids = tok.encode(t)
        return [tok.bos] + ids.prefix(510) + [tok.eos]
    }]
    if args.contains("--vectors") {
        let e = try Embedder(model: dir.appendingPathComponent("model.onnx"), tokenizer: dir.appendingPathComponent("tokenizer.json"))
        let t0 = Date()
        out["vectors"] = try texts.map { try e($0, query: false) }
        FileHandle.standardError.write(String(format: "%d текстов, %.1f с\n", texts.count, Date().timeIntervalSince(t0)).data(using: .utf8)!)
    }
    print(json(out))
    exit(0)
}
// talk-models load <папка моделей> - сколько грузится каждая модель.
if args.count > 1 && args[1] == "load" {
    let files = ModelFiles(root: URL(fileURLWithPath: args[2]))
    func time(_ name: String, _ f: () throws -> Any) rethrows {
        let t0 = Date()
        _ = try f()
        print(String(format: "%@ %.2f с", name, Date().timeIntervalSince(t0)))
    }
    try time("vad") { try SileroVAD(model: files.vad) }
    try time("v3_e2e_rnnt") { try Gigaam(dir: files.gigaam("v3_e2e_rnnt"), int8: true) }
    try time("v3_rnnt") { try Gigaam(dir: files.gigaam("v3_rnnt"), int8: true) }
    try time("разбивка") { try Diarizer(dir: files.diarization) }
    try time("отпечатки") { try Voiceprint(model: files.voiceprint) }
    exit(0)
}
if args.count > 1 && args[1] == "vad" {
    let vad = try SileroVAD(model: URL(fileURLWithPath: args[2]))
    let pcm = try load(URL(fileURLWithPath: args[3]))
    let probs = try vad.probabilities(pcm)
    var o = SileroVAD.Options(threshold: 0.35, maxSpeechS: 18, minSilenceMs: 300, speechPadMs: 0)
    o.minSpeechMs = 250
    let spans = SileroVAD.speech(probs, length: pcm.count, o)
    print(spans.map { "\($0.start)-\($0.end)" }.joined(separator: " "))
    exit(0)
}
let dir = URL(fileURLWithPath: args[1]), refs = URL(fileURLWithPath: args[2]), out = URL(fileURLWithPath: args[3])
let model = try Gigaam(dir: dir, int8: args.contains("--int8"))
struct Ref: Decodable { var file: String }
let list = try JSONDecoder().decode([Ref].self, from: Data(contentsOf: refs))
let base = refs.deletingLastPathComponent()

func load(_ file: URL) throws -> [Float] {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = ["ffmpeg", "-nostdin", "-v", "error", "-i", file.path, "-f", "s16le", "-ac", "1", "-ar", "16000", "-"]
    let pipe = Pipe()
    p.standardOutput = pipe
    try p.run()
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    return data.withUnsafeBytes { raw in raw.bindMemory(to: Int16.self).map { Float($0) / 32768 } }
}

var hyps: [String: String] = [:]
var audio: [(String, [Float])] = []
for r in list { audio.append((r.file, try load(base.appendingPathComponent(r.file)))) }
let t0 = Date()
for (name, pcm) in audio { hyps[name] = try model.recognize(pcm).text }
let took = Date().timeIntervalSince(t0)
try JSONSerialization.data(withJSONObject: hyps, options: [.prettyPrinted, .sortedKeys]).write(to: out)
#if os(Windows)
print(String(format: "%d записей, %.1f с", hyps.count, took))
#else
var usage = rusage()
getrusage(RUSAGE_SELF, &usage)
// На Маке ru_maxrss в байтах, на Linux - в килобайтах.
#if os(macOS)
let peak = usage.ru_maxrss / 1024 / 1024
#else
let peak = usage.ru_maxrss / 1024
#endif
print(String(format: "%d записей, %.1f с, пик памяти %d МБ", hyps.count, took, peak))
#endif
