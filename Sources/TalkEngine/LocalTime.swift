import Foundation
#if os(Windows)
import WinSDK
#endif

/// Местное время для названий, выгрузок и папок.
public enum LocalTime {
    /// Foundation на Windows не узнаёт пояс системы и считает всё по Гринвичу: берём его у Windows сами.
    /// Название пояса Windows ("Russian Standard Time") переводит в "Europe/Moscow" ICU, встроенный в Windows 10 и 11;
    /// без него - хотя бы нынешнее смещение.
    public static func fix() {
        #if os(Windows)
        var info = DYNAMIC_TIME_ZONE_INFORMATION()
        guard GetDynamicTimeZoneInformation(&info) != TIME_ZONE_ID_INVALID else { return }
        let key = withUnsafeBytes(of: info.TimeZoneKeyName) {
            String(decoding: $0.bindMemory(to: UInt16.self).prefix { $0 != 0 }, as: UTF16.self)
        }
        if let id = iana(key), let zone = TimeZone(identifier: id) {
            NSTimeZone.default = zone
        } else if let zone = TimeZone(secondsFromGMT: -Int(info.Bias) * 60) {
            NSTimeZone.default = zone
        }
        #endif
    }

    #if os(Windows)
    private static func iana(_ windowsID: String) -> String? {
        guard let icu = "icu.dll".withCString(encodedAs: UTF16.self, { LoadLibraryW($0) }),
              let f = GetProcAddress(icu, "ucal_getTimeZoneIDForWindowsID") else { return nil }
        typealias Lookup = @convention(c) (UnsafePointer<UInt16>, Int32, UnsafePointer<CChar>?,
                                           UnsafeMutablePointer<UInt16>, Int32, UnsafeMutablePointer<Int32>) -> Int32
        let lookup = unsafeBitCast(f, to: Lookup.self)
        var out = [UInt16](repeating: 0, count: 64)
        var status: Int32 = 0
        let id = Array(windowsID.utf16)
        guard !id.isEmpty else { return nil }
        let n = id.withUnsafeBufferPointer { lookup($0.baseAddress!, Int32($0.count), nil, &out, Int32(out.count), &status) }
        // Коды ICU: больше нуля - ошибка, ноль и меньше - успех.
        guard status <= 0, n > 0 else { return nil }
        return String(decoding: out.prefix(Int(n)), as: UTF16.self)
    }
    #endif
}
