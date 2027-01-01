import Darwin
import Foundation
@preconcurrency import IOKit
@preconcurrency import IOKit.serial

public struct SerialPortInfo: Sendable, Hashable, Identifiable {
    public let id: UInt64
    public let path: String
    public let product: String
    public let manufacturer: String
    public let vendorId: UInt16
    public let productId: UInt16
}

public final class SerialPortMonitor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "viaduct.serial.monitor")
    private var port: IONotificationPortRef?
    private var addedIterator: io_iterator_t = 0
    private var removedIterator: io_iterator_t = 0
    private var ports: [UInt64: SerialPortInfo] = [:]
    private var continuations: [UUID: AsyncStream<[SerialPortInfo]>.Continuation] = [:]

    public init() {
        queue.async { self.start() }
    }

    deinit {
        if addedIterator != 0 { IOObjectRelease(addedIterator) }
        if removedIterator != 0 { IOObjectRelease(removedIterator) }
        if let port { IONotificationPortDestroy(port) }
    }

    public var updates: AsyncStream<[SerialPortInfo]> {
        AsyncStream { continuation in
            let key = UUID()
            queue.async {
                self.continuations[key] = continuation
                continuation.yield(self.snapshot)
            }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.queue.async { self.continuations[key] = nil }
            }
        }
    }

    private var snapshot: [SerialPortInfo] { ports.values.sorted { $0.id < $1.id } }

    private static func matching() -> CFMutableDictionary {
        let dictionary = IOServiceMatching(kIOSerialBSDServiceValue) as NSMutableDictionary
        dictionary[kIOSerialBSDTypeKey] = kIOSerialBSDAllTypes
        return dictionary as CFMutableDictionary
    }

    private func start() {
        guard let port = IONotificationPortCreate(kIOMainPortDefault) else { return }
        self.port = port
        IONotificationPortSetDispatchQueue(port, queue)
        let context = Unmanaged.passUnretained(self).toOpaque()
        IOServiceAddMatchingNotification(port, kIOFirstMatchNotification, Self.matching(), { context, iterator in
            guard let context else { return }
            Unmanaged<SerialPortMonitor>.fromOpaque(context).takeUnretainedValue().drainAdded(iterator)
        }, context, &addedIterator)
        IOServiceAddMatchingNotification(port, kIOTerminatedNotification, Self.matching(), { context, iterator in
            guard let context else { return }
            Unmanaged<SerialPortMonitor>.fromOpaque(context).takeUnretainedValue().drainRemoved(iterator)
        }, context, &removedIterator)
        drainAdded(addedIterator)
        drainRemoved(removedIterator)
    }

    private func drainAdded(_ iterator: io_iterator_t) {
        var changed = false
        while case let service = IOIteratorNext(iterator), service != 0 {
            if let info = Self.info(service) {
                ports[info.id] = info
                changed = true
            }
            IOObjectRelease(service)
        }
        if changed { publish() }
    }

    private func drainRemoved(_ iterator: io_iterator_t) {
        var changed = false
        while case let service = IOIteratorNext(iterator), service != 0 {
            var id: UInt64 = 0
            if IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS, ports.removeValue(forKey: id) != nil {
                changed = true
            }
            IOObjectRelease(service)
        }
        if changed { publish() }
    }

    private static func info(_ service: io_object_t) -> SerialPortInfo? {
        var id: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(service, &id) == KERN_SUCCESS,
              let path = IORegistryEntryCreateCFProperty(service, kIOCalloutDeviceKey as CFString, kCFAllocatorDefault, 0)?
                .takeRetainedValue() as? String,
              path.hasPrefix("/dev/cu.usbmodem"), hasHIDInterface(service) else { return nil }
        func search(_ key: String) -> Any? {
            IORegistryEntrySearchCFProperty(service, kIOServicePlane, key as CFString, kCFAllocatorDefault,
                                            IOOptionBits(kIORegistryIterateRecursively | kIORegistryIterateParents))
        }
        func number(_ key: String) -> UInt16 {
            (search(key) as? NSNumber).map { UInt16(truncatingIfNeeded: $0.intValue) } ?? 0
        }
        return SerialPortInfo(id: id, path: path,
                              product: search("USB Product Name") as? String ?? search("kUSBProductString") as? String ?? "",
                              manufacturer: search("USB Vendor Name") as? String ?? search("kUSBVendorString") as? String ?? "",
                              vendorId: number("idVendor"), productId: number("idProduct"))
    }

    private static func hasHIDInterface(_ service: io_object_t) -> Bool {
        var entry = service
        IOObjectRetain(entry)
        var device: io_object_t = 0
        while device == 0 {
            var parent: io_object_t = 0
            let status = IORegistryEntryGetParentEntry(entry, kIOServicePlane, &parent)
            IOObjectRelease(entry)
            guard status == KERN_SUCCESS else { return false }
            if IOObjectConformsTo(parent, "IOUSBHostDevice") != 0 { device = parent } else { entry = parent }
        }
        defer { IOObjectRelease(device) }
        var iterator: io_iterator_t = 0
        guard IORegistryEntryCreateIterator(device, kIOServicePlane, IOOptionBits(kIORegistryIterateRecursively), &iterator) == KERN_SUCCESS else {
            return false
        }
        defer { IOObjectRelease(iterator) }
        while case let child = IOIteratorNext(iterator), child != 0 {
            defer { IOObjectRelease(child) }
            guard IOObjectConformsTo(child, "IOUSBHostInterface") != 0,
                  let value = IORegistryEntryCreateCFProperty(child, "bInterfaceClass" as CFString, kCFAllocatorDefault, 0)?
                    .takeRetainedValue() as? NSNumber else { continue }
            if value.intValue == 3 { return true }
        }
        return false
    }

    private func publish() {
        let list = snapshot
        for continuation in continuations.values { continuation.yield(list) }
    }
}

public final class SerialStudioTransport: StudioTransport, @unchecked Sendable {
    public let kind = StudioTransportKind.usb
    public let label: String
    private let path: String
    private let queue = DispatchQueue(label: "viaduct.serial.transport")
    private var descriptor: Int32 = -1
    private var source: DispatchSourceRead?
    private var continuation: AsyncStream<[UInt8]>.Continuation?

    public init(port: SerialPortInfo) {
        path = port.path
        label = port.product.isEmpty ? port.path : port.product
    }

    public func open() async throws -> AsyncStream<[UInt8]> {
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<AsyncStream<[UInt8]>, Error>) in
            queue.async {
                do {
                    result.resume(returning: try self.openOnQueue())
                } catch {
                    result.resume(throwing: error)
                }
            }
        }
    }

    private func openOnQueue() throws -> AsyncStream<[UInt8]> {
        closeOnQueue()
        let fd = Darwin.open(path, O_RDWR | O_NOCTTY | O_NONBLOCK)
        guard fd >= 0 else { throw ProtocolError("The keyboard’s USB connection can’t be opened. \(String(cString: strerror(errno))).") }
        guard ioctl(fd, TIOCEXCL) == 0 else {
            Darwin.close(fd)
            throw ProtocolError("The keyboard’s USB connection is in use by another app.")
        }
        var settings = termios()
        if tcgetattr(fd, &settings) == 0 {
            cfmakeraw(&settings)
            settings.c_cflag |= tcflag_t(CLOCAL | CREAD)
            cfsetspeed(&settings, speed_t(B115200))
            tcsetattr(fd, TCSANOW, &settings)
        }
        tcflush(fd, TCIOFLUSH)
        descriptor = fd
        let (stream, continuation) = AsyncStream<[UInt8]>.makeStream()
        self.continuation = continuation
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: queue)
        source.setEventHandler { [weak self] in self?.readAvailable() }
        source.setCancelHandler { Darwin.close(fd) }
        self.source = source
        source.resume()
        return stream
    }

    private func readAvailable() {
        guard descriptor >= 0 else { return }
        var buffer = [UInt8](repeating: 0, count: 4096)
        let count = buffer.withUnsafeMutableBytes { Darwin.read(descriptor, $0.baseAddress, $0.count) }
        if count > 0 {
            continuation?.yield(Array(buffer[0..<count]))
        } else if count == 0 || (errno != EAGAIN && errno != EINTR) {
            closeOnQueue()
        }
    }

    public func write(_ bytes: [UInt8]) async throws {
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
            queue.async {
                var offset = 0
                var stalls = 0
                while offset < bytes.count {
                    guard self.descriptor >= 0 else {
                        result.resume(throwing: ProtocolError("The keyboard is disconnected."))
                        return
                    }
                    let written = bytes.withUnsafeBytes {
                        Darwin.write(self.descriptor, $0.baseAddress! + offset, bytes.count - offset)
                    }
                    if written > 0 {
                        offset += written
                        stalls = 0
                    } else if written < 0 && (errno == EAGAIN || errno == EINTR) && stalls < 200 {
                        stalls += 1
                        usleep(5000)
                    } else {
                        result.resume(throwing: ProtocolError("Sending to the keyboard failed. \(String(cString: strerror(errno)))."))
                        return
                    }
                }
                result.resume()
            }
        }
    }

    public func close() {
        queue.async { self.closeOnQueue() }
    }

    private func closeOnQueue() {
        source?.cancel()
        source = nil
        descriptor = -1
        continuation?.finish()
        continuation = nil
    }
}
