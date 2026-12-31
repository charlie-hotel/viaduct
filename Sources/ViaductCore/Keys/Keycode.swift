public struct Mods: OptionSet, Sendable, Hashable {
    public let rawValue: UInt8
    public init(rawValue: UInt8) { self.rawValue = rawValue }

    public static let leftCtrl = Mods(rawValue: 0x01)
    public static let leftShift = Mods(rawValue: 0x02)
    public static let leftAlt = Mods(rawValue: 0x04)
    public static let leftGui = Mods(rawValue: 0x08)
    public static let rightCtrl = Mods(rawValue: 0x10)
    public static let rightShift = Mods(rawValue: 0x20)
    public static let rightAlt = Mods(rawValue: 0x40)
    public static let rightGui = Mods(rawValue: 0x80)

    public enum Side: Sendable {
        case either, left, right, mixed
    }

    public var kinds: UInt8 { (rawValue & 0x0F) | (rawValue >> 4) }

    public var side: Side {
        switch (rawValue & 0x0F != 0, rawValue & 0xF0 != 0) {
        case (false, false): .either
        case (true, false): .left
        case (false, true): .right
        case (true, true): .mixed
        }
    }

    static let order: [(Mods, String)] = [
        (.leftCtrl, "LCTL"), (.leftShift, "LSFT"), (.leftAlt, "LALT"), (.leftGui, "LGUI"),
        (.rightCtrl, "RCTL"), (.rightShift, "RSFT"), (.rightAlt, "RALT"), (.rightGui, "RGUI"),
    ]

    var present: [String] { Self.order.filter { contains($0.0) }.map(\.1) }

    var maskList: String { present.map { "MOD_" + $0 }.joined(separator: "|") }

    func nested(_ key: String) -> String {
        present.reversed().reduce(key) { inner, name in "\(name)(\(inner))" }
    }

    init?(packed: UInt16) {
        let bits = UInt8(truncatingIfNeeded: packed & 0x0F)
        guard bits != 0 else { return nil }
        self.init(rawValue: packed & 0x10 != 0 ? bits << 4 : bits)
    }

    var packed: UInt16? {
        switch side {
        case .left: UInt16(rawValue)
        case .right: 0x10 | UInt16(rawValue >> 4)
        case .either, .mixed: nil
        }
    }
}

public enum LayerOp: Sendable, Hashable {
    case momentary, toggle, to, `default`, persistentDefault, oneShot, tapToggle

    var name: String {
        switch self {
        case .momentary: "MO"
        case .toggle: "TG"
        case .to: "TO"
        case .default: "DF"
        case .persistentDefault: "PDF"
        case .oneShot: "OSL"
        case .tapToggle: "TT"
        }
    }
}

public enum Keycode: Sendable, Hashable {
    case named(String)
    case modified(Mods, key: String)
    case modTap(Mods, key: String)
    case layerTap(layer: UInt8, key: String)
    case layer(LayerOp, UInt8)
    case layerMod(layer: UInt8, Mods)
    case oneShotMod(Mods)
    case swapHandsTap(key: String)
    case tapDance(UInt8)
    case macro(UInt8)
    case unknown(UInt16)

    public static let no = Keycode.named("KC_NO")
    public static let transparent = Keycode.named("KC_TRNS")

    public var name: String {
        switch self {
        case .named(let name): name
        case .modified(let mods, let key): mods.nested(key)
        case .modTap(let mods, let key): "MT(\(mods.maskList),\(key))"
        case .layerTap(let layer, let key): "LT(\(layer),\(key))"
        case .layer(let op, let layer): "\(op.name)(\(layer))"
        case .layerMod(let layer, let mods): "LM(\(layer),\(mods.maskList))"
        case .oneShotMod(let mods): "OSM(\(mods.maskList))"
        case .swapHandsTap(let key): "SH_T(\(key))"
        case .tapDance(let index): "TD(\(index))"
        case .macro(let index): "MC_\(index)"
        case .unknown(let raw): hexWord(raw)
        }
    }

    public func isNamed(_ name: String) -> Bool {
        if case .named(let own) = self { return own == name }
        return false
    }

    public var isNothing: Bool { isNamed("KC_NO") }
}

extension Keycode: CustomStringConvertible {
    public var description: String { name }
}
