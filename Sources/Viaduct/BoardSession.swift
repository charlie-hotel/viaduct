import Foundation
import Observation
import ViaductCore

enum KeyTarget: Hashable {
    case matrix(row: UInt8, column: UInt8)
    case knob(index: Int, clockwise: Bool)
}

struct PendingApply: Identifiable {
    let id = UUID()
    let fileName: String
    let board: BoardContents
    let file: SavedLayout
    let changes: LayoutChanges
}

@MainActor
@Observable
final class BoardSession: Identifiable {
    enum State {
        case loading
        case needsDefinition
        case ready
        case failed(String)
    }

    let info: HIDDeviceInfo
    nonisolated var id: UInt64 { info.id }
    var identity: DeviceIdentity { DeviceIdentity(info) }

    private(set) var state: State = .loading
    var keyboard: Keyboard?
    private(set) var load: BoardLoad?
    private(set) var placedKeys: [DefinitionKey] = []
    var layer: UInt8 = 0
    var selectedKey: Int?
    var keySelections = 0
    var knobClockwise = true
    var busy = 0
    var status: String?
    var unlockCountdown: UInt8?
    let features = FeatureState()
    var pendingApply: PendingApply?

    @ObservationIgnored weak var app: AppModel?
    @ObservationIgnored private var channel: HIDDeviceChannel?
    @ObservationIgnored var protocolHandle: VialProtocol?
    @ObservationIgnored private var loadTask: Task<Void, Never>?
    @ObservationIgnored private var unlockTask: Task<Void, Never>?

    init(info: HIDDeviceInfo, app: AppModel) {
        self.info = info
        self.app = app
    }

    init(info: HIDDeviceInfo, keyboard: Keyboard) {
        self.info = info
        state = .ready
        adopt(keyboard)
    }

    var title: String {
        if let name = keyboard?.name, !name.isEmpty { return name }
        return info.product.isEmpty ? "Keyboard" : info.product
    }

    var subtitle: String {
        guard let keyboard else { return info.manufacturer }
        return keyboard.report.isVial ? "Vial" : "VIA"
    }

    var isBluetooth: Bool { info.isBluetooth }

    var isWaitingForDefinition: Bool {
        if case .needsDefinition = state { return true }
        return false
    }

    var isLocked: Bool { load?.lock.map { !$0.unlocked } ?? false }

    var layerCount: UInt8 { keyboard?.keymap.layers ?? 0 }

    func close() {
        loadTask?.cancel()
        unlockTask?.cancel()
        channel?.close()
        channel = nil
        protocolHandle = nil
    }

    private func connection() throws -> VialProtocol {
        if let protocolHandle { return protocolHandle }
        let channel = try HIDDeviceChannel.open(info)
        self.channel = channel
        let handle = VialProtocol(channel: channel)
        protocolHandle = handle
        return handle
    }

    func start(chosen: DefinitionRef? = nil, keepStatus: Bool = false) {
        loadTask?.cancel()
        state = .loading
        features.reset()
        if !keepStatus { status = nil }
        let identity = identity
        loadTask = Task {
            await app?.bundlesReady()
            if Task.isCancelled { return }
            let sources = app?.definitionSources(for: identity) ?? BoardLoader.DefinitionSources()
            let remembered = chosen ?? app?.chosenDefinition(for: identity)
            do {
                let handle = try connection()
                let result = try await BoardLoader.load(handle, identity: identity, sources: sources, chosen: remembered)
                if Task.isCancelled { return }
                load = result
                if let keyboard = result.keyboard {
                    if let chosen, !result.isVial { app?.remember(chosen, for: identity) }
                    adopt(keyboard)
                    state = .ready
                } else {
                    keyboard = nil
                    placedKeys = []
                    state = .needsDefinition
                }
            } catch {
                if Task.isCancelled { return }
                state = .failed("\(error)")
            }
        }
    }

    private func adopt(_ keyboard: Keyboard) {
        self.keyboard = keyboard
        placedKeys = Layout.placeKeys(keyboard.definition, selection: keyboard.layoutSelection)
        if layer >= keyboard.keymap.layers { layer = 0 }
        if let selectedKey, selectedKey >= placedKeys.count { self.selectedKey = nil }
    }

    func target(of key: DefinitionKey) -> KeyTarget? {
        if key.encoderIndex >= 0 && !key.encoderPush {
            let clockwise = key.encoderDirection >= 0 ? key.encoderDirection == 1 : knobClockwise
            return .knob(index: key.encoderIndex, clockwise: clockwise)
        }
        guard key.isSwitch else { return nil }
        return .matrix(row: key.row, column: key.column)
    }

    var selectedTarget: KeyTarget? {
        guard let selectedKey, selectedKey < placedKeys.count else { return nil }
        return target(of: placedKeys[selectedKey])
    }

    func keycode(_ target: KeyTarget, layer: UInt8? = nil) -> Keycode? {
        guard let keyboard else { return nil }
        let layer = layer ?? self.layer
        switch target {
        case .matrix(let row, let column):
            guard keyboard.keymap.contains(layer: layer, row: row, column: column) else { return nil }
            return keyboard.keymap[layer, row, column]
        case .knob(let index, let clockwise):
            return keyboard.turn(knob: index, clockwise: clockwise, layer: layer)
        }
    }

    func keyName(row: UInt8, column: UInt8) -> String {
        guard let keyboard, keyboard.keymap.contains(layer: 0, row: row, column: column) else { return "Key" }
        let keycode = keyboard.keymap[0, row, column]
        if keycode.isNothing { return "Unassigned Key" }
        return KeyLegend.title(keycode, version: keyboard.keycodeVersion) + " Key"
    }

    func canStore(_ keycode: Keycode) -> Bool {
        guard let keyboard else { return false }
        return Qmk.encode(keycode, version: keyboard.keycodeVersion) != nil
    }

    func assign(_ keycode: Keycode, to target: KeyTarget? = nil, layer: UInt8? = nil, undo: UndoManager?) {
        guard let target = target ?? selectedTarget, let keyboard, let handle = protocolHandle else { return }
        let layer = layer ?? self.layer
        guard let previous = self.keycode(target, layer: layer), previous != keycode else { return }
        guard canStore(keycode) else {
            status = "\(keycode.name) can’t be stored by this keyboard’s firmware."
            return
        }
        undo?.registerUndo(withTarget: self) { session in
            MainActor.assumeIsolated { session.assign(previous, to: target, layer: layer, undo: undo) }
        }
        undo?.setActionName("Set Key")
        busy += 1
        Task {
            defer { busy -= 1 }
            do {
                let stored: Keycode
                switch target {
                case .matrix(let row, let column):
                    stored = try await KeymapCodec.write(keycode, layer: layer, row: row, column: column,
                                                         version: keyboard.keycodeVersion, on: handle)
                    self.keyboard?.keymap[layer, row, column] = stored
                case .knob(let index, let clockwise):
                    stored = try await EncoderMap.write(keycode, layer: layer, knob: UInt8(index), clockwise: clockwise,
                                                        isVial: keyboard.report.isVial, version: keyboard.keycodeVersion,
                                                        on: handle)
                    if Int(layer) < self.keyboard?.encoderMap.count ?? 0, index < self.keyboard?.encoderMap[Int(layer)].count ?? 0 {
                        if clockwise {
                            self.keyboard?.encoderMap[Int(layer)][index].clockwise = stored
                        } else {
                            self.keyboard?.encoderMap[Int(layer)][index].counterClockwise = stored
                        }
                    }
                }
                status = stored == keycode ? nil : "The keyboard stored \(stored.name) instead of \(keycode.name)."
            } catch {
                status = "The key could not be written: \(error)"
            }
        }
    }

    var layoutGroups: [LayoutOptionGroup] {
        LayoutOptionGroup.parse(keyboard?.definition.layoutLabels ?? [])
    }

    func setLayoutOption(group: Int, choice: UInt8) {
        guard var keyboard, let handle = protocolHandle, group < keyboard.layoutSelection.count else { return }
        var selection = keyboard.layoutSelection
        selection[group] = choice
        let value = LayoutOptionGroup.encode(selection, groups: layoutGroups)
        busy += 1
        Task {
            defer { busy -= 1 }
            do {
                try await handle.setKeyboardValue(.layoutOptions, value)
                let stored = try await handle.keyboardValue(.layoutOptions)
                keyboard.layoutOptions = stored
                keyboard.layoutSelection = LayoutOptionGroup.decode(stored, groups: layoutGroups)
                adopt(keyboard)
            } catch {
                keyboard.layoutSelection = selection
                adopt(keyboard)
                status = "The layout option was shown but not stored: \(error)"
            }
        }
    }

    func unlock() {
        guard let handle = protocolHandle, isLocked, unlockTask == nil else { return }
        unlockCountdown = Vial.unlockSteps
        unlockTask = Task {
            defer { unlockTask = nil }
            do {
                let outcome = try await Vial.unlock(handle) { countdown in
                    Task { @MainActor in
                        if self.unlockTask?.isCancelled == false { self.unlockCountdown = countdown }
                    }
                }
                unlockCountdown = nil
                load?.lock = try await handle.unlockStatus()
                if outcome == .restartedLocked { status = "The keyboard restarted before it was unlocked." }
            } catch is CancellationError {
                unlockCountdown = nil
            } catch {
                unlockCountdown = nil
                status = "Unlock failed: \(error)"
            }
        }
    }

    func cancelUnlock() {
        unlockTask?.cancel()
        unlockCountdown = nil
    }

    func lock() {
        guard let handle = protocolHandle else { return }
        Task {
            do {
                try await handle.lock()
                load?.lock = try await handle.unlockStatus()
            } catch {
                status = "Keyboard could not be locked: \(error)"
            }
        }
    }

    func resetKeymap() {
        guard let handle = protocolHandle else { return }
        busy += 1
        Task {
            defer { busy -= 1 }
            do {
                try await handle.resetKeymap()
                start()
            } catch {
                status = "Keymap could not be reset: \(error)"
            }
        }
    }

    func savedLayout() async throws -> Data {
        guard let keyboard, let handle = protocolHandle else { throw InvalidArgumentError("No keyboard is loaded.") }
        busy += 1
        defer { busy -= 1 }
        let board = try await SavedLayoutTransfer.readBoard(handle, keyboard, vendorId: info.vendorId, productId: info.productId)
        return Data(Vial.writeSavedLayout(board.layout).utf8)
    }

    func prepareApply(_ url: URL) {
        guard let keyboard, let handle = protocolHandle else { return }
        busy += 1
        Task {
            defer { busy -= 1 }
            do {
                let access = url.startAccessingSecurityScopedResource()
                defer { if access { url.stopAccessingSecurityScopedResource() } }
                let file = try SavedLayoutTransfer.readFile(Array(try Data(contentsOf: url)), for: keyboard)
                let board = try await SavedLayoutTransfer.readBoard(handle, keyboard, vendorId: info.vendorId,
                                                                    productId: info.productId)
                let changes = SavedLayoutTransfer.compare(board, file, keyboard)
                pendingApply = PendingApply(fileName: url.lastPathComponent, board: board, file: file, changes: changes)
            } catch {
                status = "“\(url.lastPathComponent)” can’t be opened. \(error)"
            }
        }
    }

    func apply(_ pending: PendingApply) {
        guard let keyboard, let handle = protocolHandle else { return }
        pendingApply = nil
        busy += 1
        Task {
            defer { busy -= 1 }
            do {
                let progress = try await SavedLayoutTransfer.write(handle, keyboard, pending.board, pending.file, pending.changes)
                status = progress.notKept.isEmpty ? nil : "Some changes weren’t saved to the keyboard: " + progress.notKept.joined(separator: ", ") + "."
                start(keepStatus: true)
            } catch {
                status = "Layout was only partly written: \(error)"
                start(keepStatus: true)
            }
        }
    }
}
