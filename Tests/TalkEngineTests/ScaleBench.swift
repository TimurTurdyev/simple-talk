#if os(macOS)
import Foundation
import Testing
import TalkCore
@testable import TalkEngine

/// Замер на большой библиотеке: STORE_BENCH=<папка с records> swift test --filter scaleBench
@Test(.enabled(if: ProcessInfo.processInfo.environment["STORE_BENCH"] != nil))
func scaleBench() throws {
    let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["STORE_BENCH"]!)
    func time<T>(_ label: String, _ body: () throws -> T) rethrows -> T {
        let t = Date()
        let v = try body()
        print(String(format: "%-28@ %8.0f мс", label as NSString, Date().timeIntervalSince(t) * 1000))
        return v
    }
    func memory() -> Double {
        var info = task_vm_info_data_t()
        var n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
        _ = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
        return Double(info.phys_footprint) / 1_048_576
    }
    let before = memory()
    let store = try time("открыть хранилище") { try Store(dir: dir.appendingPathComponent("records")) }
    print(String(format: "память на записи             %8.0f МБ", memory() - before))
    let all = time("список") { store.cards() }
    _ = time("люди") { People.build(all, contacts: [:], selfName: "") }
    _ = time("поиск: слово есть") { store.search("гарантия").count }
    _ = time("поиск: слова нет") { store.search("абракадабра").count }
    _ = time("открыть запись") { try? store.get(all[1500].id) }
    _ = try time("правка одной записи") { try store.update(all[0].id) { $0.title = "x" } }
    print("записей", all.count)
}


/// Индекс по смыслу на 3000 записей по 30 отрывков: MEANING_BENCH=1 swift test -c release --filter meaningBench
@Test(.enabled(if: ProcessInfo.processInfo.environment["MEANING_BENCH"] != nil))
func meaningBench() throws {
    let dir = try tempDir()
    var ix = MeaningIndex(dir: dir)
    var rng = SystemRandomNumberGenerator()
    let words = "поставка договор склад оплата сертификат модуль машина номер среда цена гарантия".split(separator: " ")
    for r in 0..<3000 {
        let passages = (0..<30).map { i in Passage(start: Double(i), end: Double(i + 1),
                                                     text: (0..<80).map { _ in String(words.randomElement(using: &rng)!) }.joined(separator: " ")) }
        let vectors = (0..<30).map { _ in (0..<384).map { _ in Float.random(in: -1...1, using: &rng) } }
        try ix.put(String(format: "%012x", r), hash: "h", passages: passages, vectors: vectors)
    }
    var t = Date()
    let loaded = MeaningIndex(dir: dir)
    print("чтение индекса", Int(Date().timeIntervalSince(t) * 1000), "мс,", loaded.entries.count, "записей")
    let q = (0..<384).map { _ in Float.random(in: -1...1, using: &rng) }
    t = Date()
    let hits = loaded.score(q, stems: MeaningIndex.stemHashes("цена гарантии на модуль"))
    print("поиск по 90 000 отрывкам", Int(Date().timeIntervalSince(t) * 1000), "мс,", hits.count)
}

/// Скачивание моделей по сети: MODELS_NET=1 swift test --filter modelsDownload
@Test(.enabled(if: ProcessInfo.processInfo.environment["MODELS_NET"] != nil))
func modelsDownload() async throws {
    let dir = try tempDir()
    setenv("SIMPLE_TALK_DATA", dir.path, 1)
    let small = Models.core.first { $0.path.hasSuffix("tokenizer.model") }!
    let voice = Models.core.first { $0.path.hasSuffix(".onnx") }!
    // Половина файла уже есть: докачка с места обрыва, сумма сходится.
    let part = Models.url(voice).appendingPathExtension("part")
    try FileManager.default.createDirectory(at: part.deletingLastPathComponent(), withIntermediateDirectories: true)
    var req = URLRequest(url: voice.origin)
    req.setValue("bytes=0-\(voice.size / 2 - 1)", forHTTPHeaderField: "Range")
    try await URLSession.shared.data(for: req).0.write(to: part)
    let t = Date()
    try await Models.download(small) { _ in }
    try await Models.download(voice) { _ in }
    print("скачано за", Int(Date().timeIntervalSince(t) * 1000), "мс")
    #expect(Models.missing([small, voice]).isEmpty)
    #expect(try Models.sha256(Models.url(voice)) == voice.sha256)
}

/// Сходство записей по словам на наборе расшифровок: TOPIC_BENCH=<папка items> swift test --filter topicWordsBench
@Test(.enabled(if: ProcessInfo.processInfo.environment["TOPIC_BENCH"] != nil))
func topicWordsBench() throws {
    let dir = URL(fileURLWithPath: ProcessInfo.processInfo.environment["TOPIC_BENCH"]!)
    struct Item: Decodable { struct S: Decodable { var text: String }; var segments: [S] }
    var docs: [(String, [String: Int])] = []
    for f in try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: nil) where f.pathExtension == "json" {
        let it = try JSONDecoder().decode(Item.self, from: Data(contentsOf: f))
        docs.append((f.deletingPathExtension().lastPathComponent, Topic.terms(it.segments.map(\.text).joined(separator: " "))))
    }
    var df: [String: Int] = [:]
    for (_, t) in docs { for k in t.keys { df[k, default: 0] += 1 } }
    var pairs: [(Double, String, String)] = []
    for i in docs.indices { for j in docs.indices where j > i {
        pairs.append((Topic.similarity(docs[i].1, docs[j].1, df: df, count: docs.count), docs[i].0, docs[j].0))
    } }
    for p in pairs.sorted(by: { $0.0 > $1.0 }).prefix(12) { print(String(format: "%.3f  %@  |  %@", p.0, p.1, p.2)) }
}
#endif
