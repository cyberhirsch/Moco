import Foundation

/// Sony's PTP extension: operation and property codes, and how values are packed.
/// From public descriptions of the protocol; nothing here is confirmed on an A7C II yet. GAP(cam-properties).
public enum Sony {
    // Operations
    public static let openSession: UInt16 = 0x1002
    public static let getObject: UInt16 = 0x1009
    public static let connect: UInt16 = 0x9201
    public static let getExtDeviceInfo: UInt16 = 0x9202
    /// Sets a value (shutter, ISO ...).
    public static let setValue: UInt16 = 0x9205
    /// Presses or releases a control (shutter button, record button ...).
    public static let control: UInt16 = 0x9207
    public static let getAllProperties: UInt16 = 0x9209
    public static let protocolVersion: UInt32 = 0x012C

    // Properties
    public static let whiteBalanceMode: UInt16 = 0x5005
    public static let aperture: UInt16 = 0x5007
    public static let shutter: UInt16 = 0xD20D
    public static let colourTemperature: UInt16 = 0xD20F
    public static let recordingState: UInt16 = 0xD21D
    public static let iso: UInt16 = 0xD21E
    // Controls
    public static let halfPress: UInt16 = 0xD2C1
    public static let release: UInt16 = 0xD2C2
    public static let movieButton: UInt16 = 0xD2C8

    public static let whiteBalanceKelvinMode: UInt64 = 0x8012
    public static let liveViewHandle: UInt32 = 0xFFFF_C002

    /// One entry of the "all properties" list.
    public struct Property: Equatable, Sendable {
        public var code: UInt16
        public var type: UInt16
        public var writable: Bool
        public var enabled: Bool
        public var current: UInt64
        /// Values the camera offers for this property, empty when it gives a range or nothing.
        public var choices: [UInt64] = []

        /// Bytes of one value of this property's type.
        public var size: Int { Sony.size(ofType: type) ?? 0 }
    }

    /// Size in bytes of a fixed-size PTP data type, nil for strings and arrays.
    static func size(ofType type: UInt16) -> Int? {
        switch type {
        case 1, 2: return 1
        case 3, 4: return 2
        case 5, 6: return 4
        case 7, 8: return 8
        case 9, 10: return 16
        default: return nil
        }
    }

    /// Parses the answer to `getAllProperties`. Stops quietly at the first entry it cannot read,
    /// so a layout surprise costs the tail of the list, not the connection.
    public static func parseProperties(_ data: Data) -> [UInt16: Property] {
        var result: [UInt16: Property] = [:]
        var at = 8                                           // the list starts with a 64-bit entry count
        while at + 6 <= data.count {
            // Newer bodies send two choice lists (settable, readable); older ones send one.
            guard let (property, next) = entry(data, at, twoLists: true, strict: true)
                    ?? entry(data, at, twoLists: false, strict: true)
                    ?? entry(data, at, twoLists: true, strict: false) else { break }
            result[property.code] = property
            at = next
        }
        return result
    }

    private static func plausibleHeader(_ data: Data, _ at: Int) -> Bool {
        if at == data.count { return true }
        guard let code = data.le16(at), let type = data.le16(at + 2) else { return false }
        let knownType = size(ofType: type) != nil || type == 0xFFFF || (0x4001...0x400A).contains(type)
        return knownType && ((0x5000...0x5FFF).contains(code) || (0xD000...0xDFFF).contains(code))
    }

    /// Reads one entry at `at`; with `strict`, only accepts it if another entry (or the end) follows.
    private static func entry(_ data: Data, _ start: Int, twoLists: Bool, strict: Bool) -> (Property, Int)? {
        var at = start
        guard let code = data.le16(at), let type = data.le16(at + 2),
              let getSet = data.le(at + 4, size: 1), let enabled = data.le(at + 5, size: 1) else { return nil }
        at += 6

        /// Reads one value of the entry's type; returns it as an unsigned number where it is one.
        func value() -> UInt64? {
            if let width = Sony.size(ofType: type) {
                guard at + width <= data.count else { return nil }
                defer { at += width }
                return data.le(at, size: min(width, 8))
            }
            if type == 0xFFFF {                              // string: character count, then UTF-16
                guard let chars = data.le(at, size: 1), at + 1 + Int(chars) * 2 <= data.count else { return nil }
                at += 1 + Int(chars) * 2
                return 0
            }
            if (0x4001...0x400A).contains(type), let element = Sony.size(ofType: type & 0x000F),
               let n = data.le32(at), at + 4 + Int(n) * element <= data.count {
                at += 4 + Int(n) * element
                return 0
            }
            return nil
        }

        guard value() != nil, let current = value(), let form = data.le(at, size: 1) else { return nil }
        at += 1
        var choices: [UInt64] = []
        switch form {
        case 0:
            break
        case 1:                                              // range: minimum, maximum, step
            guard value() != nil, value() != nil, value() != nil else { return nil }
        case 2:
            for list in 0..<(twoLists ? 2 : 1) {
                guard let n = data.le16(at) else { return nil }
                at += 2
                var values: [UInt64] = []
                for _ in 0..<n {
                    guard let v = value() else { return nil }
                    values.append(v)
                }
                if list == 0 || choices.isEmpty { choices = values }
            }
        default:
            return nil
        }
        if strict, !plausibleHeader(data, at) { return nil }
        return (Property(code: code, type: type, writable: getSet == 1, enabled: enabled != 0,
                         current: current, choices: choices), at)
    }

    // MARK: value packing

    /// Shutter: numerator in the high 16 bits, denominator in the low 16. Nil for bulb and "no value".
    public static func shutterSeconds(_ raw: UInt64) -> Double? {
        let numerator = Double((raw >> 16) & 0xFFFF)
        let denominator = Double(raw & 0xFFFF)
        guard raw != 0, raw != 0xFFFF_FFFF, denominator > 0, numerator > 0 else { return nil }
        return numerator / denominator
    }

    public static func shutterRaw(_ seconds: Double) -> UInt64 {
        if seconds < 0.4 {
            return (1 << 16) | UInt64(min(max((1 / seconds).rounded(), 1), 65535))
        }
        return (UInt64(min(max((seconds * 10).rounded(), 1), 65535)) << 16) | 10
    }

    /// ISO: the value in the low 24 bits, mode flags above. Nil for auto.
    public static func isoValue(_ raw: UInt64) -> Double? {
        let value = raw & 0x00FF_FFFF
        return value == 0 || value == 0x00FF_FFFF ? nil : Double(value)
    }

    /// Aperture: f-number times 100. Nil for "closed" and "no lens".
    public static func apertureValue(_ raw: UInt64) -> Double? {
        raw == 0 || raw >= 0xFFFD ? nil : Double(raw) / 100
    }
}
