#if os(Windows)
import CWasapi
import Foundation
import WinSDK

/// Сеансы записи WASAPI: какие процессы сейчас берут звук с микрофонов. Разрешений не нужно.
extension MicUsers {
    public static func current() -> [App] {
        var pids = [UInt32](repeating: 0, count: 64)
        let n = Int(wasapi_mic_users(&pids, Int32(pids.count)))
        let me = UInt32(GetCurrentProcessId())
        var seen = Set<String>()
        var out: [App] = []
        for pid in pids.prefix(max(0, n)) where pid != me {
            var path = [UInt16](repeating: 0, count: 1024)
            var name = [UInt16](repeating: 0, count: 256)
            guard wasapi_process(pid, &path, Int32(path.count), &name, Int32(name.count)) != 0,
                  let a = app(path: String(decodingCString: path, as: UTF16.self), description: String(decodingCString: name, as: UTF16.self),
                              pid: Int32(bitPattern: pid)),
                  seen.insert(a.bundleID).inserted else { continue }
            out.append(a)
        }
        return out
    }
}
#endif
