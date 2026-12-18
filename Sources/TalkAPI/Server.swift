import Foundation
import TalkEngine

/// HTTP-сервер API. На Маке - Unix-сокет (права 0600), для веб-интерфейса - TCP на 127.0.0.1 с токеном.
/// Один экземпляр на адрес: если по нему уже кто-то отвечает, второй не стартует.
public final class APIServer: Sendable {
    public typealias Handler = @Sendable (HTTPRequest) async -> HTTPResponse

    public enum Endpoint: Sendable, Equatable {
        case unix(String)
        /// Порт 0 - любой свободный. Каждый запрос - с токеном в Authorization или в куке после /login?t=.
        case loopback(port: UInt16, token: String)
    }

    public let endpoint: Endpoint
    private let handler: Handler
    /// Куда писать тело application/octet-stream вместо памяти; nil - такие тела ограничены как обычные.
    private let spool: URL?
    private let listener = Shared<Socket?>(nil)
    private let bound = Shared<UInt16>(0)

    static let maxUpload = 8 << 30

    public init(path: String = Paths.socket.path, handler: @escaping Handler) {
        endpoint = .unix(path)
        spool = nil
        self.handler = handler
    }

    public init(port: UInt16 = 0, token: String, spool: URL? = nil, handler: @escaping Handler) {
        endpoint = .loopback(port: port, token: token)
        self.spool = spool
        self.handler = handler
    }

    public var path: String {
        if case .unix(let p) = endpoint { return p }
        return ""
    }

    /// Порт, который достался серверу на 127.0.0.1.
    public var port: UInt16 { bound.value }

    public func start() throws {
        let s: Socket
        switch endpoint {
        case .unix(let path):
            #if os(Windows)
            throw SocketError("Unix-сокет на Windows не используется: \(path)")
            #else
            let fm = FileManager.default
            if fm.fileExists(atPath: path) {
                if let s = try? Socket.connect(path) {
                    s.close()
                    throw ServerError.alreadyRunning(path)
                }
                // Сокет остался от упавшего процесса.
                try fm.removeItem(atPath: path)
            }
            try fm.createDirectory(atPath: (path as NSString).deletingLastPathComponent, withIntermediateDirectories: true,
                                   attributes: [.posixPermissions: 0o700])
            s = try Socket.listen(path)
            #endif
        case .loopback(let port, _):
            do {
                let (sock, got) = try Socket.listen(port: port)
                s = sock
                bound.value = got
            } catch where port != 0 {
                throw ServerError.alreadyRunning("127.0.0.1:\(port)")
            }
        }
        listener.value = s
        let thread = Thread { [self] in
            while let c = s.accept() {
                Task { await serve(c) }
            }
        }
        thread.name = "simple-talk.accept"
        thread.start()
    }

    public func stop() {
        guard let s = listener.withLock({ l in defer { l = nil }; return l }) else { return }
        s.shutdown()
        s.close()
        if case .unix(let path) = endpoint { try? FileManager.default.removeItem(atPath: path) }
    }

    private func serve(_ c: Socket) async {
        defer { c.close() }
        var req: HTTPRequest
        do {
            var buf = Data()
            while true {
                if let (r, bodyStart, length) = try HTTPRequest.head(buf) {
                    if let deny = admit(r) {
                        try? await c.write(deny.head() + deny.body)
                        return
                    }
                    if let spool, r.headers["content-type"] == "application/octet-stream" {
                        guard length <= Self.maxUpload else { throw HTTPError(413, "слишком большой файл") }
                        req = r
                        req.file = try await receive(c, into: spool, have: buf.subdata(in: bodyStart..<buf.count), length: length)
                        break
                    }
                    if let full = try HTTPRequest.parse(buf) {
                        req = full
                        break
                    }
                }
                let chunk = try await c.read()
                if chunk.isEmpty { return }
                buf += chunk
            }
        } catch let e as HTTPError {
            try? await c.write(Self.error(e).head() + Self.error(e).body)
            return
        } catch {
            return
        }
        defer { if let f = req.file { try? FileManager.default.removeItem(at: f) } }

        let resp = await handler(req)
        do {
            try await c.write(resp.head() + resp.body)
            guard let stream = resp.stream else { return }
            // Клиент ушёл - чтение вернёт пусто, и поток прекращается, даже если событий давно не было.
            let writer = Task {
                for await chunk in stream {
                    try await c.write(chunk)
                }
            }
            let watcher = Task {
                _ = try? await c.read()
                writer.cancel()
            }
            _ = await writer.result
            watcher.cancel()
            c.shutdown()
        } catch {
            return
        }
    }

    /// Тело запроса - в файл по мере прихода; оборванная загрузка не оставляет файла.
    private func receive(_ c: Socket, into dir: URL, have: Data, length: Int) async throws -> URL {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent(UUID().uuidString)
        FileManager.default.createFile(atPath: url.path, contents: nil)
        do {
            let fh = try FileHandle(forWritingTo: url)
            defer { try? fh.close() }
            var left = length
            var chunk = have.prefix(left)
            while true {
                try fh.write(contentsOf: chunk)
                left -= chunk.count
                if left == 0 { break }
                chunk = try await c.read()
                if chunk.isEmpty { throw HTTPError(400, "загрузка оборвалась") }
                chunk = chunk.prefix(left)
            }
            return url
        } catch {
            try? FileManager.default.removeItem(at: url)
            throw error
        }
    }

    /// nil - запрос пропускаем; иначе ответ вместо обработчика.
    func admit(_ req: HTTPRequest) -> HTTPResponse? {
        guard case .loopback(_, let token) = endpoint else { return nil }
        return Self.admit(req, port: port, token: token)
    }

    /// Чужая страница в браузере может слать запросы на 127.0.0.1 и подменять имя сервера через DNS:
    /// пускаем только свой Host и только с токеном. Кука SameSite=Strict не уходит с чужих страниц.
    static func admit(_ req: HTTPRequest, port: UInt16, token: String) -> HTTPResponse? {
        guard let host = req.headers["host"], ["127.0.0.1:\(port)", "localhost:\(port)"].contains(host) else {
            return error(HTTPError(403, "чужой адрес сервера"))
        }
        if req.path == "/login" {
            guard req.method == "GET", same(req.query["t"], token) else { return error(HTTPError(401, "ссылка устарела: откройте программу заново")) }
            return HTTPResponse(status: 303, headers: ["Location": "/", "Cache-Control": "no-store",
                                                      "Set-Cookie": "st=\(token); Path=/; HttpOnly; SameSite=Strict"])
        }
        if let auth = req.headers["authorization"], auth.hasPrefix("Bearer "), same(String(auth.dropFirst(7)), token) { return nil }
        if same(cookie(req.headers["cookie"], "st"), token) { return nil }
        // Окно, открытое до перезапуска программы, держит старую куку: человеку - страница, а не JSON.
        if req.method == "GET", req.path == "/" {
            let page = "<!doctype html><meta charset=\"utf-8\"><title>Simple Talk</title><body style=\"font: 15px system-ui; padding: 48px\">"
                + "<p>Программу перезапустили. Закройте это окно и откройте Simple Talk снова.</p>"
            return HTTPResponse(status: 401, headers: ["Content-Type": "text/html; charset=utf-8"], body: Data(page.utf8))
        }
        return error(HTTPError(401, "нужен токен"))
    }

    static func cookie(_ header: String?, _ name: String) -> String? {
        for part in (header ?? "").split(separator: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1)
            if kv.count == 2, kv[0] == name { return String(kv[1]) }
        }
        return nil
    }

    /// Сравнение за одно и то же время, где бы ни было первое расхождение.
    static func same(_ a: String?, _ b: String) -> Bool {
        guard let a else { return false }
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        return zip(x, y).reduce(UInt8(0)) { $0 | ($1.0 ^ $1.1) } == 0
    }

    static func error(_ e: HTTPError) -> HTTPResponse {
        let body = (try? JSONEncoder().encode(["error": e.message])) ?? Data()
        return HTTPResponse(status: e.status, headers: ["Content-Type": "application/json"], body: body)
    }
}

public enum ServerError: LocalizedError {
    case alreadyRunning(String)

    public var errorDescription: String? {
        switch self {
        case .alreadyRunning(let p): return "simple-talk уже отвечает на \(p)"
        }
    }
}
