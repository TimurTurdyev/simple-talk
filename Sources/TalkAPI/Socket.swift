#if os(Windows)
import WinSDK
#elseif canImport(Glibc)
import Glibc
#else
import Darwin
#endif
import Foundation

#if !os(Windows)
/// Вызовы POSIX под своими именами: у Socket есть одноимённые методы, а модуль системы на Маке и Linux разный.
/// На Linux нет SO_NOSIGPIPE: пишем через send с MSG_NOSIGNAL, иначе запись в закрытый сокет убьёт процесс.
private enum Sys {
    #if canImport(Glibc)
    static func socket(_ family: Int32) -> Int32 { Glibc.socket(family, Int32(SOCK_STREAM.rawValue), 0) }
    static func bind(_ fd: Int32, _ a: UnsafePointer<sockaddr>, _ n: socklen_t) -> Int32 { Glibc.bind(fd, a, n) }
    static func connect(_ fd: Int32, _ a: UnsafePointer<sockaddr>, _ n: socklen_t) -> Int32 { Glibc.connect(fd, a, n) }
    static func listen(_ fd: Int32, _ backlog: Int32) -> Int32 { Glibc.listen(fd, backlog) }
    static func accept(_ fd: Int32) -> Int32 { Glibc.accept(fd, nil, nil) }
    static func read(_ fd: Int32, _ buf: UnsafeMutableRawPointer, _ n: Int) -> Int { Glibc.read(fd, buf, n) }
    static func write(_ fd: Int32, _ buf: UnsafeRawPointer?, _ n: Int) -> Int { Glibc.send(fd, buf, n, Int32(MSG_NOSIGNAL)) }
    static func close(_ fd: Int32) { _ = Glibc.close(fd) }
    static func shutdown(_ fd: Int32, both: Bool) { _ = Glibc.shutdown(fd, Int32(both ? SHUT_RDWR : SHUT_WR)) }
    static var errno: Int32 { Glibc.errno }
    #else
    static func socket(_ family: Int32) -> Int32 { Darwin.socket(family, SOCK_STREAM, 0) }
    static func bind(_ fd: Int32, _ a: UnsafePointer<sockaddr>, _ n: socklen_t) -> Int32 { Darwin.bind(fd, a, n) }
    static func connect(_ fd: Int32, _ a: UnsafePointer<sockaddr>, _ n: socklen_t) -> Int32 { Darwin.connect(fd, a, n) }
    static func listen(_ fd: Int32, _ backlog: Int32) -> Int32 { Darwin.listen(fd, backlog) }
    static func accept(_ fd: Int32) -> Int32 { Darwin.accept(fd, nil, nil) }
    static func read(_ fd: Int32, _ buf: UnsafeMutableRawPointer, _ n: Int) -> Int { Darwin.read(fd, buf, n) }
    static func write(_ fd: Int32, _ buf: UnsafeRawPointer?, _ n: Int) -> Int { Darwin.write(fd, buf, n) }
    static func close(_ fd: Int32) { _ = Darwin.close(fd) }
    static func shutdown(_ fd: Int32, both: Bool) { _ = Darwin.shutdown(fd, both ? SHUT_RDWR : SHUT_WR) }
    static var errno: Int32 { Darwin.errno }
    #endif

    /// Мак: сигнал SIGPIPE выключается на самом сокете.
    static func noSigPipe(_ fd: Int32) {
        #if canImport(Darwin)
        var on: Int32 = 1
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        #endif
    }
}
#endif

/// Сокет поверх POSIX или WinSock: Unix-сокет на Маке, TCP на 127.0.0.1 везде.
/// Блокирующие вызовы уходят на очередь Dispatch, а не на пул задач Swift.
struct Socket: Sendable {
    #if os(Windows)
    typealias Handle = SOCKET
    static let invalid = SOCKET.max
    #else
    typealias Handle = Int32
    static let invalid: Int32 = -1
    #endif
    let fd: Handle

    static let io = DispatchQueue(label: "simple-talk.socket", attributes: .concurrent)

    #if os(Windows)
    private static let started: Void = {
        var data = WSADATA()
        _ = WSAStartup(0x0202, &data)
    }()
    #endif

    private static func make(_ family: Int32) throws -> Socket {
        #if os(Windows)
        Self.started
        let fd = WinSDK.socket(family, SOCK_STREAM, IPPROTO_TCP.rawValue)
        guard fd != invalid else { throw SocketError.errno("socket") }
        return Socket(fd: fd)
        #else
        let fd = Sys.socket(family)
        guard fd >= 0 else { throw SocketError.errno("socket") }
        Sys.noSigPipe(fd)
        return Socket(fd: fd)
        #endif
    }

    private static func loopback(_ port: UInt16) -> sockaddr_in { ipv4(0x7F00_0001, port) }

    private static func ipv4(_ host: UInt32, _ port: UInt16) -> sockaddr_in {
        var addr = sockaddr_in()
        #if os(Windows)
        addr.sin_family = ADDRESS_FAMILY(AF_INET)
        addr.sin_addr.S_un.S_addr = host.bigEndian
        #else
        #if canImport(Darwin)
        addr.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
        #endif
        addr.sin_family = sa_family_t(AF_INET)
        addr.sin_addr.s_addr = host.bigEndian
        #endif
        addr.sin_port = port.bigEndian
        return addr
    }

    private func bind<A>(_ addr: A) -> Bool {
        var addr = addr
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                #if os(Windows)
                WinSDK.bind(fd, $0, Int32(MemoryLayout<A>.size)) == 0
                #else
                Sys.bind(fd, $0, socklen_t(MemoryLayout<A>.size)) == 0
                #endif
            }
        }
    }

    private func connect<A>(_ addr: A) -> Bool {
        var addr = addr
        return withUnsafePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                #if os(Windows)
                WinSDK.connect(fd, $0, Int32(MemoryLayout<A>.size)) == 0
                #else
                Sys.connect(fd, $0, socklen_t(MemoryLayout<A>.size)) == 0
                #endif
            }
        }
    }

    private func listen() throws {
        #if os(Windows)
        let rc = WinSDK.listen(fd, 16)
        #else
        let rc = Sys.listen(fd, 16)
        #endif
        guard rc == 0 else {
            close()
            throw SocketError.errno("listen")
        }
    }

    /// Слушает 127.0.0.1, а с anyAddress - все адреса IPv4 (приём с телефона по домашней сети);
    /// порт 0 - любой свободный. Возвращает сокет и порт, который достался.
    static func listen(port: UInt16, anyAddress: Bool = false) throws -> (Socket, UInt16) {
        let s = try make(AF_INET)
        #if os(Windows)
        // SO_EXCLUSIVEADDRUSE (макрос с приведением типа, в Swift не виден): чужая программа не займёт порт поверх нашего.
        var on: Int32 = 1
        _ = withUnsafePointer(to: &on) {
            $0.withMemoryRebound(to: CChar.self, capacity: 4) { setsockopt(s.fd, SOL_SOCKET, ~SO_REUSEADDR, $0, 4) }
        }
        #endif
        guard s.bind(anyAddress ? ipv4(0, port) : loopback(port)) else {
            s.close()
            throw SocketError.errno("bind \(anyAddress ? "0.0.0.0" : "127.0.0.1"):\(port)")
        }
        try s.listen()
        var addr = sockaddr_in()
        #if os(Windows)
        var len = Int32(MemoryLayout<sockaddr_in>.size)
        #else
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        #endif
        _ = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(s.fd, $0, &len) }
        }
        return (s, UInt16(bigEndian: addr.sin_port))
    }

    static func connect(port: UInt16) throws -> Socket {
        let s = try make(AF_INET)
        guard s.connect(loopback(port)) else {
            s.close()
            throw SocketError.errno("connect 127.0.0.1:\(port)")
        }
        return s
    }

    #if !os(Windows)
    private static func address(_ path: String) throws -> sockaddr_un {
        var addr = sockaddr_un()
        addr.sun_family = sa_family_t(AF_UNIX)
        let bytes = Array(path.utf8)
        guard bytes.count < MemoryLayout.size(ofValue: addr.sun_path) else { throw SocketError("слишком длинный путь сокета: \(path)") }
        withUnsafeMutableBytes(of: &addr.sun_path) { raw in
            raw.copyBytes(from: bytes)
            raw[bytes.count] = 0
        }
        return addr
    }

    /// Слушает Unix-сокет path с правами 0600.
    static func listen(_ path: String) throws -> Socket {
        let s = try make(AF_UNIX)
        let addr = try address(path)
        // Права выставляются до bind через umask: между bind и chmod сокет не должен быть открыт другим.
        let old = umask(0o077)
        let ok = s.bind(addr)
        umask(old)
        guard ok else {
            s.close()
            throw SocketError.errno("bind \(path)")
        }
        chmod(path, 0o600)
        try s.listen()
        return s
    }

    static func connect(_ path: String) throws -> Socket {
        let s = try make(AF_UNIX)
        guard s.connect(try address(path)) else {
            s.close()
            throw SocketError.errno("connect \(path)")
        }
        return s
    }
    #endif

    /// Ждёт следующего клиента; nil - сокет закрыли.
    func accept() -> Socket? {
        while true {
            #if os(Windows)
            let c = WinSDK.accept(fd, nil, nil)
            if c != Self.invalid { return Socket(fd: c) }
            if WSAGetLastError() != WSAEINTR { return nil }
            #else
            let c = Sys.accept(fd)
            if c >= 0 {
                Sys.noSigPipe(c)
                return Socket(fd: c)
            }
            if Sys.errno != EINTR { return nil }
            #endif
        }
    }

    /// Собеседник на этом же компьютере: так приходит телефон через adb reverse.
    var peerIsLoopback: Bool {
        var addr = sockaddr_in()
        #if os(Windows)
        var len = Int32(MemoryLayout<sockaddr_in>.size)
        #else
        var len = socklen_t(MemoryLayout<sockaddr_in>.size)
        #endif
        let rc = withUnsafeMutablePointer(to: &addr) {
            $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getpeername(fd, $0, &len) }
        }
        guard rc == 0 else { return false }
        #if os(Windows)
        let host = UInt32(bigEndian: addr.sin_addr.S_un.S_addr)
        #else
        let host = UInt32(bigEndian: addr.sin_addr.s_addr)
        #endif
        return host >> 24 == 127
    }

    /// Читает, что пришло; пустые данные - собеседник закрыл соединение.
    func read() async throws -> Data {
        try await withCheckedThrowingContinuation { cont in
            Self.io.async {
                var buf = [UInt8](repeating: 0, count: 64 << 10)
                while true {
                    #if os(Windows)
                    let n = Int(recv(fd, &buf, Int32(buf.count), 0))
                    #else
                    let n = Sys.read(fd, &buf, buf.count)
                    #endif
                    if n >= 0 { return cont.resume(returning: Data(buf[0..<n])) }
                    if !Self.interrupted { return cont.resume(throwing: SocketError.errno("read")) }
                }
            }
        }
    }

    func write(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            Self.io.async {
                var sent = 0
                let bytes = [UInt8](data)
                while sent < bytes.count {
                    #if os(Windows)
                    let n = bytes[sent...].withUnsafeBytes { Int(send(fd, $0.baseAddress?.assumingMemoryBound(to: CChar.self), Int32($0.count), 0)) }
                    #else
                    let n = bytes[sent...].withUnsafeBytes { Sys.write(fd, $0.baseAddress, $0.count) }
                    #endif
                    if n < 0 {
                        if Self.interrupted { continue }
                        return cont.resume(throwing: SocketError.errno("write"))
                    }
                    sent += n
                }
                cont.resume()
            }
        }
    }

    func close() {
        #if os(Windows)
        closesocket(fd)
        #else
        Sys.close(fd)
        #endif
    }

    func shutdown() {
        #if os(Windows)
        _ = WinSDK.shutdown(fd, SD_BOTH)
        #else
        Sys.shutdown(fd, both: true)
        #endif
    }

    /// Закрыть по-хорошему: ответ ушёл, дочитываем то, что собеседник ещё шлёт (тело, которое не стали читать),
    /// иначе Windows рвёт соединение сбросом и ответ до него не доходит.
    func linger(limit: Int = 8 << 20, seconds: Int = 2) {
        #if os(Windows)
        _ = WinSDK.shutdown(fd, SD_SEND)
        var ms = DWORD(seconds * 1000)
        _ = withUnsafePointer(to: &ms) {
            $0.withMemoryRebound(to: CChar.self, capacity: 4) { setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, $0, 4) }
        }
        #else
        Sys.shutdown(fd, both: false)
        var tv = timeval(tv_sec: seconds, tv_usec: 0)
        setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
        #endif
        var buf = [UInt8](repeating: 0, count: 64 << 10)
        var left = limit
        while left > 0 {
            #if os(Windows)
            let n = Int(recv(fd, &buf, Int32(buf.count), 0))
            #else
            let n = Sys.read(fd, &buf, buf.count)
            #endif
            if n <= 0 { break }
            left -= n
        }
        close()
    }

    private static var interrupted: Bool {
        #if os(Windows)
        WSAGetLastError() == WSAEINTR
        #else
        Sys.errno == EINTR
        #endif
    }
}

struct SocketError: LocalizedError {
    var message: String
    var code: Int32 = 0

    init(_ message: String, code: Int32 = 0) {
        self.message = message
        self.code = code
    }

    static func errno(_ op: String) -> SocketError {
        #if os(Windows)
        let e = WSAGetLastError()
        return SocketError("\(op): ошибка WinSock \(e)", code: e)
        #else
        let e = Sys.errno
        return SocketError("\(op): \(String(cString: strerror(e)))", code: e)
        #endif
    }

    var errorDescription: String? { message }
}
