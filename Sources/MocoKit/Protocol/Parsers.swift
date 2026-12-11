/// One received frame. `addr` is nil for the PONS, which has no address byte.
public struct Frame: Equatable, Sendable {
    public let addr: UInt8?
    public let body: Bytes

    public init(addr: UInt8?, body: Bytes) {
        self.addr = addr
        self.body = body
    }
}

public protocol FrameParser {
    mutating func feed(_ data: Bytes) -> [Frame]
}

/// Reassembles slider notifications into frames split on `0d 0a 82`.
/// The vendor app drops a buffer that holds no terminator; this keeps the remainder
/// so a frame split over two notifications is not lost.
public struct SliderParser: FrameParser {
    private var buffer = Bytes()

    public init() {}

    public mutating func feed(_ data: Bytes) -> [Frame] {
        buffer += data
        var out = [Frame]()
        while let end = Self.terminatorIndex(in: buffer) {
            let piece = Bytes(buffer[..<end])
            buffer = Bytes(buffer[(end + 3)...])
            if piece.count >= 2 {
                out.append(Frame(addr: piece[0], body: Bytes(piece[1...])))
            }
        }
        if buffer.count > 64 { buffer.removeAll() }   // garbage guard
        return out
    }

    private static func terminatorIndex(in bytes: Bytes) -> Int? {
        guard bytes.count >= 3 else { return nil }
        for i in 0...(bytes.count - 3) where bytes[i] == 0x0d && bytes[i + 1] == 0x0a && bytes[i + 2] == 0x82 {
            return i
        }
        return nil
    }
}

/// Cuts PONS notifications into 12-byte blocks and trims them by opcode, like the vendor app.
public struct PonsParser: FrameParser {
    private var buffer = Bytes()

    /// Reply lengths kept per opcode prefix, in bytes. Order matters: first match wins.
    static let trims: [(prefix: String, length: Int)] = [
        ("03", 9), ("400402", 4), ("400410", 12), ("400411", 9), ("400412", 5),
        ("fe010a", 12), ("3001", 10), ("fe02", 3), ("fe04", 5), ("fe07", 4),
        ("2009", 4), ("2007", 4), ("3008", 4), ("3009", 5), ("2109", 4),
        ("1001", 3), ("1002", 3), ("08", 2), ("02", 5), ("0101", 3), ("1f10", 10),
        ("8006", 2), ("3501", 3), ("3503", 3), ("14", 2),
    ]

    public init() {}

    public mutating func feed(_ data: Bytes) -> [Frame] {
        buffer += data
        var out = [Frame]()
        while buffer.count >= Zeapon.ponsFrameLength {
            var block = Bytes(buffer[..<Zeapon.ponsFrameLength])
            buffer = Bytes(buffer[Zeapon.ponsFrameLength...])
            let hex = block.hex
            if let trim = Self.trims.first(where: { hex.hasPrefix($0.prefix) }) {
                block = Bytes(block[..<trim.length])
            }
            out.append(Frame(addr: nil, body: block))
        }
        return out
    }
}
