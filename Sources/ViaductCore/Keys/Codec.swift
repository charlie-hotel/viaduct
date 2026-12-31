extension Qmk {
    private static let layerSpans: [(String, LayerOp)] = [
        ("QK_TO", .to), ("QK_MOMENTARY", .momentary), ("QK_DEF_LAYER", .default), ("QK_TOGGLE_LAYER", .toggle),
        ("QK_ONE_SHOT_LAYER", .oneShot), ("QK_LAYER_TAP_TOGGLE", .tapToggle), ("QK_PERSISTENT_DEF_LAYER", .persistentDefault),
    ]

    private static let legacyOnPress: UInt16 = 0x10
    private static let swapHandsLastKey: UInt16 = 0xEF

    static func basicName(_ value: UInt16, _ version: KeycodeVersion) -> String? {
        guard value <= 0xFF else { return nil }
        return find(value, version: version)?.name
    }

    static func basicValue(_ name: String, _ version: KeycodeVersion) -> UInt16? {
        guard let value = find(name: name, version: version)?.value, value <= 0xFF else { return nil }
        return value
    }

    public static func decode(_ value: UInt16, version: KeycodeVersion) -> Keycode {
        let low = value & 0xFF
        if let macros = range("QK_MACRO", version), macros.holds(value), value - macros.first <= 0xFF {
            return .macro(UInt8(value - macros.first))
        }
        if let dances = range("QK_TAP_DANCE", version), dances.holds(value) {
            return .tapDance(UInt8(value - dances.first))
        }
        for (name, op) in layerSpans {
            guard let span = range(name, version), span.holds(value) else { continue }
            var layer = value - span.first
            if op == .to && version == .legacy {
                guard layer & 0xF0 == legacyOnPress else { return .unknown(value) }
                layer &= 0x0F
            }
            guard layer <= 0xFF else { break }
            return .layer(op, UInt8(layer))
        }
        if let span = range("QK_ONE_SHOT_MOD", version), span.holds(value) {
            if value - span.first <= 0x1F, let mods = Mods(packed: value - span.first) { return .oneShotMod(mods) }
            return .unknown(value)
        }
        if let span = range("QK_LAYER_MOD", version), span.holds(value) {
            let offset = value - span.first
            let layer = version.isLegacy ? (offset >> 4) & 0x0F : (offset >> 5) & 0x0F
            let packed = version.isLegacy ? offset & 0x0F : offset & 0x1F
            if let mods = Mods(packed: packed) { return .layerMod(layer: UInt8(layer), mods) }
            return .unknown(value)
        }
        if let span = range("QK_LAYER_TAP", version), span.holds(value) {
            if let key = basicName(low, version) { return .layerTap(layer: UInt8((value >> 8) & 0x0F), key: key) }
            return .unknown(value)
        }
        if let span = range("QK_MOD_TAP", version), span.holds(value) {
            if let key = basicName(low, version), let mods = Mods(packed: (value >> 8) & 0x1F) { return .modTap(mods, key: key) }
            return .unknown(value)
        }
        if let span = range("QK_MODS", version), span.holds(value) {
            if let key = basicName(low, version), let mods = Mods(packed: (value >> 8) & 0x1F) { return .modified(mods, key: key) }
            return .unknown(value)
        }
        if let entry = find(value, version: version) {
            return .named(entry.name)
        }
        if let span = range("QK_SWAP_HANDS", version), span.holds(value), low <= swapHandsLastKey, let key = basicName(low, version) {
            return .swapHandsTap(key: key)
        }
        return .unknown(value)
    }

    public static func encode(_ keycode: Keycode, version: KeycodeVersion) -> UInt16? {
        func base(_ name: String) -> KeycodeRange? { range(name, version) }
        switch keycode {
        case .named(let name):
            return find(name: name, version: version)?.value
        case .modified(let mods, let key):
            guard base("QK_MODS") != nil, let packed = mods.packed, let code = basicValue(key, version) else { return nil }
            return packed << 8 | code
        case .modTap(let mods, let key):
            guard let span = base("QK_MOD_TAP"), let packed = mods.packed, let code = basicValue(key, version) else { return nil }
            return span.first | packed << 8 | code
        case .layerTap(let layer, let key):
            guard let span = base("QK_LAYER_TAP"), layer <= 0x0F, let code = basicValue(key, version) else { return nil }
            return span.first | UInt16(layer) << 8 | code
        case .layer(let op, let layer):
            guard let name = layerSpans.first(where: { $0.1 == op })?.0, let span = base(name) else { return nil }
            if op == .to && version == .legacy {
                return layer <= 0x0F ? span.first | legacyOnPress | UInt16(layer) : nil
            }
            let value = span.first + UInt16(layer)
            return value <= span.last ? value : nil
        case .layerMod(let layer, let mods):
            guard let span = base("QK_LAYER_MOD"), layer <= 0x0F, let packed = mods.packed else { return nil }
            if version.isLegacy {
                return packed <= 0x0F ? span.first | UInt16(layer) << 4 | packed : nil
            }
            return span.first | UInt16(layer) << 5 | packed
        case .oneShotMod(let mods):
            guard let span = base("QK_ONE_SHOT_MOD"), let packed = mods.packed else { return nil }
            return span.first | packed
        case .swapHandsTap(let key):
            guard let span = base("QK_SWAP_HANDS"), let code = basicValue(key, version), code <= swapHandsLastKey else { return nil }
            let value = span.first | code
            return find(value, version: version) == nil ? value : nil
        case .tapDance(let index):
            guard let span = base("QK_TAP_DANCE") else { return nil }
            let value = span.first + UInt16(index)
            return value <= span.last ? value : nil
        case .macro(let index):
            guard let span = base("QK_MACRO") else { return nil }
            let value = span.first + UInt16(index)
            return value <= span.last ? value : nil
        case .unknown(let raw):
            return raw
        }
    }
}
