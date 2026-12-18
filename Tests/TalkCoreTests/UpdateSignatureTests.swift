#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif
import Foundation
import Testing
import TalkCore

@Suite struct UpdateSignatureTests {
    /// Архив принимается подписью любого из ключей выпуска и ничем другим.
    @Test func acceptsOnlyReleaseKeys() throws {
        let main = Curve25519.Signing.PrivateKey(), spare = Curve25519.Signing.PrivateKey(), stranger = Curve25519.Signing.PrivateKey()
        let keys = [main, spare].map { $0.publicKey.rawRepresentation.base64EncodedString() }
        let zip = Data("SimpleTalk-1.0.1.zip".utf8), other = Data("SimpleTalk-6.6.6.zip".utf8)

        #expect(UpdateSignature.isValid(try UpdateSignature.sign(zip, with: main), for: zip, keys: keys))
        #expect(UpdateSignature.isValid(try UpdateSignature.sign(zip, with: spare), for: zip, keys: keys))
        #expect(!UpdateSignature.isValid(try UpdateSignature.sign(zip, with: stranger), for: zip, keys: keys))
        #expect(!UpdateSignature.isValid(try UpdateSignature.sign(other, with: main), for: zip, keys: keys))

        var broken = Data(base64Encoded: try UpdateSignature.sign(zip, with: main))!
        broken[10] ^= 1
        #expect(!UpdateSignature.isValid(broken.base64EncodedString(), for: zip, keys: keys))
        #expect(!UpdateSignature.isValid("", for: zip, keys: keys))
        #expect(!UpdateSignature.isValid("не base64", for: zip, keys: keys))
    }

}
