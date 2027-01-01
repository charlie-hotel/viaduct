@preconcurrency import CoreBluetooth
import Foundation

public struct BluetoothBoardInfo: Sendable, Hashable, Identifiable {
    public let id: UInt64
    public let identifier: UUID
    public let name: String
}

public final class StudioBluetoothCentral: NSObject, CBCentralManagerDelegate, @unchecked Sendable {
    public static let serviceUUID = CBUUID(string: "00000000-0196-6107-c967-c5cfb1c2482a")
    public static let characteristicUUID = CBUUID(string: "00000001-0196-6107-c967-c5cfb1c2482a")
    static let staleAfter: TimeInterval = 30

    public static var isPermitted: Bool {
        Bundle.main.object(forInfoDictionaryKey: "NSBluetoothAlwaysUsageDescription") != nil
    }

    let queue = DispatchQueue(label: "viaduct.bluetooth")
    private var manager: CBCentralManager?
    private var timer: DispatchSourceTimer?
    private var peripherals: [UUID: CBPeripheral] = [:]
    private var lastSeen: [UUID: Date] = [:]
    private var connected: Set<UUID> = []
    private var transports: [UUID: BluetoothStudioTransport] = [:]
    private var published: [BluetoothBoardInfo] = []
    private var continuations: [UUID: AsyncStream<[BluetoothBoardInfo]>.Continuation] = [:]

    public override init() {
        super.init()
    }

    public func start() {
        guard Self.isPermitted else { return }
        queue.async {
            guard self.manager == nil else { return }
            self.manager = CBCentralManager(delegate: self, queue: self.queue)
        }
    }

    public var updates: AsyncStream<[BluetoothBoardInfo]> {
        AsyncStream { continuation in
            let key = UUID()
            queue.async {
                self.continuations[key] = continuation
                continuation.yield(self.published)
            }
            continuation.onTermination = { [weak self] _ in
                guard let self else { return }
                self.queue.async { self.continuations[key] = nil }
            }
        }
    }

    public func transport(for board: BluetoothBoardInfo) -> BluetoothStudioTransport {
        queue.sync {
            if let existing = transports[board.identifier] { return existing }
            let transport = BluetoothStudioTransport(central: self, identifier: board.identifier, label: board.name)
            transports[board.identifier] = transport
            return transport
        }
    }

    public func centralManagerDidUpdateState(_ central: CBCentralManager) {
        switch central.state {
        case .poweredOn:
            central.scanForPeripherals(withServices: [Self.serviceUUID], options: nil)
            startTimer()
            refresh()
        case .unauthorized, .poweredOff, .unsupported:
            clear()
        default:
            break
        }
    }

    public func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                               advertisementData: [String: Any], rssi RSSI: NSNumber) {
        peripherals[peripheral.identifier] = peripheral
        lastSeen[peripheral.identifier] = Date()
        refresh()
    }

    public func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        connected.insert(peripheral.identifier)
        transports[peripheral.identifier]?.didConnect(peripheral)
    }

    public func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        connected.remove(peripheral.identifier)
        transports[peripheral.identifier]?.didFail(error)
    }

    public func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        connected.remove(peripheral.identifier)
        transports[peripheral.identifier]?.didDisconnect(error)
        refresh()
    }

    func connect(_ identifier: UUID) -> Bool {
        guard let manager, manager.state == .poweredOn else { return false }
        let peripheral = peripherals[identifier] ?? manager.retrievePeripherals(withIdentifiers: [identifier]).first
        guard let peripheral else { return false }
        peripherals[identifier] = peripheral
        manager.connect(peripheral, options: nil)
        return true
    }

    func cancel(_ identifier: UUID) {
        guard let manager, manager.state == .poweredOn, let peripheral = peripherals[identifier] else { return }
        manager.cancelPeripheralConnection(peripheral)
    }

    private func startTimer() {
        guard timer == nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + 3, repeating: 3)
        timer.setEventHandler { [weak self] in self?.refresh() }
        timer.resume()
        self.timer = timer
    }

    private func refresh() {
        guard let manager, manager.state == .poweredOn else { return }
        let now = Date()
        for peripheral in manager.retrieveConnectedPeripherals(withServices: [Self.serviceUUID]) {
            peripherals[peripheral.identifier] = peripheral
            lastSeen[peripheral.identifier] = now
        }
        let live = peripherals.filter { id, _ in
            connected.contains(id) || (lastSeen[id].map { now.timeIntervalSince($0) < Self.staleAfter } ?? false)
        }
        let list = live.map { id, peripheral in
            BluetoothBoardInfo(id: Self.registryStyleID(id), identifier: id, name: peripheral.name ?? "Bluetooth Keyboard")
        }.sorted { $0.id < $1.id }
        guard list != published else { return }
        published = list
        for continuation in continuations.values { continuation.yield(list) }
    }

    private func clear() {
        connected.removeAll()
        for transport in transports.values { transport.didDisconnect(nil) }
        guard !published.isEmpty else { return }
        published = []
        for continuation in continuations.values { continuation.yield([]) }
    }

    static func registryStyleID(_ uuid: UUID) -> UInt64 {
        var hash: UInt64 = 0xCBF2_9CE4_8422_2325
        withUnsafeBytes(of: uuid.uuid) { bytes in
            for byte in bytes {
                hash ^= UInt64(byte)
                hash = hash &* 0x0000_0100_0000_01B3
            }
        }
        return hash | (1 << 63)
    }
}

public final class BluetoothStudioTransport: NSObject, StudioTransport, CBPeripheralDelegate, @unchecked Sendable {
    public let kind = StudioTransportKind.bluetooth
    public let label: String
    private unowned let central: StudioBluetoothCentral
    private let identifier: UUID
    private var peripheral: CBPeripheral?
    private var characteristic: CBCharacteristic?
    private var opening: CheckedContinuation<AsyncStream<[UInt8]>, Error>?
    private var stream: AsyncStream<[UInt8]>.Continuation?
    private var pendingChunks: [[UInt8]] = []
    private var writing: CheckedContinuation<Void, Error>?
    private var awaitingWrite = false
    private var openTimer: DispatchWorkItem?
    static let openTimeout: TimeInterval = 15

    init(central: StudioBluetoothCentral, identifier: UUID, label: String) {
        self.central = central
        self.identifier = identifier
        self.label = label
    }

    public func open() async throws -> AsyncStream<[UInt8]> {
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<AsyncStream<[UInt8]>, Error>) in
            central.queue.async {
                self.finishStream()
                self.opening?.resume(throwing: ProtocolError("A newer connection attempt replaced this one."))
                self.opening = result
                self.startOpenTimer()
                if let peripheral = self.peripheral, peripheral.state == .connected {
                    self.didConnect(peripheral)
                } else if !self.central.connect(self.identifier) {
                    self.failOpening(ProtocolError("The Bluetooth keyboard isn’t available."))
                }
            }
        }
    }

    func didConnect(_ peripheral: CBPeripheral) {
        self.peripheral = peripheral
        peripheral.delegate = self
        if let service = peripheral.services?.first(where: { $0.uuid == StudioBluetoothCentral.serviceUUID }),
           let characteristic = service.characteristics?.first(where: { $0.uuid == StudioBluetoothCentral.characteristicUUID }) {
            subscribe(peripheral, characteristic)
        } else {
            peripheral.discoverServices([StudioBluetoothCentral.serviceUUID])
        }
    }

    func didFail(_ error: Error?) {
        failOpening(ProtocolError("The Bluetooth connection failed. \(error?.localizedDescription ?? "")"))
    }

    func didDisconnect(_ error: Error?) {
        failOpening(ProtocolError("The Bluetooth keyboard disconnected."))
        writing?.resume(throwing: ProtocolError("The Bluetooth keyboard disconnected."))
        writing = nil
        pendingChunks.removeAll()
        awaitingWrite = false
        characteristic = nil
        finishStream()
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        guard let service = peripheral.services?.first(where: { $0.uuid == StudioBluetoothCentral.serviceUUID }) else {
            failOpening(ProtocolError("The keyboard doesn’t offer ZMK Studio over Bluetooth."))
            return
        }
        peripheral.discoverCharacteristics([StudioBluetoothCentral.characteristicUUID], for: service)
    }

    public func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        guard let characteristic = service.characteristics?.first(where: { $0.uuid == StudioBluetoothCentral.characteristicUUID }) else {
            failOpening(ProtocolError("The keyboard doesn’t offer ZMK Studio over Bluetooth."))
            return
        }
        subscribe(peripheral, characteristic)
    }

    private func subscribe(_ peripheral: CBPeripheral, _ characteristic: CBCharacteristic) {
        self.characteristic = characteristic
        if characteristic.isNotifying {
            startStream()
        } else {
            peripheral.setNotifyValue(true, for: characteristic)
        }
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == StudioBluetoothCentral.characteristicUUID, let opening else { return }
        if let error {
            failOpening(ProtocolError("The keyboard refused the ZMK Studio connection. \(error.localizedDescription)"))
            return
        }
        guard characteristic.isNotifying else { return }
        let (stream, continuation) = AsyncStream<[UInt8]>.makeStream()
        self.stream = continuation
        self.opening = nil
        stopOpenTimer()
        opening.resume(returning: stream)
    }

    public func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        guard error == nil, characteristic.uuid == StudioBluetoothCentral.characteristicUUID, let value = characteristic.value else { return }
        stream?.yield(Array(value))
    }

    public func peripheralIsReady(toSendWriteWithoutResponse peripheral: CBPeripheral) {
        pump()
    }

    public func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        guard characteristic.uuid == StudioBluetoothCentral.characteristicUUID, awaitingWrite else { return }
        awaitingWrite = false
        if let error {
            pendingChunks.removeAll()
            writing?.resume(throwing: ProtocolError("Sending to the keyboard failed. \(error.localizedDescription)"))
            writing = nil
            return
        }
        pump()
    }

    public func write(_ bytes: [UInt8]) async throws {
        try await withCheckedThrowingContinuation { (result: CheckedContinuation<Void, Error>) in
            central.queue.async {
                guard let peripheral = self.peripheral, self.characteristic != nil, peripheral.state == .connected else {
                    result.resume(throwing: ProtocolError("The Bluetooth keyboard is disconnected."))
                    return
                }
                guard self.writing == nil else {
                    result.resume(throwing: ProtocolError("The keyboard is busy. Try again."))
                    return
                }
                let size = max(20, peripheral.maximumWriteValueLength(for: .withoutResponse))
                self.pendingChunks = stride(from: 0, to: bytes.count, by: size).map { Array(bytes[$0..<min($0 + size, bytes.count)]) }
                self.writing = result
                self.pump()
            }
        }
    }

    private func pump() {
        guard let peripheral, let characteristic, writing != nil, !awaitingWrite else { return }
        if characteristic.properties.contains(.writeWithoutResponse) {
            while !pendingChunks.isEmpty && peripheral.canSendWriteWithoutResponse {
                peripheral.writeValue(Data(pendingChunks.removeFirst()), for: characteristic, type: .withoutResponse)
            }
        } else if !pendingChunks.isEmpty {
            awaitingWrite = true
            peripheral.writeValue(Data(pendingChunks.removeFirst()), for: characteristic, type: .withResponse)
            return
        }
        if pendingChunks.isEmpty {
            writing?.resume()
            writing = nil
        }
    }

    public func close() {
        central.queue.async {
            self.failOpening(ProtocolError("The Bluetooth connection was closed."))
            self.writing?.resume(throwing: ProtocolError("The Bluetooth connection was closed."))
            self.writing = nil
            self.pendingChunks.removeAll()
            self.awaitingWrite = false
            self.finishStream()
        }
    }

    public func disconnect() {
        central.queue.async {
            self.central.cancel(self.identifier)
        }
    }

    private func startStream() {
        guard let opening else { return }
        let (stream, continuation) = AsyncStream<[UInt8]>.makeStream()
        self.stream = continuation
        self.opening = nil
        stopOpenTimer()
        opening.resume(returning: stream)
    }

    private func failOpening(_ error: Error) {
        stopOpenTimer()
        opening?.resume(throwing: error)
        opening = nil
    }

    private func startOpenTimer() {
        stopOpenTimer()
        let timer = DispatchWorkItem { [weak self] in
            guard let self, self.opening != nil else { return }
            self.failOpening(ProtocolError("The Bluetooth keyboard didn’t respond. Make sure it’s turned on and in range."))
            self.central.cancel(self.identifier)
        }
        openTimer = timer
        central.queue.asyncAfter(deadline: .now() + Self.openTimeout, execute: timer)
    }

    private func stopOpenTimer() {
        openTimer?.cancel()
        openTimer = nil
    }

    private func finishStream() {
        stream?.finish()
        stream = nil
    }
}
