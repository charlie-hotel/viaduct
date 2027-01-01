import Foundation
import Observation
import ViaductCore

@MainActor
@Observable
final class StudioSession: Identifiable {
    enum State: Equatable {
        case connecting
        case notStudio
        case locked
        case loading
        case ready
        case failed(String)
    }

    let id: UInt64
    let kind: StudioTransportKind
    private(set) var deviceName: String
    private(set) var state = State.connecting
    private(set) var board: StudioBoard?
    var layerIndex = 0
    var selectedKey: Int? {
        didSet { if selectedKey != oldValue { editingParameter = nil } }
    }
    var keySelections = 0
    var editingParameter: Int?
    private(set) var busy = 0
    var status: String?

    @ObservationIgnored private let transport: any StudioTransport
    @ObservationIgnored private var client: StudioClient?
    @ObservationIgnored private var notificationTask: Task<Void, Never>?
    @ObservationIgnored private var serialNumber: [UInt8] = []

    init(id: UInt64, transport: any StudioTransport) {
        self.id = id
        self.transport = transport
        kind = transport.kind
        deviceName = transport.label
    }

    var title: String { board?.name.isEmpty == false ? board!.name : deviceName }
    var subtitle: String { "ZMK Studio" }
    var isBluetooth: Bool { kind == .bluetooth }
    var isVisible: Bool { state != .notStudio }

    var layer: StudioLayer? { board?.keymap.layers[safe: layerIndex] }
    var layout: StudioPhysicalLayout? { board.flatMap { $0.layouts[safe: $0.activeLayout] } }
    var keys: [DefinitionKey] { layout?.keys ?? [] }

    func binding(at position: Int) -> StudioBinding? { layer?.bindings[safe: position] }

    func start() {
        let previous = client
        notificationTask?.cancel()
        notificationTask = nil
        state = .connecting
        let client = StudioClient(transport: transport)
        self.client = client
        Task {
            var answered = false
            do {
                await previous?.close()
                try await client.connect()
                let info = try await client.deviceInfo()
                answered = true
                if !info.name.isEmpty { deviceName = info.name }
                serialNumber = Array(info.serialNumber)
                listen(client)
                if try await client.isUnlocked() {
                    await load()
                } else {
                    state = .locked
                }
            } catch {
                state = transport.kind == .usb && !answered && board == nil ? .notStudio : .failed("\(error)")
                await client.close()
            }
        }
    }

    func close() {
        notificationTask?.cancel()
        notificationTask = nil
        let client = client
        let transport = transport
        Task {
            await client?.close()
            transport.disconnect()
        }
        self.client = nil
    }

    private func listen(_ client: StudioClient) {
        notificationTask?.cancel()
        notificationTask = Task { [weak self] in
            for await notification in client.notifications {
                guard let self else { return }
                switch notification {
                case .lockState(let unlocked):
                    if unlocked, self.state == .locked {
                        await self.load()
                    } else if !unlocked {
                        self.state = .locked
                    }
                case .unsavedChanges(let unsaved):
                    self.board?.unsavedChanges = unsaved
                }
            }
            guard let self, self.client === client else { return }
            if self.state != .notStudio { self.state = .failed("The keyboard disconnected.") }
        }
    }

    func load() async {
        guard let client else { return }
        state = .loading
        do {
            let board = try await StudioBoardLoader.load(client, name: deviceName, serialNumber: serialNumber)
            self.board = board
            layerIndex = min(layerIndex, max(board.keymap.layers.count - 1, 0))
            if let selectedKey, selectedKey >= keys.count { self.selectedKey = nil }
            state = .ready
        } catch let error as StudioError where error.kind == .unlockRequired {
            state = .locked
        } catch {
            state = .failed("\(error)")
        }
    }

    private func perform(_ work: @escaping (StudioClient) async throws -> Void) {
        guard let client else { return }
        busy += 1
        Task {
            defer { busy -= 1 }
            do {
                try await work(client)
            } catch let error as StudioError where error.kind == .unlockRequired {
                state = .locked
            } catch {
                status = "\(error)"
            }
        }
    }

    func assign(_ binding: StudioBinding, at position: Int? = nil) {
        guard let position = position ?? selectedKey, let layer, position < layer.bindings.count else { return }
        let previous = layer.bindings[position]
        guard previous != binding else { return }
        let index = layerIndex
        board?.keymap.layers[index].bindings[position] = binding
        board?.unsavedChanges = true
        perform { client in
            do {
                try await client.setBinding(layerID: layer.id, position: position, binding: binding)
            } catch {
                await MainActor.run { self.board?.keymap.layers[safe: index]?.bindings[position] = previous }
                throw error
            }
        }
    }

    func pick(_ binding: StudioBinding) {
        guard let position = selectedKey, let current = self.binding(at: position) else { return }
        if let number = editingParameter, let board, let behavior = board.behavior(binding.behavior),
           behavior.name.lowercased() == "key press" {
            var next = current
            if number == 1 { next.param1 = binding.param1 } else { next.param2 = binding.param1 }
            assign(next, at: position)
            editingParameter = nil
            return
        }
        assign(binding, at: position)
        selectNextKey()
    }

    func setParameter(_ number: Int, _ value: UInt32, at position: Int) {
        guard let board, let current = binding(at: position), let behavior = board.behavior(current.behavior) else { return }
        var next = current
        if number == 1 {
            next.param1 = value
            let options = behavior.param2Options(param1: value, layerIDs: board.layerIDs)
            if !options.contains(where: { $0.accepts(next.param2, layerIDs: board.layerIDs) }) {
                next.param2 = Self.defaultValue(options, board)
            }
        } else {
            next.param2 = value
        }
        assign(next, at: position)
    }

    static func defaultValue(_ options: [StudioParameter], _ board: StudioBoard) -> UInt32 {
        guard let first = options.first(where: { $0.kind != .none }) ?? options.first else { return 0 }
        switch first.kind {
        case .none: return 0
        case .constant(let value): return value
        case .range(let low, _): return UInt32(bitPattern: low)
        case .layer: return board.layerIDs.first ?? 0
        case .hidUsage: return HIDUsage.make(page: HIDUsage.keyboardPage, id: 0x04)
        }
    }

    func keyName(_ position: Int) -> String {
        guard let board, let binding = board.keymap.layers.first?.bindings[safe: position] else { return "Key" }
        let lower = board.behavior(binding.behavior)?.name.lowercased()
        if lower == "none" || lower == "transparent" { return "Unassigned Key" }
        if let keycode = StudioKeycodes.keycode(for: binding, board: board) {
            return KeyLegend.title(keycode, version: StudioKeycodes.version) + " Key"
        }
        return board.behavior(binding.behavior)?.name ?? "Key"
    }

    func selectNextKey() {
        guard let current = selectedKey else { return }
        let ordered = keys.enumerated().map { (index: $0.offset, centre: KeyGeometry($0.element).centre) }
            .sorted { ($0.centre.y, $0.centre.x) < ($1.centre.y, $1.centre.x) }
        var rows: [[(index: Int, centre: CGPoint)]] = []
        for key in ordered {
            if let last = rows.last?.last, key.centre.y - last.centre.y < 0.5 {
                rows[rows.count - 1].append(key)
            } else {
                rows.append([key])
            }
        }
        let flat = rows.flatMap { $0.sorted { $0.centre.x < $1.centre.x } }
        guard let position = flat.firstIndex(where: { $0.index == current }) else { return }
        selectedKey = flat[(position + 1) % flat.count].index
    }

    func save() {
        perform { client in
            try await client.saveChanges()
            await MainActor.run { self.board?.unsavedChanges = false }
        }
    }

    func discard() {
        perform { client in
            try await client.discardChanges()
            let keymap = try await client.keymap()
            await MainActor.run {
                self.board?.keymap = StudioBoardLoader.keymap(keymap)
                self.board?.unsavedChanges = false
                self.clampLayer()
            }
        }
    }

    func lock() {
        perform { client in
            try await client.lock()
            await MainActor.run { self.state = .locked }
        }
    }

    func setLayout(_ index: Int) {
        guard let board, index != board.activeLayout, index >= 0, index < board.layouts.count else { return }
        perform { client in
            let keymap = try await client.setActivePhysicalLayout(UInt32(index))
            await MainActor.run {
                self.board?.activeLayout = index
                self.board?.keymap = StudioBoardLoader.keymap(keymap)
                self.board?.unsavedChanges = true
                self.selectedKey = nil
            }
        }
    }

    var canAddLayer: Bool {
        guard let board else { return false }
        return board.keymap.availableLayers > 0
    }

    func addLayer() {
        perform { client in
            let added = try await client.addLayer()
            await MainActor.run {
                guard var board = self.board else { return }
                let layer = StudioBoardLoader.layer(added.layer)
                let index = min(Int(added.index), board.keymap.layers.count)
                board.keymap.layers.insert(layer, at: index)
                board.keymap.availableLayers = board.keymap.availableLayers > 0 ? board.keymap.availableLayers - 1 : 0
                board.unsavedChanges = true
                self.board = board
                self.layerIndex = index
            }
        }
    }

    func removeLayer() {
        guard let board, board.keymap.layers.count > 1 else { return }
        let index = layerIndex
        perform { client in
            try await client.removeLayer(at: UInt32(index))
            await MainActor.run {
                self.board?.keymap.layers.remove(at: index)
                self.board?.keymap.availableLayers += 1
                self.board?.unsavedChanges = true
                self.clampLayer()
            }
        }
    }

    func moveLayer(by offset: Int) {
        guard let board else { return }
        let source = layerIndex, destination = layerIndex + offset
        guard destination >= 0, destination < board.keymap.layers.count else { return }
        perform { client in
            let keymap = try await client.moveLayer(from: UInt32(source), to: UInt32(destination))
            await MainActor.run {
                self.board?.keymap = StudioBoardLoader.keymap(keymap)
                self.board?.unsavedChanges = true
                self.layerIndex = destination
            }
        }
    }

    func renameLayer(_ name: String) {
        guard let layer else { return }
        let index = layerIndex
        let limit = Int(board?.keymap.maxLayerNameLength ?? 0)
        let trimmed = limit > 0 ? String(name.prefix(limit)) : name
        perform { client in
            try await client.renameLayer(id: layer.id, name: trimmed)
            await MainActor.run {
                self.board?.keymap.layers[safe: index]?.name = trimmed
                self.board?.unsavedChanges = true
            }
        }
    }

    func resetSettings() {
        perform { client in
            guard try await client.resetSettings() else { throw StudioError(.generic, "The keyboard couldn’t restore its stock settings.") }
            await self.load()
        }
    }

    func layerName(_ index: Int) -> String {
        guard let layer = board?.keymap.layers[safe: index] else { return "Layer \(index)" }
        return layer.name.isEmpty ? "Layer \(index)" : layer.name
    }

    func layerName(id: UInt32) -> String {
        guard let index = board?.keymap.layers.firstIndex(where: { $0.id == id }) else { return "Layer \(id)" }
        return layerName(index)
    }

    private func clampLayer() {
        let count = board?.keymap.layers.count ?? 0
        layerIndex = min(layerIndex, max(count - 1, 0))
    }
}
