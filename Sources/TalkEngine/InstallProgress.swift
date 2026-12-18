import Foundation

/// Ход первой установки для окна: этап простыми словами и доля, когда она известна. Строки установщика
/// и закачки моделей разбираются здесь; названия компонентов наружу не идут.
public struct InstallProgress: Equatable, Sendable {
    public var text = "Готовлю установку"
    /// 0...1, nil - сколько осталось, неизвестно.
    public var fraction: Double?
    var sizes: [String: Double] = [:]
    var downloadedMB: Double = 0

    public init() {}

    public mutating func feed(_ raw: String) {
        let line = raw.trimmingCharacters(in: .whitespaces)
        if line.hasPrefix("Using CPython") || line.hasPrefix("Creating virtual environment") {
            text = "Готовлю установку"
            fraction = nil
        } else if let m = line.wholeMatch(of: /Downloading (\S+).*\((\d+(?:\.\d+)?)\s*(KiB|MiB|GiB)\)/) {
            let n = Double(m.2) ?? 0
            sizes[String(m.1)] = m.3 == "GiB" ? n * 1024 : m.3 == "KiB" ? n / 1024 : n
            text = downloadedMB < 1 ? "Скачиваю компоненты" : downloading
            fraction = nil
        } else if let m = line.wholeMatch(of: /Downloaded (\S+)/) {
            downloadedMB += sizes[String(m.1)] ?? 0
            text = downloading
        } else if line.hasPrefix("Prepared ") || line.hasPrefix("Installed ") {
            text = "Устанавливаю компоненты"
            fraction = nil
        } else if let m = line.wholeMatch(of: /программы: (\d+) из (\d+) МБ/), let done = Double(m.1), let total = Double(m.2), total > 0 {
            text = "Скачиваю программы для звука: \(Int(done)) из \(Int(total)) МБ"
            fraction = min(done / total, 1)
        } else if let m = line.wholeMatch(of: /модели: (\d+) из (\d+) МБ/), let done = Double(m.1), let total = Double(m.2), total > 0 {
            text = "Скачиваю модели: \(Int(done)) из \(Int(total)) МБ"
            fraction = min(done / total, 1)
        }
    }

    private var downloading: String { "Скачиваю компоненты: \(Int(downloadedMB.rounded())) МБ" }
}
