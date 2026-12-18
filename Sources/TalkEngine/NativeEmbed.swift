import Foundation
import TalkModels

/// Векторы смысла в самом движке, без воркера. Модель держится в памяти, пока ею пользуются,
/// и выгружается после пяти минут без запросов: на слабой машине эти 500 МБ нужнее распознаванию.
actor NativeEmbed {
    static let shared = NativeEmbed()

    private var model: Embedder?
    private var release: Task<Void, Never>?

    static var dir: URL { Models.dir.appendingPathComponent("onnx/e5") }

    static var available: Bool {
        guard ProcessInfo.processInfo.environment["SIMPLE_TALK_WORKER_EMBED"] != "1" else { return false }
        let fm = FileManager.default
        return fm.fileExists(atPath: dir.appendingPathComponent("model.onnx").path)
            && fm.fileExists(atPath: dir.appendingPathComponent("tokenizer.json").path)
    }

    func vectors(_ texts: [String], query: Bool) throws -> [[Float]] {
        if model == nil {
            model = try Embedder(model: Self.dir.appendingPathComponent("model.onnx"), tokenizer: Self.dir.appendingPathComponent("tokenizer.json"))
        }
        release?.cancel()
        release = Task { [weak self] in
            try? await Task.sleep(for: .seconds(300))
            if !Task.isCancelled { await self?.unload() }
        }
        return try texts.map { text in try model!(text, query: query).map { ($0 * 100_000).rounded() / 100_000 } }
    }

    private func unload() {
        model = nil
    }
}
