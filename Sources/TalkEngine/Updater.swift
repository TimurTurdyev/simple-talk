import Foundation
import TalkCore

/// Новая версия из скачанного архива: подпись ключом выпуска, сумма как в манифесте, внутри то же приложение
/// нужной версии с целой подписью, и только тогда оно встаёт на место старого. Записи и настройки лежат отдельно и не трогаются.
public enum Updater {
    public enum Failure: LocalizedError, Equatable {
        case signature
        case sum
        case foreign(String)
        case translocated
        case noAccess(String)

        public var errorDescription: String? {
            switch self {
            case .signature: return "архив не подписан ключом выпуска Simple Talk, ставить его нельзя"
            case .sum: return "архив скачался не целиком или подменён: сумма не сходится"
            case .foreign(let why): return why
            case .translocated: return "приложение запущено не из папки \"Программы\": перенесите его туда и обновите снова"
            case .noAccess(let dir): return "нет прав на запись в \(dir)"
            }
        }
    }

    public static func install(zip: URL, sha256: String, signature: String, version: String, over app: URL,
                               keys: [String] = UpdateSignature.releaseKeys) async throws {
        guard try UpdateSignature.isValid(signature, file: zip, keys: keys) else { throw Failure.signature }
        guard try Store.hash([zip.path]).0 == sha256.lowercased() else { throw Failure.sum }
        // Приложение, открытое прямо из загрузок, macOS запускает из временной копии только для чтения.
        guard !app.path.contains("/AppTranslocation/") else { throw Failure.translocated }
        let fm = FileManager.default
        let dir = app.deletingLastPathComponent()
        guard fm.isWritableFile(atPath: dir.path) else { throw Failure.noAccess(dir.path) }
        // Распаковка на тот же диск: тогда подмена - одно переименование, а не копирование.
        let tmp = try fm.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        defer { try? fm.removeItem(at: tmp) }
        _ = try await Exec.run("ditto", ["-x", "-k", zip.path, tmp.path])
        guard let new = try fm.contentsOfDirectory(at: tmp, includingPropertiesForKeys: nil).first(where: { $0.pathExtension == "app" }) else {
            throw Failure.foreign("в архиве нет приложения")
        }
        let info = { (u: URL) in NSDictionary(contentsOf: u.appendingPathComponent("Contents/Info.plist")) }
        guard let id = info(new)?["CFBundleIdentifier"] as? String, id == info(app)?["CFBundleIdentifier"] as? String else {
            throw Failure.foreign("в архиве другое приложение")
        }
        let got = info(new)?["CFBundleShortVersionString"] as? String ?? ""
        guard got == version else { throw Failure.foreign("в архиве версия \(got), а ждали \(version)") }
        _ = try await Exec.run("codesign", ["--verify", "--deep", "--strict", new.path])
        _ = try? await Exec.run("xattr", ["-dr", "com.apple.quarantine", new.path])
        _ = try fm.replaceItemAt(app, withItemAt: new)
    }
}
