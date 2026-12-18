import Darwin
import Foundation
import TalkEngine

/// Сколько занимает приложение: память своего процесса и процесса моделей, место на диске.
enum Usage {
    /// Память процесса так, как её считает Мониторинг системы (phys_footprint), вместе с дочерними процессами.
    static func memory(_ pid: Int32) -> UInt64 {
        var info = rusage_info_v4()
        let ok = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: rusage_info_t?.self, capacity: 1) { proc_pid_rusage(pid, RUSAGE_INFO_V4, $0) }
        }
        var total = ok == 0 ? info.ri_phys_footprint : 0
        // Воркер - это uv, а модели держит его дочерний python.
        var kids = [pid_t](repeating: 0, count: 64)
        let n = proc_listchildpids(pid, &kids, Int32(kids.count * MemoryLayout<pid_t>.size))
        for k in kids.prefix(Int(max(0, n))) where k > 0 { total += memory(k) }
        return total
    }

    static var appMemory: UInt64 { memory(getpid()) }

    /// Размер папки на диске, без следования ссылкам.
    static func size(_ url: URL) -> UInt64 {
        guard let e = FileManager.default.enumerator(at: url, includingPropertiesForKeys: [.totalFileAllocatedSizeKey, .isSymbolicLinkKey],
                                                     options: [], errorHandler: nil) else { return 0 }
        var total: UInt64 = 0
        for case let f as URL in e {
            let v = try? f.resourceValues(forKeys: [.totalFileAllocatedSizeKey, .isSymbolicLinkKey])
            if v?.isSymbolicLink == true { continue }
            total += UInt64(v?.totalFileAllocatedSize ?? 0)
        }
        return total
    }

    static func text(_ bytes: UInt64) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    /// Папки с весами моделей, которыми пользуется приложение.
    static var modelDirs: [(String, URL)] {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let hf = home.appendingPathComponent(".cache/huggingface/hub")
        return [
            ("Распознавание", home.appendingPathComponent(".cache/gigaam")),
            ("Голоса и паузы", hf.appendingPathComponent("models--mlx-community--Nemotron-3-Diarization-8bit")),
            ("Отпечатки голосов", Models.dir.appendingPathComponent("speaker")),
            ("Поиск по смыслу", hf.appendingPathComponent("models--intfloat--multilingual-e5-small")),
            ("Помощник, точный", hf.appendingPathComponent("models--mlx-community--Qwen3-14B-4bit")),
            ("Помощник, точный, большой", hf.appendingPathComponent("models--mlx-community--Qwen3.6-27B-4bit")),
            ("Помощник, быстрый", hf.appendingPathComponent("models--mlx-community--gemma-4-e4b-it-4bit")),
            ("Помощник, быстрый, прежний", hf.appendingPathComponent("models--mlx-community--Qwen3-8B-4bit")),
            ("Компоненты распознавания", Paths.environment),
        ]
    }
}
