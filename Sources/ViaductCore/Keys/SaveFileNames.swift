import Foundation

extension Via {
    public enum NameTable: Int, Sendable {
        case v9, v10, v11, v12

        public init(viaProtocol: UInt16) {
            switch viaProtocol {
            case ...9: self = .v9
            case 10: self = .v10
            case 11: self = .v11
            default: self = .v12
            }
        }

        public init(keycodeVersion: Qmk.KeycodeVersion) {
            switch keycodeVersion {
            case .legacy: self = .v9
            case .legacyVia10: self = .v10
            case ..<Qmk.KeycodeVersion.v0_0_8: self = .v11
            default: self = .v12
            }
        }

        var names: [String: UInt16] { Via.generatedNameTables[rawValue + 9] ?? [:] }

        var keycodeVersion: Qmk.KeycodeVersion {
            switch self {
            case .v9: .legacy
            case .v10: .legacyVia10
            case .v11: .v0_0_1
            case .v12: .v0_0_8
            }
        }
    }

    private static let modifierMasks: [String: UInt16] = [
        "MOD_LCTL": 0x01, "MOD_LSFT": 0x02, "MOD_LALT": 0x04, "MOD_LGUI": 0x08,
        "MOD_RCTL": 0x11, "MOD_RSFT": 0x12, "MOD_RALT": 0x14, "MOD_RGUI": 0x18,
    ]

    private static let wrapperBits: [String: UInt16] = {
        var bits: [String: UInt16] = [:]
        for (name, mods) in Qmk.modifierFunctions {
            guard mods.side != .mixed, let packed = mods.packed else { continue }
            bits[name] = packed << 8
        }
        return bits
    }()

    private static let layerBases: [String: String] = [
        "TO": "_QK_TO", "MO": "_QK_MOMENTARY", "DF": "_QK_DEF_LAYER", "TG": "_QK_TOGGLE_LAYER",
        "OSL": "_QK_ONE_SHOT_LAYER", "TT": "_QK_LAYER_TAP_TOGGLE", "CUSTOM": "_QK_KB", "MACRO": "_QK_MACRO",
    ]

    public static func value(ofName name: String, table: NameTable) -> UInt16? {
        table.names[name]
    }

    private static func masks(_ alternatives: [Qmk.Term]) -> UInt16? {
        var result: UInt16 = 0
        for term in alternatives {
            guard case .word(let word) = term, let mask = modifierMasks[word] else { return nil }
            result |= mask
        }
        return result == 0 ? nil : result
    }

    private static func evaluate(_ term: Qmk.Term, _ table: NameTable) -> UInt16? {
        let names = table.names
        switch term {
        case .word(let word):
            return names[word]
        case .number:
            return nil
        case .call(let function, let arguments):
            func number(_ index: Int) -> Int? {
                guard arguments.count > index, arguments[index].count == 1, case .number(let value) = arguments[index][0] else { return nil }
                return value
            }
            func basic(_ index: Int) -> UInt16? {
                guard arguments.count > index, arguments[index].count == 1, case .word(let word) = arguments[index][0] else { return nil }
                return names[word]
            }
            if let baseName = layerBases[function], let layer = number(0), let base = names[baseName], let top = names[baseName + "_MAX"] {
                let value = base + UInt16(clamping: layer)
                return value <= top ? value : nil
            }
            if let bits = wrapperBits[function], arguments.count == 1, arguments[0].count == 1,
               let inner = evaluate(arguments[0][0], table) {
                return bits | inner
            }
            switch function {
            case "LT":
                guard let layer = number(0), let key = basic(1), let base = names["_QK_LAYER_TAP"] else { return nil }
                return base | UInt16(layer & 0x0F) << 8 | (key & 0xFF)
            case "MT":
                guard arguments.count == 2, let mods = masks(arguments[0]), let key = basic(1), let base = names["_QK_MOD_TAP"] else { return nil }
                return base | (mods & 0x1F) << 8 | (key & 0xFF)
            case "LM":
                guard let layer = number(0), arguments.count == 2, let mods = masks(arguments[1]),
                      let base = names["_QK_LAYER_MOD"], let mask = names["_QK_LAYER_MOD_MASK"] else { return nil }
                let shift = UInt16((mask + 1).trailingZeroBitCount)
                return base | UInt16(layer & 0x0F) << shift | (mods & mask)
            case "OSM":
                guard let mods = masks(arguments.first ?? []), let base = names["_QK_ONE_SHOT_MOD"] else { return nil }
                return base | (mods & 0xFF)
            default:
                return nil
            }
        }
    }

    public static func readKeycodeName(_ text: String, table: NameTable) -> UInt16? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        let name = generatedDeprecated[trimmed] ?? trimmed
        if let value = table.names[name], !name.hasPrefix("_") { return value }
        if name.lowercased().hasPrefix("0x"), let value = UInt16(name.dropFirst(2), radix: 16) { return value }
        if let entry = Qmk.find(name: name, version: table.keycodeVersion) { return entry.value }
        guard let term = Qmk.TermReader.read(name.uppercased()), case .call = term else { return nil }
        return evaluate(term, table)
    }
}

extension Vial {
    public enum NameTable: Sendable {
        case v5, v6

        public init(vialProtocol: UInt32) { self = vialProtocol >= 6 ? .v6 : .v5 }

        var number: Int { self == .v6 ? 6 : 5 }
        var values: [String: UInt16] { Vial.generatedValues[number] ?? [:] }
        var spelling: [UInt16: String] { Vial.generatedSpelling[number] ?? [:] }
        var aliases: [String: String] { Vial.generatedAliases[number] ?? [:] }
        var spelled: Set<String> { self == .v6 ? Vial.spelledSix : Vial.spelledFive }
        var masked: Set<UInt16> { self == .v6 ? Vial.maskedSix : Vial.maskedFive }
    }

    private static func masks(_ number: Int) -> Set<UInt16> {
        Set((generatedValues[number] ?? [:]).filter { $0.key.hasSuffix("(kc)") }.map(\.value))
    }

    static let spelledFive = Set((generatedSpelling[5] ?? [:]).values)
    static let spelledSix = Set((generatedSpelling[6] ?? [:]).values)
    static let maskedFive = masks(5)
    static let maskedSix = masks(6)

    public static func spellKeycode(_ value: UInt16, table: NameTable) -> String {
        if table.masked.contains(value & 0xFF00) {
            if let outer = table.spelling[value & 0xFF00], let inner = table.spelling[value & 0xFF] {
                return outer.replacingOccurrences(of: "kc", with: inner)
            }
        } else if let name = table.spelling[value] {
            return name
        }
        return "0x" + String(value, radix: 16)
    }

    private static let functionMods: [String: Mods] = {
        var table = Qmk.modifierFunctions
        table["SCMD"] = [.leftShift, .leftGui]
        return table
    }()

    private static func evaluate(_ terms: [Qmk.Term], _ table: NameTable) -> UInt16? {
        var result: UInt16 = 0
        for term in terms {
            guard let value = evaluate(term, table) else { return nil }
            result |= value
        }
        return result
    }

    private static func evaluate(_ term: Qmk.Term, _ table: NameTable) -> UInt16? {
        let values = table.values
        func constant(_ name: String) -> UInt16 { values[name] ?? 0 }
        switch term {
        case .number(let number):
            return UInt16(exactly: number)
        case .word(let word):
            if word.hasPrefix("MOD_") { return values[word] }
            if let target = table.aliases[word] { return values[target] }
            return table.spelled.contains(word) ? values[word] : nil
        case .call(let function, let arguments):
            let parts = arguments.map { evaluate($0, table) }
            guard parts.allSatisfy({ $0 != nil }) else { return nil }
            let numbers = parts.map { $0 ?? 0 }
            func modTap(_ mods: UInt16, _ key: UInt16) -> UInt16 { constant("QK_MOD_TAP") | (mods & 0x1F) << 8 | (key & 0xFF) }
            if let mods = functionMods[function], numbers.count == 1, let packed = mods.packed {
                return packed << 8 | numbers[0]
            }
            if function.hasSuffix("_T"), numbers.count == 1 {
                let stem = String(function.dropLast(2))
                if let mods = Qmk.modTapFunctions[function] ?? functionMods[stem], let packed = mods.packed {
                    return modTap(packed, numbers[0])
                }
            }
            if function.hasPrefix("LT"), let layer = UInt16(function.dropFirst(2)), numbers.count == 1 {
                return constant("QK_LAYER_TAP") | (layer & 0x0F) << 8 | (numbers[0] & 0xFF)
            }
            switch (function, numbers.count) {
            case ("LT", 2): return constant("QK_LAYER_TAP") | (numbers[0] & 0x0F) << 8 | (numbers[1] & 0xFF)
            case ("TO", 1): return constant("QK_TO") | constant("ON_PRESS") << 4 | (numbers[0] & 0xFF)
            case ("MO", 1): return constant("QK_MOMENTARY") | (numbers[0] & 0xFF)
            case ("DF", 1): return constant("QK_DEF_LAYER") | (numbers[0] & 0xFF)
            case ("TG", 1): return constant("QK_TOGGLE_LAYER") | (numbers[0] & 0xFF)
            case ("OSL", 1): return constant("QK_ONE_SHOT_LAYER") | (numbers[0] & 0xFF)
            case ("TT", 1): return constant("QK_LAYER_TAP_TOGGLE") | (numbers[0] & 0xFF)
            case ("TD", 1): return constant("QK_TAP_DANCE") | (numbers[0] & 0xFF)
            case ("OSM", 1): return constant("QK_ONE_SHOT_MOD") | (numbers[0] & 0xFF)
            case ("MT", 2): return modTap(numbers[0], numbers[1])
            case ("LM", 2):
                return constant("QK_LAYER_MOD") | (numbers[0] & 0x0F) << constant("QMK_LM_SHIFT") | (numbers[1] & constant("QMK_LM_MASK"))
            default: return nil
            }
        }
    }

    public static func readKeycodeName(_ text: String, table: NameTable) -> UInt16? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if table.spelled.contains(trimmed), let value = table.values[trimmed] { return value }
        guard let term = Qmk.TermReader.read(trimmed) else { return nil }
        return evaluate(term, table)
    }
}
