// Zeapon AXIS slider and PONS head: frame building.
// Layouts come from docs/PROTOCOL.md, which was read from the vendor app's code
// and is not yet confirmed on hardware. Ported from probe/zprobe/proto.py.

public enum DeviceKind: String, Sendable, Codable, CaseIterable {
    case slider
    case pons
}

public struct FrameError: Error, CustomStringConvertible, Equatable {
    public let description: String
}

public enum Zeapon {
    // GAP(names): advertised names and services, as the vendor app expects them.
    public static let sliderService = "00000001-1212-EFDE-1523-785FEF13D123"
    public static let sliderWrite = "0000F001-1212-EFDE-1523-785FEF13D123"
    public static let sliderNotify = "0000F004-1212-EFDE-1523-785FEF13D123"
    public static let ponsService = "0000F001-1212-EFDE-1523-785FEF13D123"
    public static let ponsCharacteristic = "0000FF02-1212-EFDE-1523-785FEF13D123"

    public static let terminator: Bytes = [0x0d, 0x0a, 0x82]
    public static let ponsFrameLength = 12
    public static let maxSpeed = 1200

    /// Device kind from the advertised name, as the vendor app decides it.
    public static func kind(fromName name: String?) -> DeviceKind? {
        guard let name, !name.isEmpty else { return nil }
        if name.hasPrefix("ZP-AXIS Slider") { return .slider }
        if name.contains("PONS Pan") { return .pons }
        return nil
    }

    /// Wraps a command body for the wire.
    ///
    /// slider: `[addr][body] 0d 0a 82` (addr 0 = device, 1 = slide, 2 = pan)
    /// pons:   `[body]` zero-padded to 12 bytes, no addr, no terminator
    public static func frame(_ kind: DeviceKind, addr: UInt8? = nil, body: Bytes) throws -> Bytes {
        switch kind {
        case .slider:
            let address = addr ?? 0
            guard address <= 2 else { throw FrameError(description: "slider addr must be 0, 1 or 2") }
            return [address] + body + terminator
        case .pons:
            guard body.count <= ponsFrameLength else { throw FrameError(description: "PONS body longer than 12 bytes") }
            return body + Bytes(repeating: 0, count: ponsFrameLength - body.count)
        }
    }

    /// Speed value for a jog at `percent` (1...100).
    public static func jogSpeed(_ kind: DeviceKind, percent: Double) -> Int {
        let pct = abs(percent)
        let scaled: Int
        switch kind {
        case .slider: scaled = max(Int(pct * 0.9), 1)   // the app scales the slider by 0.9
        case .pons: scaled = Int(pct)
        }
        return maxSpeed * scaled / 100
    }

    public static func pointSpeed(percent: Int) -> Int {
        maxSpeed * percent / 100
    }
}

/// Command bodies, without address byte and terminator.
public enum Body {
    public static let firmware = Bytes(hex: "fe04")
    public static let status = Bytes(hex: "0800")
    public static let speedLevel = Bytes(hex: "fe07")
    public static let batterySlider = Bytes(hex: "fd02")
    public static let batteryPons = Bytes(hex: "fe02")
    public static let panDirection = Bytes(hex: "400402")
    /// Sent to the PONS: "your slider is an AXIS".
    public static let announceAxisToHead = Bytes(hex: "8006")
    /// Sent to the slider: "your head is a PONS".
    public static let announcePonsToSlider = Bytes(hex: "8001")
    public static let cleanPoints = Bytes(hex: "000000")

    /// `02 DD 00 SH SL`. Direction 1 or 2; speed 0 stops and makes the device report its position.
    public static func jog(direction: Int, speed: Int) throws -> Bytes {
        guard direction == 1 || direction == 2 else { throw FrameError(description: "direction must be 1 or 2") }
        guard (0...0xffff).contains(speed) else { throw FrameError(description: "speed out of range") }
        return [0x02, UInt8(direction), 0x00] + be16(speed)
    }

    public static func stop(direction: Int = 1) throws -> Bytes {
        try jog(direction: direction, speed: 0)
    }

    /// `1i i0 VV S1..S4 PP`; index 0 = A, 1 = B ...
    public static func createPoint(index: Int, step: Bytes, percent: Int = 100) throws -> Bytes {
        guard (0...5).contains(index), step.count == 4, (1...100).contains(percent) else {
            throw FrameError(description: "index 0...5, a 4-byte step and percent 1...100")
        }
        return [0x10 | UInt8(index), UInt8(index << 4), UInt8(Zeapon.pointSpeed(percent: percent) / 24)]
            + step + [UInt8(percent)]
    }

    public static func readPoint(index: Int) -> Bytes {
        [0x03, UInt8(index + 1)]
    }

    public static func pointSpeed(percent: Int) -> Bytes {
        [0x01, 0x01] + be16(Zeapon.pointSpeed(percent: percent))
    }

    /// Linked mode: tell a device about a peer axis' keyframe. `30 01 [c i][i 0] VH VL step`
    public static func mapPoint(axisCode: Int, index: Int, step: Bytes, percent: Int = 100) -> Bytes {
        [0x30, 0x01, UInt8((axisCode << 4) | index), UInt8(index << 4)]
            + be16(Zeapon.pointSpeed(percent: percent)) + step
    }

    public static func mapSpeed(axisCode: Int, percent: Int) -> Bytes {
        [0x30, 0x02, UInt8(axisCode << 4)] + be16(Zeapon.pointSpeed(percent: percent))
    }

    public static func playTime(suffix: Bytes) -> Bytes {
        Bytes(hex: "3007") + suffix
    }

    public static func backToStart(suffix: Bytes) -> Bytes {
        Bytes(hex: "350400") + suffix
    }

    public enum RunAction: UInt8, Sendable {
        case stop = 0x00
        case start = 0x01
        case loop = 0x05
    }

    public static func run(suffix: Bytes, video: Bool, action: RunAction) -> Bytes {
        [0x35, video ? 0x02 : 0x01, action.rawValue] + suffix
    }

    /// `00 AA BB`, 1-based point numbers. Same bytes as "delete point" for (i, 1).
    public static func gotoPoint(_ a: Int, _ b: Int) -> Bytes {
        [0x00, UInt8(a), UInt8(b)]
    }
}
