/// Thrown when a frame must not be sent.
public struct Blocked: Error, CustomStringConvertible, Equatable {
    public let description: String
}

/// Checks every outgoing frame. Sits in the lowest send path of every device.
public enum SafetyGuard {
    /// Firmware-update traffic. Never sent. There is deliberately no switch for this.
    static let firmwareUpdatePrefixes = ["fe01", "fe05", "fe0d", "4f54", "0d0a"]

    /// Known-harmless bodies, by hex prefix. Anything else needs `allowUnknown`.
    static let allowedPrefixes = [
        "fe04", "0800", "fe07", "fd02", "fe02", "400402", "3007",   // queries
        "10", "11", "12", "13", "14", "15",                        // create point 0...5
        "03",                                                      // read point
        "0101",                                                    // point speed
        "00",                                                      // clean / delete / go to point
        "3001", "3002",                                            // linked-mode mapping
        "8006", "8001",                                            // link announcements
        "350400", "350100", "350101", "350105",                    // back to start, preview
        "350200", "350201", "350205",                              // video run
    ]

    public static func check(_ kind: DeviceKind, wire: Bytes, maxSpeed: Int, allowUnknown: Bool = false) throws {
        let whole = wire.hex
        let body: Bytes
        switch kind {
        case .slider:
            guard wire.count >= 4, Bytes(wire.suffix(3)) == Zeapon.terminator else {
                throw Blocked(description: "slider frame without terminator (raw frames are firmware-update traffic)")
            }
            guard wire[0] <= 2 else { throw Blocked(description: "addr is not 00/01/02") }
            body = Bytes(wire[1..<(wire.count - 3)])
        case .pons:
            guard wire.count == Zeapon.ponsFrameLength else { throw Blocked(description: "PONS frame is not 12 bytes") }
            body = wire
        }
        let hex = body.hex
        if firmwareUpdatePrefixes.contains(where: { whole.hasPrefix($0) || hex.hasPrefix($0) }) {
            throw Blocked(description: "firmware-update prefix in \(whole): never sent")
        }
        if hex.hasPrefix("ff") {
            throw Blocked(description: "'close device' (ff) is not sent: effect unknown")
        }
        if hex.hasPrefix("02") {
            guard body.count >= 5, body[1] == 1 || body[1] == 2 else {
                throw Blocked(description: "jog direction must be 01 or 02")
            }
            let speed = Int(body[3]) << 8 | Int(body[4])
            guard speed <= maxSpeed else {
                throw Blocked(description: "jog speed \(speed) above the limit \(maxSpeed)")
            }
            return
        }
        if !allowUnknown && !allowedPrefixes.contains(where: { hex.hasPrefix($0) }) {
            throw Blocked(description: "body \(hex) is not on the allow-list")
        }
    }
}
