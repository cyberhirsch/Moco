import Foundation

/// Sony's PTP extension: operation and property codes, and how values are packed.
/// Checked against two public open-source clients (tested by their authors on other bodies);
/// nothing here is confirmed on an A7C II yet. GAP(cam-properties).
public enum Sony {
    // Operations
    public static let getDeviceInfo: UInt16 = 0x1001
    public static let openSession: UInt16 = 0x1002
    public static let closeSession: UInt16 = 0x1003
    public static let getObjectInfo: UInt16 = 0x1008
    public static let getObject: UInt16 = 0x1009
    /// Handshake step; parameters are the step number (1, 2, 3) and two zeros.
    public static let connect: UInt16 = 0x9201
    /// Parameters: protocol version, 1 for the extended list. Answers with the version the camera speaks.
    public static let getExtDeviceInfo: UInt16 = 0x9202
    /// Sets a value (shutter, ISO ...). Parameter: property code; data: the value in the property's type.
    public static let setValue: UInt16 = 0x9205
    /// Presses or releases a control (shutter button, record button ...). Parameter: control code.
    public static let control: UInt16 = 0x9207
    public static let getAllProperties: UInt16 = 0x9209

    /// Protocol version 3.00, spoken by bodies from about 2020 on. Older bodies speak 2.00.
    public static let version300: UInt16 = 300
    public static let version200: UInt16 = 200

    // Properties
    public static let whiteBalanceMode: UInt16 = 0x5005
    public static let aperture: UInt16 = 0x5007
    public static let focusMode: UInt16 = 0x500A
    public static let exposureMode: UInt16 = 0x500E
    public static let shutter: UInt16 = 0xD20D
    public static let colourTemperature: UInt16 = 0xD20F
    public static let pendingFiles: UInt16 = 0xD215
    public static let batteryPercent: UInt16 = 0xD218
    public static let recordingState: UInt16 = 0xD21D
    public static let iso: UInt16 = 0xD21E
    public static let liveViewStatus: UInt16 = 0xD221
    public static let saveDestination: UInt16 = 0xD222
    public static let focusPosition: UInt16 = 0xD24C
    /// 1 while the camera accepts focus steps (it is in manual focus), 0 while it does not.
    public static let focusAdjustEnabled: UInt16 = 0xD235
    public static let autoFocusAdjustEnabled: UInt16 = 0xD236
    /// Focus position as a number the camera accepts back: write `focusAbsoluteSet`, read `focusAbsolute`.
    public static let focusAbsoluteSet: UInt16 = 0xE042
    public static let focusAbsolute: UInt16 = 0xE043

    // Controls
    public static let halfPress: UInt16 = 0xD2C1
    public static let release: UInt16 = 0xD2C2
    public static let movieButton: UInt16 = 0xD2C8
    /// Manual focus step: a signed 16-bit number, -7 (near, large) ... 7 (far, large).
    public static let focusAdjust: UInt16 = 0xD2D1
    /// Buttons that move focus one step nearer or farther.
    public static let focusNearButton: UInt16 = 0xD2D7
    public static let focusFarButton: UInt16 = 0xD2D8
    /// A touch on the picture at (x, y), as on the camera's own screen. What it does (focus, tracking,
    /// shutter) is the camera's Touch Function setting. GAP(cam-touch): the code is taken from the list of
    /// controls the A7C II reports and from its own verdict events, not yet seen to focus.
    public static let remoteTouch: UInt16 = 0xD2E4
    public static let remoteTouchCancel: UInt16 = 0xD2E5
    /// Moves the autofocus area to (x, y) without focusing. GAP(cam-touch).
    public static let afAreaPosition: UInt16 = 0xD2DC
    /// The grid touch and area positions are given on.
    public static let touchWidth = 640
    public static let touchHeight = 480

    public static let buttonUp: UInt64 = 1
    public static let buttonDown: UInt64 = 2

    // Events
    public static let eventPropertyChanged: UInt16 = 0xC203
    public static let eventCaptured: UInt16 = 0xC206
    /// The camera's verdict on a control: parameters are operation << 16 | control code, then a result.
    public static let eventOperationResult: UInt16 = 0xC222

    public static let whiteBalanceKelvinMode: UInt64 = 0x8012
    public static let focusModeManual: UInt64 = 0x0001
    public static let liveViewHandle: UInt32 = 0xFFFF_C002

    // PTP data types
    public static let typeInt8: UInt16 = 1
    public static let typeUInt8: UInt16 = 2
    public static let typeInt16: UInt16 = 3
    public static let typeUInt16: UInt16 = 4
    public static let typeUInt32: UInt16 = 6

    /// One entry of the "all properties" list.
    public struct Property: Equatable, Sendable {
        public var code: UInt16
        public var type: UInt16
        /// 1 when the property can be set at all.
        public var getSet: UInt8
        /// 0 = not valid now, 1 = can be read and set, 2 = read only for now.
        public var enabled: UInt8
        public var current: UInt64
        /// Values the camera offers for this property, empty when it gives a range or nothing.
        public var choices: [UInt64] = []
        /// Minimum, maximum and step when the camera gives a range.
        public var range: [UInt64] = []

        public init(code: UInt16, type: UInt16, getSet: UInt8 = 1, enabled: UInt8 = 1, current: UInt64,
                    choices: [UInt64] = [], range: [UInt64] = []) {
            self.code = code
            self.type = type
            self.getSet = getSet
            self.enabled = enabled
            self.current = current
            self.choices = choices
            self.range = range
        }

        public var isWritable: Bool { getSet == 1 && enabled == 1 }
    }

    /// Result of reading the "all properties" list.
    public struct PropertyList: Sendable {
        public var properties: [UInt16: Property] = [:]
        /// How many entries the camera said it sent, and how many could be read.
        public var declared = 0
        public var parsed = 0
        /// "two lists", "one list" or "mixed": how the choice lists turned out to be laid out.
        public var layout = ""
        public var isComplete: Bool { declared == parsed }
    }

    /// Answer to `getExtDeviceInfo`: protocol version, then the property and control codes the body knows.
    public struct DeviceInfo: Equatable, Sendable {
        public var version: UInt16
        public var properties: [UInt16]
        public var controls: [UInt16]
    }

    public static func parseDeviceInfo(_ data: Data) -> DeviceInfo? {
        guard let version = data.le16(0) else { return nil }
        var at = 2
        func codes() -> [UInt16] {
            guard let n = data.le32(at), at + 4 + Int(n) * 2 <= data.count else { return [] }
            at += 4
            defer { at += Int(n) * 2 }
            return (0..<Int(n)).compactMap { data.le16(at + $0 * 2) }
        }
        let properties = codes()
        return DeviceInfo(version: version, properties: properties, controls: codes())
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

    /// A value as the bytes the camera expects for `type`, nil for types that are not plain numbers.
    public static func encode(_ value: UInt64, type: UInt16) -> Data? {
        guard let width = size(ofType: type), width <= 8 else { return nil }
        var out = Data()
        for index in 0..<width { out.append(UInt8((value >> (8 * UInt64(index))) & 0xFF)) }
        return out
    }

    /// A point on the picture, 0...1 from the top left, as the 32-bit number the camera takes: x in the
    /// upper half, y in the lower, on a 640 by 480 grid.
    public static func encodePoint(x: Double, y: Double) -> Data {
        let px = UInt32((min(max(x, 0), 1) * Double(touchWidth - 1)).rounded())
        let py = UInt32((min(max(y, 0), 1) * Double(touchHeight - 1)).rounded())
        var out = Data()
        out.appendLE(px << 16 | py)
        return out
    }

    /// A signed step (focus) as a 16-bit two's complement value.
    public static func encodeSigned16(_ value: Int) -> Data {
        var out = Data()
        out.appendLE(UInt16(bitPattern: Int16(clamping: value)))
        return out
    }

    /// Parses the answer to `getAllProperties`: a 64-bit entry count, then the entries.
    ///
    /// Protocol 3.00 sends two choice lists per entry (values that can be set, values that can show up),
    /// 2.00 sends one. `twoLists` is what the protocol version says; if the list does not read cleanly
    /// that way the other layout is tried, and last a per-entry guess, so a layout surprise costs
    /// the tail of the list, not the connection.
    public static func parseProperties(_ data: Data, twoLists: Bool? = nil) -> PropertyList {
        var best = PropertyList()
        best.declared = Int(clamping: data.le(0, size: 8) ?? 0)
        for layout in [twoLists ?? true, !(twoLists ?? true)] {
            var list = PropertyList(declared: best.declared, layout: layout ? "two lists" : "one list")
            var at = 8
            while at + 6 <= data.count, let (property, next) = entry(data, at, twoLists: layout, strict: false) {
                list.properties[property.code] = property
                list.parsed += 1
                at = next
            }
            if list.isComplete, at == data.count { return list }
        }
        best.layout = "mixed"
        var at = 8
        while at + 6 <= data.count {
            guard let (property, next) = entry(data, at, twoLists: true, strict: true)
                    ?? entry(data, at, twoLists: false, strict: true)
                    ?? entry(data, at, twoLists: true, strict: false) else { break }
            best.properties[property.code] = property
            best.parsed += 1
            at = next
        }
        return best
    }

    private static func plausibleHeader(_ data: Data, _ at: Int) -> Bool {
        if at == data.count { return true }
        guard let code = data.le16(at), let type = data.le16(at + 2) else { return false }
        let knownType = size(ofType: type) != nil || type == 0xFFFF || (0x4001...0x400A).contains(type)
        return knownType && ((0x5000...0x5FFF).contains(code) || (0xD000...0xFFFF).contains(code))
    }

    /// Reads one entry at `at`: code, type, get/set, enabled, default value, current value, form flag,
    /// then the form. With `strict`, only accepts it if another entry (or the end) follows.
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
        var range: [UInt64] = []
        switch form {
        case 0:
            break
        case 1:                                              // range: minimum, maximum, step
            guard let low = value(), let high = value(), let step = value() else { return nil }
            range = [low, high, step]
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
        return (Property(code: code, type: type, getSet: UInt8(getSet), enabled: UInt8(enabled),
                         current: current, choices: choices, range: range), at)
    }

    // MARK: live view

    /// The JPEG inside a live view object: the object starts with the picture's offset and size
    /// (two 32-bit numbers), then focus frame information, then the picture. Nil when no frame is ready.
    public static func liveViewJPEG(_ data: Data) -> Data? {
        let bytes = Data(data)                               // indices from 0
        if let offset = bytes.le32(0), let size = bytes.le32(4), size > 2,
           Int(offset) + Int(size) <= bytes.count, Int(offset) >= 8 {
            let picture = bytes.subdata(in: Int(offset)..<Int(offset) + Int(size))
            if picture.starts(with: [0xFF, 0xD8]) { return picture }
        }
        // Header not as expected: look for the start of a JPEG instead.
        guard let start = bytes.range(of: Data([0xFF, 0xD8, 0xFF]))?.lowerBound else { return nil }
        return bytes.subdata(in: start..<bytes.count)
    }

    // MARK: value packing

    /// Shutter: numerator in the high 16 bits, denominator in the low 16. Nil for bulb and "no value".
    public static func shutterSeconds(_ raw: UInt64) -> Double? {
        let numerator = Double((raw >> 16) & 0xFFFF)
        let denominator = Double(raw & 0xFFFF)
        guard raw != 0, raw != 0xFFFF_FFFF, denominator > 0, numerator > 0 else { return nil }
        return numerator / denominator
    }

    /// Fractions are sent as 1/x, times from 0.4 s on as tenths of a second over 10.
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

    public static func apertureRaw(_ fNumber: Double) -> UInt64 {
        UInt64(min(max((fNumber * 100).rounded(), 1), 0xFFFC))
    }

    /// Readable name for the codes this app uses, for the log.
    public static func name(_ code: UInt16) -> String {
        switch code {
        case whiteBalanceMode: return "white balance mode"
        case aperture: return "aperture"
        case focusMode: return "focus mode"
        case exposureMode: return "exposure mode"
        case shutter: return "shutter"
        case colourTemperature: return "colour temperature"
        case pendingFiles: return "pending files"
        case batteryPercent: return "battery"
        case recordingState: return "recording state"
        case iso: return "ISO"
        case liveViewStatus: return "live view status"
        case saveDestination: return "save destination"
        case focusPosition: return "focus position"
        case focusAdjustEnabled: return "focus steps enabled"
        case autoFocusAdjustEnabled: return "autofocus adjust enabled"
        case focusAbsoluteSet: return "focus position to set"
        case focusAbsolute: return "focus position (absolute)"
        case focusNearButton: return "focus near button"
        case focusFarButton: return "focus far button"
        case halfPress: return "half press"
        case release: return "release"
        case movieButton: return "movie button"
        case focusAdjust: return "focus step"
        case remoteTouch: return "touch on the picture"
        case remoteTouchCancel: return "touch cancel"
        case afAreaPosition: return "autofocus area position"
        default: return String(format: "0x%04X", code)
        }
    }
}
