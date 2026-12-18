import Foundation

/// Страница веб-интерфейса: index.html на "/" и её файлы под "/ui/". Остальное - API.
public struct WebUI: Sendable {
    public let dir: URL

    public init(dir: URL) {
        self.dir = dir
    }

    /// Папка web: рядом с программой в установке, в корне пакета при разработке. SIMPLE_TALK_WEB переопределяет.
    public static var source: URL? {
        var candidates: [URL] = []
        if let d = ProcessInfo.processInfo.environment["SIMPLE_TALK_WEB"] { candidates.append(URL(fileURLWithPath: d)) }
        let exe = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        candidates.append(exe.deletingLastPathComponent().appendingPathComponent("web"))
        candidates.append(URL(fileURLWithPath: #filePath).appendingPathComponent("../../../web").standardized)
        return candidates.first { FileManager.default.fileExists(atPath: $0.appendingPathComponent("index.html").path) }
    }

    /// Сначала страница, потом API.
    public func wrap(_ api: @escaping APIServer.Handler) -> APIServer.Handler {
        { req in
            if let page = serve(req) { return page }
            return await api(req)
        }
    }

    func serve(_ req: HTTPRequest) -> HTTPResponse? {
        guard req.method == "GET" else { return nil }
        let name: String
        if req.path == "/" {
            name = "index.html"
        } else if req.path.hasPrefix("/ui/") {
            name = String(req.path.dropFirst(4))
        } else {
            return nil
        }
        let parts = name.split(separator: "/")
        guard !parts.isEmpty, !parts.contains(where: { $0 == ".." || $0 == "." || $0.contains("\\") || $0.contains(":") }) else {
            return APIServer.error(HTTPError(404, "нет такого файла"))
        }
        let file = parts.reduce(dir) { $0.appendingPathComponent(String($1)) }
        guard var resp = try? HTTPResponse.file(file, range: nil) else { return APIServer.error(HTTPError(404, "нет такого файла")) }
        resp.headers["Cache-Control"] = "no-cache"
        resp.headers["X-Content-Type-Options"] = "nosniff"
        resp.headers["Content-Security-Policy"] = "default-src 'self'; img-src 'self' data:; media-src 'self'; frame-ancestors 'none'"
        return resp
    }
}
