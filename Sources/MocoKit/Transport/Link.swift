/// A connection to one device: raw bytes out, raw notification bytes in.
/// Implemented by the Bluetooth link and by the simulator.
@MainActor
public protocol Link: AnyObject {
    var onData: ((Bytes) -> Void)? { get set }
    func open() async throws
    func write(_ data: Bytes) async throws
    func close() async
}

public struct LinkError: Error, CustomStringConvertible, Equatable {
    public let description: String
    public init(_ description: String) { self.description = description }
}
