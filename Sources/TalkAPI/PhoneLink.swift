import Foundation
#if canImport(Network)
import Network
#endif

/// Соединение с телефоном: на Маке через Network.framework, на Windows - через свой сокет.
protocol PhoneLink: Sendable {
    /// Что пришло; nil - соединение закрыто.
    func receive() async -> Data?
    func send(_ data: Data) async
    /// Телефон пришёл по кабелю: adb reverse приводит его с этого же компьютера.
    var cable: Bool { get }
    func close()
}

struct SocketLink: PhoneLink {
    let socket: Socket
    let cable: Bool

    init(_ socket: Socket) {
        self.socket = socket
        cable = socket.peerIsLoopback
    }

    func receive() async -> Data? {
        guard let d = try? await socket.read(), !d.isEmpty else { return nil }
        return d
    }

    func send(_ data: Data) async {
        try? await socket.write(data)
    }

    func close() {
        let s = socket
        Socket.io.async { s.linger() }
    }
}

#if canImport(Network)
struct NWLink: PhoneLink {
    let connection: NWConnection

    init(_ c: NWConnection) {
        connection = c
        c.start(queue: .global())
    }

    func receive() async -> Data? {
        await withCheckedContinuation { cont in
            connection.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { data, _, done, error in
                if let data, !data.isEmpty { return cont.resume(returning: data) }
                cont.resume(returning: (done || error != nil) ? nil : Data())
            }
        }
    }

    func send(_ data: Data) async {
        await withCheckedContinuation { (cont: CheckedContinuation<Void, Never>) in
            connection.send(content: data, completion: .contentProcessed { _ in cont.resume() })
        }
    }

    var cable: Bool { Self.loopback(connection.endpoint) }

    func close() { connection.cancel() }

    static func loopback(_ e: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = e else { return false }
        switch host {
        case .ipv4(let a): return a.isLoopback
        case .ipv6(let a): return a.isLoopback || a.asIPv4?.isLoopback == true
        case .name(let n, _): return n == "localhost"
        @unknown default: return false
        }
    }
}
#endif
