#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import TalkCore

// Подпись архивов обновления для scripts/release.sh. Ключи выпуска лежат вне репозитория.
let usage = """
    update-sign keygen <файл>         новая пара: закрытый ключ в файл (права 600), открытый - в вывод
    update-sign public <ключ>         открытый ключ для закрытого
    update-sign check <ключ>          открытая половина ключа есть среди ключей приложения
    update-sign sign <ключ> <zip>     подпись архива в вывод
    update-sign verify <zip> <подпись>  проверка открытыми ключами из приложения
    """

func fail(_ text: String) -> Never {
    FileHandle.standardError.write(Data("update-sign: \(text)\n".utf8))
    exit(1)
}

func readKey(_ path: String) -> Curve25519.Signing.PrivateKey {
    guard let text = try? String(contentsOfFile: path, encoding: .utf8) else { fail("не читается ключ \(path)") }
    guard let key = try? UpdateSignature.privateKey(text) else { fail("в \(path) не ключ подписи") }
    return key
}

let args = Array(CommandLine.arguments.dropFirst())
switch (args.first, args.count) {
case ("keygen", 2):
    let path = args[1]
    guard !FileManager.default.fileExists(atPath: path) else { fail("\(path) уже есть, не перезаписываю") }
    let key = Curve25519.Signing.PrivateKey()
    guard FileManager.default.createFile(atPath: path, contents: Data((key.rawRepresentation.base64EncodedString() + "\n").utf8),
                                         attributes: [.posixPermissions: 0o600]) else { fail("не записать \(path)") }
    print(key.publicKey.rawRepresentation.base64EncodedString())
case ("public", 2):
    print(readKey(args[1]).publicKey.rawRepresentation.base64EncodedString())
case ("check", 2):
    let pub = readKey(args[1]).publicKey.rawRepresentation.base64EncodedString()
    guard UpdateSignature.releaseKeys.contains(pub) else { fail("ключа \(args[1]) нет среди ключей выпуска в приложении") }
case ("sign", 3):
    guard let data = try? Data(contentsOf: URL(fileURLWithPath: args[2]), options: .alwaysMapped) else { fail("не читается \(args[2])") }
    print(try UpdateSignature.sign(data, with: readKey(args[1])))
case ("verify", 3):
    guard let ok = try? UpdateSignature.isValid(args[2], file: URL(fileURLWithPath: args[1])) else { fail("не читается \(args[1])") }
    guard ok else { fail("подпись не сходится ни с одним ключом выпуска") }
    print("подпись верна")
default:
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(2)
}
