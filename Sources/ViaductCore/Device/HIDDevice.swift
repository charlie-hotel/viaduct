import Foundation
@preconcurrency import IOKit
@preconcurrency import IOKit.hid

public typealias ReplyCheck = @Sendable ([UInt8]) -> Bool

public protocol DeviceChannel: Sendable {
    func request(_ payload: [UInt8], isReply: ReplyCheck?) async throws -> [UInt8]
    func send(_ payload: [UInt8]) async throws
}

extension DeviceChannel {
    public func request(_ payload: [UInt8]) async throws -> [UInt8] {
        try await request(payload, isReply: nil)
    }

    public func requestSeries(_ payloads: [[UInt8]], checks: [ReplyCheck?]) async throws -> [[UInt8]] {
        var replies: [[UInt8]] = []
        for (index, payload) in payloads.enumerated() {
            replies.append(try await request(payload, isReply: checks.indices.contains(index) ? checks[index] : nil))
        }
        return replies
    }
}

public enum RawHID {
    public static let usagePage: UInt16 = 0xFF60
    public static let usage: UInt16 = 0x61
    public static let defaultTimeout: Duration = .milliseconds(1000)

    public static func reportID(descriptor: [UInt8], usagePage page: UInt16 = usagePage, usage wanted: UInt16 = usage) -> UInt8 {
        var currentPage: UInt32 = 0
        var localUsages: [UInt32] = []
        var nesting = 0
        var insideTarget = false
        var cursor = descriptor.startIndex
        while cursor < descriptor.endIndex {
            let prefix = descriptor[cursor]
            if prefix == 0xFE {
                guard cursor + 1 < descriptor.endIndex else { break }
                cursor += 3 + Int(descriptor[cursor + 1])
                continue
            }
            let length = prefix & 0x03 == 3 ? 4 : Int(prefix & 0x03)
            guard cursor + length < descriptor.endIndex else { break }
            let data = (0..<length).reduce(UInt32(0)) { $0 | UInt32(descriptor[cursor + 1 + $1]) << (8 * $1) }
            let type = (prefix >> 2) & 0x03
            let tag = prefix >> 4
            switch (type, tag) {
            case (1, 0x0): currentPage = data
            case (1, 0x8): if insideTarget { return UInt8(truncatingIfNeeded: data) }
            case (2, 0x0): localUsages.append(length == 4 ? data & 0xFFFF : data)
            case (0, 0xA):
                if nesting == 0 { insideTarget = currentPage == UInt32(page) && localUsages.first == UInt32(wanted) }
                nesting += 1
            case (0, 0xC):
                nesting = max(0, nesting - 1)
                if nesting == 0 { insideTarget = false }
            default: break
            }
            if type == 0 { localUsages = [] }
            cursor += 1 + length
        }
        return 0
    }

    static let disguisedVendor: UInt16 = 0x046D
    static let disguiseUsagePage = 0xFF00
    static let disguisedIdentities: [Int: (vendor: UInt16, product: UInt16)] = [
        1: (0x0853, 0x0100), 2: (0x04FE, 0x0202), 3: (0x04FE, 0x0021), 16: (0x0853, 0x0138),
    ]
}

public struct HIDDeviceInfo: Sendable, Hashable, Identifiable {
    public let id: UInt64
    public let manufacturer: String
    public let product: String
    public let serialNumber: String
    public let vendorId: UInt16
    public let productId: UInt16
    public let usagePage: UInt16
    public let usage: UInt16
    public let releaseNumber: UInt16
    public let isBluetooth: Bool

    public init(id: UInt64, manufacturer: String, product: String, serialNumber: String,
                vendorId: UInt16, productId: UInt16, usagePage: UInt16, usage: UInt16, releaseNumber: UInt16,
                isBluetooth: Bool = false) {
        self.id = id
        self.manufacturer = manufacturer
        self.product = product
        self.serialNumber = serialNumber
        self.vendorId = vendorId
        self.productId = productId
        self.usagePage = usagePage
        self.usage = usage
        self.releaseNumber = releaseNumber
        self.isBluetooth = isBluetooth
    }

    init?(_ device: IOHIDDevice, usagePage: UInt16, usage: UInt16) {
        var entry: UInt64 = 0
        guard IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &entry) == KERN_SUCCESS else { return nil }
        func property<T>(_ key: String) -> T? { IOHIDDeviceGetProperty(device, key as CFString) as? T }
        func word(_ key: String) -> UInt16 { UInt16(truncatingIfNeeded: (property(key) as NSNumber?)?.intValue ?? 0) }
        var vendor = word(kIOHIDVendorIDKey)
        var product = word(kIOHIDProductIDKey)
        if vendor == RawHID.disguisedVendor, let pairs: [[String: Any]] = property(kIOHIDDeviceUsagePairsKey) {
            for pair in pairs where (pair[kIOHIDDeviceUsagePageKey] as? NSNumber)?.intValue == RawHID.disguiseUsagePage {
                if let code = (pair[kIOHIDDeviceUsageKey] as? NSNumber)?.intValue, let real = RawHID.disguisedIdentities[code] {
                    vendor = real.vendor
                    product = real.product
                }
            }
        }
        self.init(id: entry, manufacturer: property(kIOHIDManufacturerKey) ?? "", product: property(kIOHIDProductKey) ?? "",
                  serialNumber: property(kIOHIDSerialNumberKey) ?? "", vendorId: vendor, productId: product,
                  usagePage: usagePage == 0 ? word(kIOHIDPrimaryUsagePageKey) : usagePage,
                  usage: usage == 0 ? word(kIOHIDPrimaryUsageKey) : usage, releaseNumber: word(kIOHIDVersionNumberKey),
                  isBluetooth: (property(kIOHIDTransportKey) as String?)?.localizedCaseInsensitiveContains("bluetooth") ?? false)
    }
}

public enum HIDEnumerator {
    static func criteria(usagePage: UInt16, usage: UInt16) -> CFDictionary? {
        var dictionary: [String: Int] = [:]
        if usagePage != 0 { dictionary[kIOHIDDeviceUsagePageKey] = Int(usagePage) }
        if usage != 0 { dictionary[kIOHIDDeviceUsageKey] = Int(usage) }
        return dictionary.isEmpty ? nil : dictionary as CFDictionary
    }

    public static func devices(usagePage: UInt16 = RawHID.usagePage, usage: UInt16 = RawHID.usage) -> [HIDDeviceInfo] {
        let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, criteria(usagePage: usagePage, usage: usage))
        let found = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
        return found.compactMap { HIDDeviceInfo($0, usagePage: usagePage, usage: usage) }.sorted { $0.id < $1.id }
    }
}

public final class HIDDeviceMonitor: @unchecked Sendable {
    private let queue = DispatchQueue(label: "viaduct.hid.watch")
    private let manager: IOHIDManager
    private let usagePage: UInt16
    private let usage: UInt16
    private var present: [UInt64: HIDDeviceInfo] = [:]
    private var listeners: [UUID: AsyncStream<[HIDDeviceInfo]>.Continuation] = [:]

    public init(usagePage: UInt16 = RawHID.usagePage, usage: UInt16 = RawHID.usage) {
        self.usagePage = usagePage
        self.usage = usage
        manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
        IOHIDManagerSetDeviceMatching(manager, HIDEnumerator.criteria(usagePage: usagePage, usage: usage))
        let me = Unmanaged.passUnretained(self).toOpaque()
        IOHIDManagerRegisterDeviceMatchingCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<HIDDeviceMonitor>.fromOpaque(context).takeUnretainedValue().arrived(device)
        }, me)
        IOHIDManagerRegisterDeviceRemovalCallback(manager, { context, _, _, device in
            guard let context else { return }
            Unmanaged<HIDDeviceMonitor>.fromOpaque(context).takeUnretainedValue().departed(device)
        }, me)
        IOHIDManagerSetDispatchQueue(manager, queue)
        IOHIDManagerActivate(manager)
    }

    deinit { IOHIDManagerCancel(manager) }

    public var updates: AsyncStream<[HIDDeviceInfo]> {
        AsyncStream { continuation in
            let token = UUID()
            queue.async {
                self.listeners[token] = continuation
                continuation.yield(self.current)
            }
            continuation.onTermination = { [weak self] _ in
                guard let monitor = self else { return }
                monitor.queue.async { monitor.listeners[token] = nil }
            }
        }
    }

    private var current: [HIDDeviceInfo] { present.values.sorted { $0.id < $1.id } }

    private func arrived(_ device: IOHIDDevice) {
        guard let info = HIDDeviceInfo(device, usagePage: usagePage, usage: usage) else { return }
        present[info.id] = info
        broadcast()
    }

    private func departed(_ device: IOHIDDevice) {
        var entry: UInt64 = 0
        if IORegistryEntryGetRegistryEntryID(IOHIDDeviceGetService(device), &entry) == KERN_SUCCESS {
            present[entry] = nil
        } else {
            let still = Set(HIDEnumerator.devices(usagePage: usagePage, usage: usage).map(\.id))
            present = present.filter { still.contains($0.key) }
        }
        broadcast()
    }

    private func broadcast() {
        let list = current
        listeners.values.forEach { $0.yield(list) }
    }
}

public final class HIDDeviceChannel: DeviceChannel, @unchecked Sendable {
    public let info: HIDDeviceInfo
    public let timeout: Duration

    private let device: IOHIDDevice
    private let reportID: UInt8
    private let queue: DispatchQueue
    private let inbox: UnsafeMutablePointer<UInt8>
    private static let inboxSize = 64

    private var open = true
    private var backlog: [Job] = []
    private var active: Job?
    private var activeSerial = 0
    private var deadline: DispatchWorkItem?
    private var draining = false
    private static let lateReplyGrace = 250

    private struct Job {
        let serial: Int
        let payload: [UInt8]
        let accepts: ReplyCheck?
        let wantsReply: Bool
        let resume: CheckedContinuation<[UInt8], Error>
    }

    public static func open(_ info: HIDDeviceInfo, timeout: Duration = RawHID.defaultTimeout) throws -> HIDDeviceChannel {
        guard let criteria = IORegistryEntryIDMatching(info.id) else { throw HIDTransportError("The keyboard can’t be found.") }
        let service = IOServiceGetMatchingService(kIOMainPortDefault, criteria)
        guard service != IO_OBJECT_NULL else { throw HIDTransportError("\(info.product) is no longer connected.") }
        defer { IOObjectRelease(service) }
        guard let device = IOHIDDeviceCreate(kCFAllocatorDefault, service) else {
            throw HIDTransportError("\(info.product) can’t be opened.")
        }
        let status = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
        if status == kIOReturnNotPermitted {
            _ = IOHIDRequestAccess(kIOHIDRequestTypeListenEvent)
            throw HIDTransportError("Viaduct needs Input Monitoring access to use \(info.product). Turn it on in System Settings › Privacy & Security › Input Monitoring, then reopen Viaduct.")
        }
        guard status == kIOReturnSuccess else {
            throw HIDTransportError("\(info.product) can’t be opened. It may be in use by another app.")
        }
        let descriptor = (IOHIDDeviceGetProperty(device, kIOHIDReportDescriptorKey as CFString) as? Data).map { [UInt8]($0) } ?? []
        return HIDDeviceChannel(info: info, device: device, timeout: timeout, reportID: RawHID.reportID(descriptor: descriptor))
    }

    private init(info: HIDDeviceInfo, device: IOHIDDevice, timeout: Duration, reportID: UInt8) {
        self.info = info
        self.device = device
        self.timeout = timeout
        self.reportID = reportID
        queue = DispatchQueue(label: "viaduct.hid.channel.\(info.id)")
        inbox = .allocate(capacity: Self.inboxSize)
        let me = Unmanaged.passRetained(self).toOpaque()
        IOHIDDeviceRegisterInputReportCallback(device, inbox, Self.inboxSize, { context, status, _, _, id, report, length in
            guard let context, status == kIOReturnSuccess else { return }
            let channel = Unmanaged<HIDDeviceChannel>.fromOpaque(context).takeUnretainedValue()
            guard UInt32(id) == UInt32(channel.reportID) else { return }
            var bytes = [UInt8](UnsafeBufferPointer(start: report, count: length))
            if channel.reportID != 0, bytes.first == channel.reportID { bytes.removeFirst() }
            channel.incoming(bytes)
        }, me)
        IOHIDDeviceRegisterRemovalCallback(device, { context, _, _ in
            guard let context else { return }
            Unmanaged<HIDDeviceChannel>.fromOpaque(context).takeUnretainedValue().vanished()
        }, me)
        IOHIDDeviceSetDispatchQueue(device, queue)
        let handle = device
        IOHIDDeviceSetCancelHandler(device) {
            IOHIDDeviceClose(handle, IOOptionBits(kIOHIDOptionsTypeNone))
            Unmanaged<HIDDeviceChannel>.fromOpaque(me).release()
        }
        IOHIDDeviceActivate(device)
    }

    deinit { inbox.deallocate() }

    public func close() {
        queue.async { self.shutDown("The keyboard isn’t open.") }
    }

    public func request(_ payload: [UInt8], isReply: ReplyCheck?) async throws -> [UInt8] {
        try await submit(payload, accepts: isReply, wantsReply: true)
    }

    public func send(_ payload: [UInt8]) async throws {
        _ = try await submit(payload, accepts: nil, wantsReply: false)
    }

    private func submit(_ payload: [UInt8], accepts: ReplyCheck?, wantsReply: Bool) async throws -> [UInt8] {
        try await withCheckedThrowingContinuation { resume in
            queue.async {
                guard self.open else {
                    resume.resume(throwing: HIDTransportError("The keyboard isn’t open."))
                    return
                }
                self.activeSerial += 1
                self.backlog.append(Job(serial: self.activeSerial, payload: payload, accepts: accepts, wantsReply: wantsReply, resume: resume))
                self.advance()
            }
        }
    }

    private func advance() {
        guard active == nil, !draining, !backlog.isEmpty else { return }
        let job = backlog.removeFirst()
        active = job
        if job.wantsReply {
            let timer = DispatchWorkItem { [weak self] in self?.expire(job.serial) }
            deadline = timer
            queue.asyncAfter(deadline: .now() + .milliseconds(Int(timeout.components.seconds * 1000 + timeout.components.attoseconds / 1_000_000_000_000_000)), execute: timer)
        }
        var frame = job.payload
        if reportID != 0 { frame.insert(reportID, at: 0) }
        let status = frame.withUnsafeBufferPointer {
            IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, CFIndex(reportID), $0.baseAddress!, $0.count)
        }
        if status != kIOReturnSuccess {
            complete(job.serial, .failure(HIDTransportError("Sending to the keyboard failed.")))
        } else if !job.wantsReply {
            complete(job.serial, .success([]))
        }
    }

    private func incoming(_ report: [UInt8]) {
        guard !draining, let job = active, job.wantsReply, job.accepts?(report) ?? true else { return }
        complete(job.serial, .success(report))
    }

    private func expire(_ serial: Int) {
        guard active?.serial == serial else { return }
        draining = true
        complete(serial, .failure(HIDTransportError("The keyboard didn’t respond in time.")))
        queue.asyncAfter(deadline: .now() + .milliseconds(Self.lateReplyGrace)) { [weak self] in
            guard let self else { return }
            draining = false
            advance()
        }
    }

    private func complete(_ serial: Int, _ outcome: Result<[UInt8], Error>) {
        guard let job = active, job.serial == serial else { return }
        active = nil
        deadline?.cancel()
        deadline = nil
        job.resume.resume(with: outcome)
        advance()
    }

    private func vanished() {
        shutDown("The keyboard was disconnected.")
    }

    private func shutDown(_ reason: String) {
        guard open else { return }
        open = false
        let waiting = (active.map { [$0] } ?? []) + backlog
        active = nil
        backlog = []
        deadline?.cancel()
        waiting.forEach { $0.resume.resume(throwing: HIDTransportError(reason)) }
        IOHIDDeviceCancel(device)
    }
}
