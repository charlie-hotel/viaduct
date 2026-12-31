public struct TapDance: Sendable, Equatable {
    public enum Action: Int, Sendable, CaseIterable {
        case tap, hold, doubleTap, tapHold
    }

    public var actions: [Keycode?] = [nil, nil, nil, nil]
    public var tappingTerm: UInt16 = 200

    public init(actions: [Keycode?] = [nil, nil, nil, nil], tappingTerm: UInt16 = 200) {
        self.actions = (actions + [nil, nil, nil, nil]).prefix(4).map { $0 }
        self.tappingTerm = tappingTerm
    }

    public subscript(action: Action) -> Keycode? {
        get { actions[action.rawValue] }
        set { actions[action.rawValue] = newValue }
    }

    public var isEmpty: Bool { actions.allSatisfy { $0 == nil } }
}

public struct Combo: Sendable, Equatable {
    public var inputs: [Keycode?] = [nil, nil, nil, nil]
    public var output: Keycode?

    public init(inputs: [Keycode?] = [nil, nil, nil, nil], output: Keycode? = nil) {
        self.inputs = (inputs + [nil, nil, nil, nil]).prefix(4).map { $0 }
        self.output = output
    }

    public var isEmpty: Bool { output == nil && inputs.allSatisfy { $0 == nil } }

    public var matchedInputs: [Keycode] { inputs.compactMap { $0 } }

    public var hasGap: Bool {
        guard let lastFilled = inputs.lastIndex(where: { $0 != nil }) else { return false }
        return inputs[..<lastFilled].contains { $0 == nil }
    }

    public mutating func closeGaps() {
        let filled = matchedInputs.map { Optional($0) }
        inputs = filled + [Keycode?](repeating: nil, count: inputs.count - filled.count)
    }
}

public struct KeyOverride: Sendable, Equatable {
    public struct Options: OptionSet, Sendable, Hashable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let triggerDown = Options(rawValue: 0x01)
        public static let requiredModDown = Options(rawValue: 0x02)
        public static let negativeModUp = Options(rawValue: 0x04)
        public static let activations: Options = [.triggerDown, .requiredModDown, .negativeModUp]
        public static let oneMod = Options(rawValue: 0x08)
        public static let noReregister = Options(rawValue: 0x10)
        public static let noUnregisterOnOtherKey = Options(rawValue: 0x20)
        public static let enabled = Options(rawValue: 0x80)
    }

    public static let allLayers: UInt16 = 0xFFFF

    public var trigger: Keycode?
    public var replacement: Keycode?
    public var layers: UInt16 = 0
    public var held = Mods()
    public var notHeld = Mods()
    public var hidden = Mods()
    public var options = Options()

    public init(trigger: Keycode? = nil, replacement: Keycode? = nil, layers: UInt16 = 0, held: Mods = [],
                notHeld: Mods = [], hidden: Mods = [], options: Options = []) {
        self.trigger = trigger
        self.replacement = replacement
        self.layers = layers
        self.held = held
        self.notHeld = notHeld
        self.hidden = hidden
        self.options = options
    }

    public static func new() -> KeyOverride {
        KeyOverride(layers: allLayers, options: [.activations, .enabled])
    }

    public var isEmpty: Bool { trigger == nil && replacement == nil }

    public var isOn: Bool { options.contains(.enabled) }

    public var activations: Options { options.intersection(.activations) }
}

public struct AltRepeatKey: Sendable, Equatable {
    public struct Options: OptionSet, Sendable, Hashable {
        public let rawValue: UInt8
        public init(rawValue: UInt8) { self.rawValue = rawValue }

        public static let defaultToThis = Options(rawValue: 0x01)
        public static let bidirectional = Options(rawValue: 0x02)
        public static let ignoreHandedness = Options(rawValue: 0x04)
        public static let enabled = Options(rawValue: 0x08)
    }

    public var lastKey: Keycode?
    public var altKey: Keycode?
    public var allowed = Mods()
    public var options = Options()

    public init(lastKey: Keycode? = nil, altKey: Keycode? = nil, allowed: Mods = [], options: Options = []) {
        self.lastKey = lastKey
        self.altKey = altKey
        self.allowed = allowed
        self.options = options
    }

    public static func new() -> AltRepeatKey { AltRepeatKey(options: [.enabled]) }

    public var isEmpty: Bool { lastKey == nil && altKey == nil }

    public var isOn: Bool { options.contains(.enabled) }
}

extension Vial {
    static func key(_ raw: UInt16, _ version: Qmk.KeycodeVersion) -> Keycode? {
        raw == 0 ? nil : Qmk.decode(raw, version: version)
    }

    static func raw(_ keycode: Keycode?, _ version: Qmk.KeycodeVersion) -> UInt16? {
        guard let keycode else { return 0 }
        return Qmk.encode(keycode, version: version)
    }

    public static func decode(_ entry: TapDanceEntry, version: Qmk.KeycodeVersion) -> TapDance {
        TapDance(actions: [entry.onTap, entry.onHold, entry.onDoubleTap, entry.onTapHold].map { key($0, version) },
                 tappingTerm: entry.tappingTerm)
    }

    public static func encode(_ dance: TapDance, version: Qmk.KeycodeVersion) -> TapDanceEntry? {
        let codes = dance.actions.map { raw($0, version) }
        guard codes.allSatisfy({ $0 != nil }) else { return nil }
        let values = codes.map { $0 ?? 0 }
        return TapDanceEntry(onTap: values[0], onHold: values[1], onDoubleTap: values[2], onTapHold: values[3], tappingTerm: dance.tappingTerm)
    }

    public static func decode(_ entry: ComboEntry, version: Qmk.KeycodeVersion) -> Combo {
        Combo(inputs: entry.inputs.map { key($0, version) }, output: key(entry.output, version))
    }

    public static func encode(_ combo: Combo, version: Qmk.KeycodeVersion) -> ComboEntry? {
        let inputs = combo.inputs.map { raw($0, version) }
        guard inputs.allSatisfy({ $0 != nil }), let output = raw(combo.output, version) else { return nil }
        return ComboEntry(inputs: inputs.map { $0 ?? 0 }, output: output)
    }

    public static func decode(_ entry: KeyOverrideEntry, version: Qmk.KeycodeVersion) -> KeyOverride {
        KeyOverride(trigger: key(entry.trigger, version), replacement: key(entry.replacement, version), layers: entry.layers,
                    held: Mods(rawValue: entry.triggerMods), notHeld: Mods(rawValue: entry.negativeModMask),
                    hidden: Mods(rawValue: entry.suppressedMods), options: KeyOverride.Options(rawValue: entry.options))
    }

    public static func encode(_ keyOverride: KeyOverride, version: Qmk.KeycodeVersion) -> KeyOverrideEntry? {
        guard let trigger = raw(keyOverride.trigger, version), let replacement = raw(keyOverride.replacement, version) else { return nil }
        return KeyOverrideEntry(trigger: trigger, replacement: replacement, layers: keyOverride.layers,
                                triggerMods: keyOverride.held.rawValue, negativeModMask: keyOverride.notHeld.rawValue,
                                suppressedMods: keyOverride.hidden.rawValue, options: keyOverride.options.rawValue)
    }

    public static func decode(_ entry: AltRepeatKeyEntry, version: Qmk.KeycodeVersion) -> AltRepeatKey {
        AltRepeatKey(lastKey: key(entry.keycode, version), altKey: key(entry.altKeycode, version),
                     allowed: Mods(rawValue: entry.allowedMods), options: AltRepeatKey.Options(rawValue: entry.options))
    }

    public static func encode(_ altRepeatKey: AltRepeatKey, version: Qmk.KeycodeVersion) -> AltRepeatKeyEntry? {
        guard let last = raw(altRepeatKey.lastKey, version), let alternate = raw(altRepeatKey.altKey, version) else { return nil }
        return AltRepeatKeyEntry(keycode: last, altKeycode: alternate, allowedMods: altRepeatKey.allowed.rawValue,
                                 options: altRepeatKey.options.rawValue)
    }
}
