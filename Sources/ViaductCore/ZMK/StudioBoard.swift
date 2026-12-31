import Foundation

public enum HIDUsage {
    public static let keyboardPage: UInt32 = 0x07
    public static let consumerPage: UInt32 = 0x0C

    public static func page(_ value: UInt32) -> UInt32 { (value >> 16) & 0xFF }
    public static func id(_ value: UInt32) -> UInt32 { value & 0xFFFF }
    public static func mods(_ value: UInt32) -> Mods { Mods(rawValue: UInt8(truncatingIfNeeded: value >> 24)) }

    public static func make(page: UInt32, id: UInt32, mods: Mods = []) -> UInt32 {
        UInt32(mods.rawValue) << 24 | (page & 0xFF) << 16 | (id & 0xFFFF)
    }

    public static let consumerNames: [(id: UInt32, name: String)] = [
        (0x30, "Power"), (0x32, "Sleep"), (0x40, "Menu"), (0x6F, "Brightness Up"), (0x70, "Brightness Down"),
        (0xB0, "Play"), (0xB1, "Pause"), (0xB2, "Record"), (0xB3, "Fast Forward"), (0xB4, "Rewind"),
        (0xB5, "Next Track"), (0xB6, "Previous Track"), (0xB7, "Stop"), (0xB8, "Eject"), (0xCD, "Play/Pause"),
        (0xE2, "Mute"), (0xE9, "Volume Up"), (0xEA, "Volume Down"), (0x183, "Media Player"), (0x18A, "Mail"),
        (0x192, "Calculator"), (0x194, "Files"), (0x196, "Browser"), (0x221, "Search"), (0x223, "Home"),
        (0x224, "Back"), (0x225, "Forward"), (0x226, "Stop Loading"), (0x227, "Refresh"), (0x22A, "Bookmarks"),
    ]

    public static func consumerName(_ id: UInt32) -> String? {
        consumerNames.first { $0.id == id }?.name
    }
}

public struct StudioParameter: Sendable, Equatable, Hashable {
    public enum Kind: Sendable, Equatable, Hashable {
        case none
        case constant(UInt32)
        case range(Int32, Int32)
        case hidUsage(keyboardMax: UInt32, consumerMax: UInt32)
        case layer
    }

    public var name: String
    public var kind: Kind

    public init(name: String, kind: Kind) {
        self.name = name
        self.kind = kind
    }

    init(_ description: Zmk_Behaviors_BehaviorParameterValueDescription) {
        name = description.name
        switch description.valueType {
        case .constant(let value): kind = .constant(value)
        case .range(let range): kind = .range(range.min, range.max)
        case .hidUsage(let usage): kind = .hidUsage(keyboardMax: usage.keyboardMax, consumerMax: usage.consumerMax)
        case .layerID: kind = .layer
        case .nil, nil: kind = .none
        }
    }

    public func accepts(_ value: UInt32, layerIDs: [UInt32]) -> Bool {
        switch kind {
        case .none: return value == 0
        case .constant(let constant): return value == constant
        case .range(let low, let high): return Int64(Int32(bitPattern: value)) >= Int64(low) && Int64(Int32(bitPattern: value)) <= Int64(high)
        case .hidUsage(let keyboardMax, let consumerMax):
            let page = HIDUsage.page(value), id = HIDUsage.id(value)
            if page == HIDUsage.keyboardPage { return keyboardMax == 0 || id <= keyboardMax }
            if page == HIDUsage.consumerPage { return consumerMax > 0 && id <= consumerMax }
            return false
        case .layer: return layerIDs.contains(value)
        }
    }
}

public struct StudioParameterSet: Sendable, Equatable {
    public var param1: [StudioParameter]
    public var param2: [StudioParameter]
}

public struct StudioBehavior: Sendable, Equatable, Identifiable {
    public var id: UInt32
    public var name: String
    public var sets: [StudioParameterSet]

    public init(id: UInt32, name: String, sets: [StudioParameterSet]) {
        self.id = id
        self.name = name
        self.sets = sets
    }

    init(_ details: Zmk_Behaviors_GetBehaviorDetailsResponse) {
        id = details.id
        name = details.displayName
        sets = details.metadata.map { set in
            StudioParameterSet(param1: set.param1.map(StudioParameter.init), param2: set.param2.map(StudioParameter.init))
        }
    }

    public var param1Options: [StudioParameter] {
        var seen = Set<StudioParameter>()
        return sets.flatMap(\.param1).filter { seen.insert($0).inserted }
    }

    public func param2Options(param1: UInt32, layerIDs: [UInt32]) -> [StudioParameter] {
        var seen = Set<StudioParameter>()
        return sets.filter { set in set.param1.isEmpty || set.param1.contains { $0.accepts(param1, layerIDs: layerIDs) } }
            .flatMap(\.param2).filter { seen.insert($0).inserted }
    }

    public var takesParameters: Bool {
        sets.contains { set in
            set.param1.contains { $0.kind != .none } || set.param2.contains { $0.kind != .none }
        }
    }
}

public struct StudioBinding: Sendable, Equatable, Hashable {
    public var behavior: Int32
    public var param1: UInt32
    public var param2: UInt32

    public init(behavior: Int32, param1: UInt32 = 0, param2: UInt32 = 0) {
        self.behavior = behavior
        self.param1 = param1
        self.param2 = param2
    }

    init(_ binding: Zmk_Keymap_BehaviorBinding) {
        behavior = binding.behaviorID
        param1 = binding.param1
        param2 = binding.param2
    }

    var message: Zmk_Keymap_BehaviorBinding {
        var binding = Zmk_Keymap_BehaviorBinding()
        binding.behaviorID = behavior
        binding.param1 = param1
        binding.param2 = param2
        return binding
    }
}

public struct StudioLayer: Sendable, Equatable, Identifiable {
    public var id: UInt32
    public var name: String
    public var bindings: [StudioBinding]

    init(_ layer: Zmk_Keymap_Layer) {
        id = layer.id
        name = layer.name
        bindings = layer.bindings.map(StudioBinding.init)
    }
}

public struct StudioKeymap: Sendable, Equatable {
    public var layers: [StudioLayer]
    public var availableLayers: UInt32
    public var maxLayerNameLength: UInt32

    init(_ keymap: Zmk_Keymap_Keymap) {
        layers = keymap.layers.map(StudioLayer.init)
        availableLayers = keymap.availableLayers
        maxLayerNameLength = keymap.maxLayerNameLength
    }
}

public struct StudioPhysicalLayout: Sendable, Equatable {
    public var name: String
    public var keys: [DefinitionKey]

    init(_ layout: Zmk_Keymap_PhysicalLayout) {
        name = layout.name
        keys = layout.keys.map(Self.key)
    }

    public init(name: String, keys: [DefinitionKey]) {
        self.name = name
        self.keys = keys
    }

    static func key(_ attributes: Zmk_Keymap_KeyPhysicalAttrs) -> DefinitionKey {
        var key = DefinitionKey()
        key.x = Double(attributes.x) / 100
        key.y = Double(attributes.y) / 100
        key.width = Double(attributes.width) / 100
        key.height = Double(attributes.height) / 100
        key.rotation = Double(attributes.r) / 100
        key.rotationX = Double(attributes.rx) / 100
        key.rotationY = Double(attributes.ry) / 100
        return key
    }
}

public struct StudioBoard: Sendable, Equatable {
    public var name: String
    public var serialNumber: [UInt8]
    public var behaviors: [StudioBehavior]
    public var keymap: StudioKeymap
    public var layouts: [StudioPhysicalLayout]
    public var activeLayout: Int
    public var unsavedChanges: Bool

    public func behavior(_ id: Int32) -> StudioBehavior? {
        behaviors.first { Int64($0.id) == Int64(id) }
    }

    public var layerIDs: [UInt32] { keymap.layers.map(\.id) }
}

public enum StudioBoardLoader {
    public static func load(_ client: StudioClient, name: String, serialNumber: [UInt8]) async throws -> StudioBoard {
        let layouts = try await client.physicalLayouts()
        let keymap = try await client.keymap()
        var behaviors: [StudioBehavior] = []
        for id in try await client.behaviorIDs() {
            behaviors.append(StudioBehavior(try await client.behaviorDetails(id)))
        }
        behaviors.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        let unsaved = (try? await client.hasUnsavedChanges()) ?? false
        return StudioBoard(name: name, serialNumber: serialNumber, behaviors: behaviors, keymap: StudioKeymap(keymap),
                           layouts: layouts.layouts.map(StudioPhysicalLayout.init),
                           activeLayout: Int(layouts.activeLayoutIndex), unsavedChanges: unsaved)
    }

    public static func keymap(_ keymap: Zmk_Keymap_Keymap) -> StudioKeymap { StudioKeymap(keymap) }

    public static func layer(_ layer: Zmk_Keymap_Layer) -> StudioLayer { StudioLayer(layer) }
}

extension StudioClient {
    public func setBinding(layerID: UInt32, position: Int, binding: StudioBinding) async throws {
        try await setBinding(layerID: layerID, position: Int32(position), binding: binding.message)
    }
}
