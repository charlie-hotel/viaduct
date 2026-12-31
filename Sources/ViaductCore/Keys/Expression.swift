import Foundation

extension Qmk {
    indirect enum Term: Equatable {
        case word(String)
        case number(Int)
        case call(String, [[Term]])
    }

    struct TermReader {
        private let characters: [Character]
        private var at = 0

        init(_ text: String) { characters = Array(text) }

        static func read(_ text: String) -> Term? {
            var reader = TermReader(text)
            guard let term = reader.term() else { return nil }
            reader.blanks()
            return reader.at == reader.characters.count ? term : nil
        }

        private mutating func blanks() {
            while at < characters.count, characters[at].isWhitespace { at += 1 }
        }

        private mutating func take(_ wanted: Character) -> Bool {
            blanks()
            guard at < characters.count, characters[at] == wanted else { return false }
            at += 1
            return true
        }

        private mutating func term() -> Term? {
            blanks()
            let start = at
            while at < characters.count, characters[at].isLetter || characters[at].isNumber || characters[at] == "_" { at += 1 }
            guard at > start else { return nil }
            let word = String(characters[start..<at])
            if take("(") {
                var arguments: [[Term]] = []
                if take(")") { return .call(word, []) }
                repeat {
                    var alternatives: [Term] = []
                    repeat {
                        guard let inner = term() else { return nil }
                        alternatives.append(inner)
                    } while take("|")
                    arguments.append(alternatives)
                } while take(",")
                return take(")") ? .call(word, arguments) : nil
            }
            if word.lowercased().hasPrefix("0x"), let value = Int(word.dropFirst(2), radix: 16) { return .number(value) }
            if let value = Int(word) { return .number(value) }
            return .word(word)
        }
    }

    static let modifierFunctions: [String: Mods] = [
        "LCTL": .leftCtrl, "C": .leftCtrl, "LSFT": .leftShift, "S": .leftShift,
        "LALT": .leftAlt, "A": .leftAlt, "LOPT": .leftAlt, "LGUI": .leftGui, "G": .leftGui, "LCMD": .leftGui, "LWIN": .leftGui,
        "RCTL": .rightCtrl, "RSFT": .rightShift, "RALT": .rightAlt, "ALGR": .rightAlt, "ROPT": .rightAlt,
        "RGUI": .rightGui, "RCMD": .rightGui, "RWIN": .rightGui,
        "C_S": [.leftCtrl, .leftShift], "LCS": [.leftCtrl, .leftShift],
        "HYPR": [.leftCtrl, .leftShift, .leftAlt, .leftGui], "MEH": [.leftCtrl, .leftShift, .leftAlt],
        "LCAG": [.leftCtrl, .leftAlt, .leftGui], "SGUI": [.leftShift, .leftGui], "SCMD": [.leftShift, .leftGui],
        "SWIN": [.leftShift, .leftGui], "LSG": [.leftShift, .leftGui], "LCA": [.leftCtrl, .leftAlt],
        "LSA": [.leftShift, .leftAlt], "LAG": [.leftAlt, .leftGui], "LCG": [.leftCtrl, .leftGui],
        "RSA": [.rightShift, .rightAlt], "SAGR": [.rightShift, .rightAlt], "RCS": [.rightCtrl, .rightShift],
        "RCG": [.rightCtrl, .rightGui], "RAG": [.rightAlt, .rightGui], "RSG": [.rightShift, .rightGui],
        "RCAG": [.rightCtrl, .rightAlt, .rightGui],
    ]

    static let modTapFunctions: [String: Mods] = {
        var table: [String: Mods] = [
            "CTL_T": .leftCtrl, "SFT_T": .leftShift, "ALT_T": .leftAlt, "OPT_T": .leftAlt,
            "GUI_T": .leftGui, "CMD_T": .leftGui, "WIN_T": .leftGui,
            "ALL_T": [.leftCtrl, .leftShift, .leftAlt, .leftGui],
        ]
        for (name, mods) in modifierFunctions where name.count > 1 { table[name + "_T"] = mods }
        return table
    }()

    static let modConstants: [String: Mods] = [
        "MOD_LCTL": .leftCtrl, "MOD_LSFT": .leftShift, "MOD_LALT": .leftAlt, "MOD_LGUI": .leftGui,
        "MOD_RCTL": .rightCtrl, "MOD_RSFT": .rightShift, "MOD_RALT": .rightAlt, "MOD_RGUI": .rightGui,
        "MOD_MEH": [.leftCtrl, .leftShift, .leftAlt], "MOD_HYPR": [.leftCtrl, .leftShift, .leftAlt, .leftGui],
    ]

    static let layerFunctions: [String: LayerOp] = [
        "MO": .momentary, "TG": .toggle, "TO": .to, "DF": .default, "PDF": .persistentDefault, "OSL": .oneShot, "TT": .tapToggle,
    ]

    public static func parseExpression(_ text: String, version: KeycodeVersion) -> Keycode? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let term = TermReader.read(trimmed) ?? TermReader.read(trimmed.uppercased()),
              let keycode = interpret(term, version) else { return nil }
        return encode(keycode, version: version) == nil ? nil : keycode
    }

    static func interpret(_ term: Term, _ version: KeycodeVersion) -> Keycode? {
        switch term {
        case .number(let value):
            guard let raw = UInt16(exactly: value) else { return nil }
            return decode(raw, version: version)
        case .word(let word):
            for candidate in [word, word.uppercased()] {
                if let entry = find(name: candidate, version: version) { return decode(entry.value, version: version) }
            }
            let upper = word.uppercased()
            if upper.hasPrefix("MC_"), let index = UInt8(upper.dropFirst(3)) { return .macro(index) }
            return nil
        case .call(let name, let arguments):
            return call(name.uppercased(), arguments, version)
        }
    }

    private static func call(_ name: String, _ arguments: [[Term]], _ version: KeycodeVersion) -> Keycode? {
        func number(_ index: Int) -> UInt8? {
            guard arguments.count > index, arguments[index].count == 1, case .number(let value) = arguments[index][0] else { return nil }
            return UInt8(exactly: value)
        }
        func mods(_ index: Int) -> Mods? {
            guard arguments.count > index else { return nil }
            var result = Mods()
            for part in arguments[index] {
                guard case .word(let word) = part, let found = modConstants[word.uppercased()] else { return nil }
                result.formUnion(found)
            }
            return result.isEmpty ? nil : result
        }
        func key(_ index: Int) -> String? {
            guard arguments.count > index, arguments[index].count == 1,
                  case .named(let found)? = interpret(arguments[index][0], version),
                  basicValue(found, version) != nil else { return nil }
            return found
        }
        if let op = layerFunctions[name] {
            guard arguments.count == 1, let layer = number(0) else { return nil }
            return .layer(op, layer)
        }
        if let wrapper = modifierFunctions[name] {
            guard arguments.count == 1, arguments[0].count == 1, let inner = interpret(arguments[0][0], version) else { return nil }
            switch inner {
            case .named(let key) where basicValue(key, version) != nil: return .modified(wrapper, key: key)
            case .modified(let more, let key): return .modified(wrapper.union(more), key: key)
            default: return nil
            }
        }
        if let held = modTapFunctions[name] {
            guard arguments.count == 1, let tapped = key(0) else { return nil }
            return .modTap(held, key: tapped)
        }
        if name.hasPrefix("LT"), let layer = UInt8(name.dropFirst(2)) {
            guard arguments.count == 1, let tapped = key(0) else { return nil }
            return .layerTap(layer: layer, key: tapped)
        }
        switch name {
        case "LT":
            guard arguments.count == 2, let layer = number(0), let tapped = key(1) else { return nil }
            return .layerTap(layer: layer, key: tapped)
        case "MT":
            guard arguments.count == 2, let held = mods(0), let tapped = key(1) else { return nil }
            return .modTap(held, key: tapped)
        case "LM":
            guard arguments.count == 2, let layer = number(0), let held = mods(1) else { return nil }
            return .layerMod(layer: layer, held)
        case "OSM":
            guard arguments.count == 1, let held = mods(0) else { return nil }
            return .oneShotMod(held)
        case "TD":
            guard arguments.count == 1, let index = number(0) else { return nil }
            return .tapDance(index)
        case "SH_T":
            guard arguments.count == 1, let tapped = key(0) else { return nil }
            return .swapHandsTap(key: tapped)
        case "MACRO", "MC":
            guard arguments.count == 1, let index = number(0) else { return nil }
            return .macro(index)
        default:
            return nil
        }
    }
}
