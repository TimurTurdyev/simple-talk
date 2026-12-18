#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation

/// Подпись архива обновления: Ed25519 над байтами zip, ключ и подпись в base64.
/// Обновление ставится, только если подпись сходится с одним из открытых ключей выпуска.
public enum UpdateSignature {
    /// Открытые ключи выпуска Simple Talk: основной и запасной (его закрытая половина хранится не на Маке выпуска).
    public static let releaseKeys = [
        "vng5eBeiZ2iI55JiO8OGFevctwCJedoeooG86b3BoRU=",
        "20eOyleWJ6W1bOaMvNdgJQrrZKHvDS2b8RILaFvspes=",
    ]

    public static func isValid(_ signature: String, for data: some DataProtocol, keys: [String] = releaseKeys) -> Bool {
        guard let sig = Data(base64Encoded: signature.trimmingCharacters(in: .whitespacesAndNewlines)), sig.count == 64 else { return false }
        return keys.contains { key in
            guard let raw = Data(base64Encoded: key), let pub = try? Curve25519.Signing.PublicKey(rawRepresentation: raw) else { return false }
            return pub.isValidSignature(sig, for: data)
        }
    }

    public static func isValid(_ signature: String, file: URL, keys: [String] = releaseKeys) throws -> Bool {
        isValid(signature, for: try Data(contentsOf: file, options: .alwaysMapped), keys: keys)
    }

    /// Закрытый ключ в файле - base64 его 32 байт одной строкой.
    public static func privateKey(_ text: String) throws -> Curve25519.Signing.PrivateKey {
        guard let raw = Data(base64Encoded: text.trimmingCharacters(in: .whitespacesAndNewlines)) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return try Curve25519.Signing.PrivateKey(rawRepresentation: raw)
    }

    public static func sign(_ data: some DataProtocol, with key: Curve25519.Signing.PrivateKey) throws -> String {
        try key.signature(for: data).base64EncodedString()
    }
}
