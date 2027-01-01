public enum StudioTransportKind: String, Sendable, Hashable {
    case usb = "USB"
    case bluetooth = "Bluetooth"
}

public protocol StudioTransport: AnyObject, Sendable {
    var kind: StudioTransportKind { get }
    var label: String { get }
    func open() async throws -> AsyncStream<[UInt8]>
    func write(_ bytes: [UInt8]) async throws
    func close()
    func disconnect()
}

extension StudioTransport {
    public func disconnect() {}
}
