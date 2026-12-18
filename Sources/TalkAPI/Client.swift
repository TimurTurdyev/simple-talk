import Foundation
import TalkEngine

/// Клиент API: для CLI и проверок. На Маке - Unix-сокет, иначе 127.0.0.1 с токеном.
public struct APIClient: Sendable {
    public let endpoint: APIServer.Endpoint

    public init(path: String = Paths.socket.path) {
        endpoint = .unix(path)
    }

    public init(port: UInt16, token: String) {
        endpoint = .loopback(port: port, token: token)
    }

    public var path: String {
        if case .unix(let p) = endpoint { return p }
        return ""
    }

    /// Отвечает ли кто-нибудь по адресу.
    public var available: Bool {
        guard let s = try? open() else { return false }
        s.close()
        return true
    }

    /// Запрос с ответом целиком; ошибка API превращается в APIError с текстом сервера.
    public func send(_ method: String, _ path: String, query: [String: String] = [:], body: (some Encodable)? = Optional<Int>.none) async throws -> Data {
        var target = path
        if !query.isEmpty {
            var c = URLComponents()
            c.queryItems = query.sorted { $0.key < $1.key }.map { URLQueryItem(name: $0.key, value: $0.value) }
            target += "?" + (c.percentEncodedQuery ?? "")
        }
        var req = request(method, target)
        if let body {
            req.body = try Wire.encoder.encode(body)
            req.headers["Content-Type"] = "application/json"
        }
        let s = try connect()
        defer { s.close() }
        try await s.write(req.serialize(host: host))
        var buf = Data()
        while true {
            let chunk = try await s.read()
            if chunk.isEmpty { break }
            buf += chunk
        }
        let resp = try HTTPResponse.parse(buf)
        guard (200..<300).contains(resp.status) else {
            let msg = (try? JSONDecoder().decode([String: String].self, from: resp.body))?["error"]
            throw APIError(status: resp.status, message: msg ?? String(decoding: resp.body, as: UTF8.self))
        }
        return resp.body
    }

    public func get<T: Decodable>(_ type: T.Type, _ path: String, query: [String: String] = [:]) async throws -> T {
        try Wire.decoder.decode(type, from: await send("GET", path, query: query))
    }

    public func post<T: Decodable>(_ type: T.Type, _ path: String, _ body: (some Encodable)? = Optional<Int>.none) async throws -> T {
        try Wire.decoder.decode(type, from: await send("POST", path, body: body))
    }

    /// Поток событий; кончается, когда сервер закрыл соединение.
    /// Возвращается после ответа сервера: к этому моменту подписка уже оформлена и ни одно событие не потеряется.
    public func events() async throws -> AsyncThrowingStream<Event, Error> {
        let s = try connect()
        var buf = Data()
        do {
            try await s.write(request("GET", "/events").serialize(host: host))
            while true {
                let chunk = try await s.read()
                if chunk.isEmpty { throw APIError(status: 500, message: "сервер закрыл поток событий") }
                buf += chunk
                guard let (head, start) = HTTPRequest.splitHead(buf) else { continue }
                guard head.hasPrefix("HTTP/1.1 200") else { throw APIError(status: 500, message: head) }
                buf = buf.subdata(in: start..<buf.count)
                break
            }
        } catch {
            s.close()
            throw error
        }
        return AsyncThrowingStream { [buf] cont in
            let task = Task {
                defer { s.close() }
                var buf = buf
                do {
                    while true {
                        while let r = buf.firstRange(of: Data("\n\n".utf8)) {
                            let block = String(decoding: buf[buf.startIndex..<r.lowerBound], as: UTF8.self)
                            buf = buf.subdata(in: r.upperBound..<buf.endIndex)
                            for line in block.split(separator: "\n") where line.hasPrefix("data: ") {
                                cont.yield(try Wire.decoder.decode(Event.self, from: Data(line.dropFirst(6).utf8)))
                            }
                        }
                        let chunk = try await s.read()
                        if chunk.isEmpty { break }
                        buf += chunk
                    }
                    cont.finish()
                } catch {
                    cont.finish(throwing: error)
                }
            }
            cont.onTermination = { _ in
                task.cancel()
                s.shutdown()
            }
        }
    }

    private var host: String {
        if case .loopback(let port, _) = endpoint { return "localhost:\(port)" }
        return "localhost"
    }

    private func request(_ method: String, _ target: String) -> HTTPRequest {
        var req = HTTPRequest(method: method, path: target)
        if case .loopback(_, let token) = endpoint { req.headers["Authorization"] = "Bearer \(token)" }
        return req
    }

    private func open() throws -> Socket {
        switch endpoint {
        case .unix(let path):
            #if os(Windows)
            throw SocketError("Unix-сокет на Windows не используется: \(path)")
            #else
            return try Socket.connect(path)
            #endif
        case .loopback(let port, _):
            return try Socket.connect(port: port)
        }
    }

    private func connect() throws -> Socket {
        do {
            return try open()
        } catch {
            let at = path.isEmpty ? "127.0.0.1:\(host.split(separator: ":").last ?? "")" : path
            throw APIError(status: 503, message: "приложение SimpleTalk не запущено (нет \(at))")
        }
    }
}

public struct APIError: LocalizedError, Sendable {
    public var status: Int
    public var message: String

    public init(status: Int, message: String) {
        self.status = status
        self.message = message
    }

    public var errorDescription: String? { message }
}
