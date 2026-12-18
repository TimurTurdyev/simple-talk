import Foundation
#if os(Windows)
import CDNSSD
#endif

/// Объявление службы в сети там, где нет Bonjour из Network.framework: телефон находит компьютер по mDNS.
/// Указатель только хранится и отдаётся системе один раз при остановке.
final class DNSSD: @unchecked Sendable {
    private let handle: UnsafeMutableRawPointer

    private init(_ handle: UnsafeMutableRawPointer) {
        self.handle = handle
    }

    /// nil - объявить не вышло (или система не умеет): телефон тогда найдёт компьютер только по кабелю.
    static func register(name: String, type: String, port: UInt16, txt: [String: String]) -> DNSSD? {
        #if os(Windows)
        let host = PhoneInbox.computerName.split(separator: ".").first.map(String.init) ?? "pc"
        let pairs = txt.sorted { $0.key < $1.key }
        var strings: [UnsafeMutablePointer<wchar_t>] = []
        func wide(_ s: String) -> UnsafeMutablePointer<wchar_t> {
            let units = Array(s.utf16) + [0]
            let p = UnsafeMutablePointer<wchar_t>.allocate(capacity: units.count)
            for (i, u) in units.enumerated() { p[i] = wchar_t(u) }
            strings.append(p)
            return p
        }
        defer { strings.forEach { $0.deallocate() } }
        var keys: [UnsafePointer<wchar_t>?] = pairs.map { UnsafePointer(wide($0.key)) }
        var values: [UnsafePointer<wchar_t>?] = pairs.map { UnsafePointer(wide($0.value)) }
        let service = wide("\(name).\(type).local")
        let hostName = wide("\(host).local")
        guard let h = st_dnssd_register(service, hostName, port, &keys, &values, UInt32(pairs.count)) else { return nil }
        return DNSSD(h)
        #else
        return nil
        #endif
    }

    func stop() {
        #if os(Windows)
        st_dnssd_unregister(handle)
        #endif
    }
}
