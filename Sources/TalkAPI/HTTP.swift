import Foundation

/// Запрос HTTP/1.1: ровно то, что нужно API на сокете.
public struct HTTPRequest: Sendable {
    public var method: String
    public var path: String
    public var query: [String: String]
    public var headers: [String: String]
    public var body: Data
    /// Тело, записанное на диск вместо памяти: файл, загруженный как application/octet-stream.
    public var file: URL?

    public init(method: String, path: String, query: [String: String] = [:], headers: [String: String] = [:], body: Data = Data()) {
        self.method = method
        self.path = path
        self.query = query
        self.headers = headers
        self.body = body
    }

    static let maxBody = 16 << 20

    /// Разбирает запрос из начала буфера; nil - данных пока не хватает.
    static func parse(_ buf: Data) throws -> HTTPRequest? {
        guard var (req, bodyStart, length) = try head(buf) else { return nil }
        guard length <= maxBody else { throw HTTPError(413, "слишком большое тело запроса") }
        guard buf.count - bodyStart >= length else { return nil }
        req.body = buf.subdata(in: bodyStart..<bodyStart + length)
        return req
    }

    /// Строка запроса и заголовки без тела: где начинается тело и какой оно длины.
    static func head(_ buf: Data) throws -> (HTTPRequest, Int, Int)? {
        guard let (head, bodyStart) = splitHead(buf) else {
            if buf.count > 64 << 10 { throw HTTPError(400, "слишком длинный заголовок") }
            return nil
        }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count == 3 else { throw HTTPError(400, "плохая строка запроса") }
        let headers = parseHeaders(lines)
        let length = try contentLength(headers)
        let target = String(first[1])
        let comps = URLComponents(string: target)
        var query: [String: String] = [:]
        for item in comps?.queryItems ?? [] { query[item.name] = item.value ?? "" }
        let req = HTTPRequest(method: String(first[0]), path: comps?.percentEncodedPath.removingPercentEncoding ?? target,
                              query: query, headers: headers)
        return (req, bodyStart, length)
    }

    func serialize(host: String = "localhost") -> Data {
        var head = "\(method) \(path) HTTP/1.1\r\nHost: \(host)\r\nConnection: close\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        head += "Content-Length: \(body.count)\r\n\r\n"
        return Data(head.utf8) + body
    }
}

/// Ответ: целиком или потоком (SSE).
public struct HTTPResponse: Sendable {
    public var status: Int
    public var headers: [String: String]
    public var body: Data
    /// Если задан - ответ идёт потоком без длины, пока поток не кончится или клиент не уйдёт.
    public var stream: AsyncStream<Data>?

    public init(status: Int = 200, headers: [String: String] = [:], body: Data = Data(), stream: AsyncStream<Data>? = nil) {
        self.status = status
        self.headers = headers
        self.body = body
        self.stream = stream
    }

    static let reasons = [200: "OK", 201: "Created", 202: "Accepted", 204: "No Content", 206: "Partial Content", 303: "See Other",
                          400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 405: "Method Not Allowed",
                          409: "Conflict", 411: "Length Required", 413: "Payload Too Large", 416: "Range Not Satisfiable",
                          422: "Unprocessable Content", 500: "Internal Server Error", 503: "Service Unavailable"]

    func head() -> Data {
        var h = "HTTP/1.1 \(status) \(Self.reasons[status] ?? "Status")\r\nConnection: close\r\n"
        for (k, v) in headers.sorted(by: { $0.key < $1.key }) { h += "\(k): \(v)\r\n" }
        if stream == nil && headers["Content-Length"] == nil { h += "Content-Length: \(body.count)\r\n" }
        return Data((h + "\r\n").utf8)
    }

    /// Разбирает ответ целиком (клиент читает до закрытия соединения).
    static func parse(_ buf: Data) throws -> HTTPResponse {
        guard let (head, bodyStart) = HTTPRequest.splitHead(buf) else { throw HTTPError(500, "оборванный ответ") }
        var lines = head.components(separatedBy: "\r\n")
        let first = lines.removeFirst().split(separator: " ")
        guard first.count >= 2, let status = Int(first[1]) else { throw HTTPError(500, "плохой ответ") }
        return HTTPResponse(status: status, headers: HTTPRequest.parseHeaders(lines), body: buf.subdata(in: bodyStart..<buf.count))
    }
}

extension HTTPResponse {
    /// Файл целиком или кусок по заголовку Range: плеер тянет звук кусками и играет потоком.
    static func file(_ url: URL, range: String?) throws -> HTTPResponse {
        guard let size = (try? FileManager.default.attributesOfItem(atPath: url.path))?[.size] as? Int else {
            throw HTTPError(404, "нет файла \(url.lastPathComponent)")
        }
        let part = try byteRange(range, size: size)
        let want = part ?? 0..<size
        let fh = try FileHandle(forReadingFrom: url)
        defer { try? fh.close() }
        try fh.seek(toOffset: UInt64(want.lowerBound))
        let data = try fh.read(upToCount: want.count) ?? Data()
        var headers = ["Content-Type": mime(url), "Accept-Ranges": "bytes"]
        if part != nil { headers["Content-Range"] = "bytes \(want.lowerBound)-\(want.upperBound - 1)/\(size)" }
        return HTTPResponse(status: part == nil ? 200 : 206, headers: headers, body: data)
    }

    /// "bytes=0-99", "bytes=100-", "bytes=-50" -> полуоткрытый диапазон; nil - без Range, весь файл.
    static func byteRange(_ header: String?, size: Int) throws -> Range<Int>? {
        guard let header else { return nil }
        guard header.hasPrefix("bytes="), size > 0 else { throw HTTPError(416, "диапазон не разобрать") }
        let bounds = header.dropFirst(6).split(separator: "-", omittingEmptySubsequences: false).map { Int($0.trimmingCharacters(in: .whitespaces)) }
        guard bounds.count == 2 else { throw HTTPError(416, "диапазон не разобрать") }
        let lo: Int, hi: Int
        if let a = bounds[0] {
            lo = a
            hi = min(bounds[1] ?? size - 1, size - 1)
        } else if let tail = bounds[1] {
            lo = max(0, size - tail)
            hi = size - 1
        } else {
            throw HTTPError(416, "диапазон не разобрать")
        }
        guard lo >= 0, lo <= hi, lo < size else { throw HTTPError(416, "диапазон вне файла") }
        return lo..<hi + 1
    }

    static func mime(_ file: URL) -> String {
        switch file.pathExtension.lowercased() {
        case "m4a", "mp4", "aac": return "audio/mp4"
        case "mp3": return "audio/mpeg"
        case "wav": return "audio/wav"
        case "ogg", "oga": return "audio/ogg"
        case "flac": return "audio/flac"
        case "html": return "text/html; charset=utf-8"
        case "js": return "text/javascript; charset=utf-8"
        case "css": return "text/css; charset=utf-8"
        case "svg": return "image/svg+xml"
        case "png": return "image/png"
        default: return "application/octet-stream"
        }
    }
}

extension HTTPRequest {
    static func splitHead(_ buf: Data) -> (String, Int)? {
        guard let r = buf.firstRange(of: Data("\r\n\r\n".utf8)) else { return nil }
        return (String(decoding: buf[buf.startIndex..<r.lowerBound], as: UTF8.self), r.upperBound - buf.startIndex)
    }

    /// Длина тела; отрицательная или кривая - ошибка клиента, а не падение на срезе буфера.
    static func contentLength(_ headers: [String: String]) throws -> Int {
        guard let raw = headers["content-length"] else { return 0 }
        guard let n = Int(raw.trimmingCharacters(in: .whitespaces)), n >= 0 else { throw HTTPError(400, "плохой Content-Length") }
        return n
    }

    static func parseHeaders(_ lines: [String]) -> [String: String] {
        var out: [String: String] = [:]
        for line in lines {
            guard let i = line.firstIndex(of: ":") else { continue }
            out[line[..<i].lowercased()] = line[line.index(after: i)...].trimmingCharacters(in: .whitespaces)
        }
        return out
    }
}

/// Ошибка с кодом ответа; текст уходит клиенту в {"error": ...}.
public struct HTTPError: LocalizedError, Sendable {
    public var status: Int
    public var message: String

    public init(_ status: Int, _ message: String) {
        self.status = status
        self.message = message
    }

    public var errorDescription: String? { message }
}
