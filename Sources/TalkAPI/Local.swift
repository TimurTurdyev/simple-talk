import Foundation
import TalkEngine

/// Где программа слушает 127.0.0.1: порт и токен лежат в папке данных, она видна только своему пользователю.
public struct LocalAddress: Codable, Sendable, Equatable {
    public var port: UInt16
    public var token: String
    public var pid: Int32

    public init(port: UInt16, token: String, pid: Int32 = ProcessInfo.processInfo.processIdentifier) {
        self.port = port
        self.token = token
        self.pid = pid
    }

    public static var file: URL { Paths.data.appendingPathComponent("api.json") }

    public static func read(from file: URL = file) -> LocalAddress? {
        (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(LocalAddress.self, from: $0) }
    }

    public func write(to file: URL = Self.file) throws {
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONEncoder().encode(self).save(to: file)
    }

    public var client: APIClient { APIClient(port: port, token: token) }

    /// 32 случайных байта; SystemRandomNumberGenerator криптостойкий на всех системах.
    public static func newToken() -> String {
        var g = SystemRandomNumberGenerator()
        let bytes = (0..<32).map { _ in UInt8.random(in: 0...255, using: &g) }
        return Data(bytes).base64EncodedString().replacingOccurrences(of: "+", with: "-")
            .replacingOccurrences(of: "/", with: "_").replacingOccurrences(of: "=", with: "")
    }
}
