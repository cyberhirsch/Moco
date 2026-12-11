public typealias Bytes = [UInt8]

extension Array where Element == UInt8 {
    /// Bytes from a hex string. Spaces are ignored. Traps on malformed input: for literals only.
    public init(hex: String) {
        let digits = hex.filter { !$0.isWhitespace }
        precondition(digits.count % 2 == 0, "odd number of hex digits")
        var out = Bytes()
        var index = digits.startIndex
        while index < digits.endIndex {
            let next = digits.index(index, offsetBy: 2)
            guard let byte = UInt8(digits[index..<next], radix: 16) else { preconditionFailure("not hex: \(hex)") }
            out.append(byte)
            index = next
        }
        self = out
    }

    /// Bytes from user-supplied hex, nil if it is not valid.
    public static func parse(hex: String) -> Bytes? {
        let digits = hex.filter { !$0.isWhitespace }
        guard digits.count % 2 == 0, digits.allSatisfy({ $0.isHexDigit }) else { return nil }
        return Bytes(hex: digits)
    }

    public var hex: String {
        map { byte in
            let s = String(byte, radix: 16)
            return s.count == 1 ? "0" + s : s
        }.joined()
    }

    public var spacedHex: String {
        map { byte in
            let s = String(byte, radix: 16)
            return s.count == 1 ? "0" + s : s
        }.joined(separator: " ")
    }
}

func be16(_ value: Int) -> Bytes {
    [UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
}

func be32(_ value: UInt32) -> Bytes {
    [UInt8((value >> 24) & 0xff), UInt8((value >> 16) & 0xff), UInt8((value >> 8) & 0xff), UInt8(value & 0xff)]
}
