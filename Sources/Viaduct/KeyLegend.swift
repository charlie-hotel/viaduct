import Foundation
import ViaductCore

struct KeyLegend: Equatable {
    enum Tone: Equatable { case normal, faint, special }

    var top = ""
    var bottom = ""
    var caption = ""
    var tone: Tone = .normal

    static let modSymbols: [(Mods, String)] = [(.leftCtrl, "⌃"), (.leftShift, "⇧"), (.leftAlt, "⌥"), (.leftGui, "⌘")]

    static func symbols(_ mods: Mods) -> String {
        let kinds = Mods(rawValue: mods.kinds)
        let text = modSymbols.filter { kinds.contains($0.0) }.map(\.1).joined()
        return mods.side == .right ? "R" + text : text
    }

    static func short(_ name: String) -> String {
        name.hasPrefix("KC_") ? String(name.dropFirst(3)) : name
    }

    static let macNames: [String: KeyLegend] = [
        "KC_LCTL": KeyLegend(top: "⌃", caption: "control"), "KC_RCTL": KeyLegend(top: "⌃", caption: "right control"),
        "KC_LSFT": KeyLegend(top: "⇧", caption: "shift"), "KC_RSFT": KeyLegend(top: "⇧", caption: "right shift"),
        "KC_LALT": KeyLegend(top: "⌥", caption: "option"), "KC_RALT": KeyLegend(top: "⌥", caption: "right option"),
        "KC_LGUI": KeyLegend(top: "⌘", caption: "command"), "KC_RGUI": KeyLegend(top: "⌘", caption: "right command"),
        "KC_ENT": KeyLegend(top: "↩", caption: "return"), "KC_BSPC": KeyLegend(top: "⌫", caption: "delete"),
        "KC_DEL": KeyLegend(top: "⌦", caption: "forward delete"), "KC_ESC": KeyLegend(top: "esc"),
        "KC_TAB": KeyLegend(top: "⇥", caption: "tab"), "KC_CAPS": KeyLegend(top: "⇪", caption: "caps lock"),
        "KC_SPC": KeyLegend(top: "space"), "KC_APP": KeyLegend(top: "menu"),
        "KC_LEFT": KeyLegend(top: "←"), "KC_RGHT": KeyLegend(top: "→"), "KC_UP": KeyLegend(top: "↑"), "KC_DOWN": KeyLegend(top: "↓"),
        "KC_HOME": KeyLegend(top: "↖", caption: "home"), "KC_END": KeyLegend(top: "↘", caption: "end"),
        "KC_PGUP": KeyLegend(top: "⇞", caption: "page up"), "KC_PGDN": KeyLegend(top: "⇟", caption: "page down"),
    ]

    static func named(_ name: String, host: HostLayout, definition: KeyboardDefinition?, version: Qmk.KeycodeVersion) -> KeyLegend {
        switch name {
        case "KC_NO": return KeyLegend(tone: .faint)
        case "KC_TRNS": return KeyLegend(top: "▽", tone: .faint)
        default: break
        }
        if let legend = macNames[name] { return legend }
        if name.hasPrefix("QK_KB_"), let index = Int(name.dropFirst(6)), let definition, index < definition.customKeycodes.count {
            let custom = definition.customKeycodes[index]
            let label = custom.shortName.isEmpty ? custom.name : custom.shortName
            if !label.isEmpty { return KeyLegend(top: label, tone: .special) }
        }
        if let legend = host.legends[name] {
            let plain = legend.plain
            let shifted = legend.shifted
            if shifted.isEmpty || shifted == plain.uppercased() {
                return KeyLegend(top: plain.uppercased())
            }
            return KeyLegend(top: shifted, bottom: plain)
        }
        if name.count == 4, name.hasPrefix("KC_"), let letter = name.last, letter.isLetter {
            return KeyLegend(top: String(letter))
        }
        if let entry = Qmk.find(name: name, version: version), !entry.label.isEmpty {
            let tone: Tone = entry.group == "basic" || entry.group == "modifiers" ? .normal : .special
            return KeyLegend(top: displayLabel(entry.label), tone: tone)
        }
        return KeyLegend(top: short(name), tone: .special)
    }

    static func of(_ keycode: Keycode, host: HostLayout, definition: KeyboardDefinition?, version: Qmk.KeycodeVersion) -> KeyLegend {
        func base(_ key: String) -> String {
            let legend = named(key, host: host, definition: definition, version: version)
            return legend.top.isEmpty ? short(key) : legend.top
        }
        switch keycode {
        case .named(let name):
            return named(name, host: host, definition: definition, version: version)
        case .modified(let mods, let key):
            return KeyLegend(top: base(key), caption: symbols(mods), tone: .special)
        case .modTap(let mods, let key):
            return KeyLegend(top: base(key), caption: "hold " + symbols(mods), tone: .special)
        case .layerTap(let layer, let key):
            return KeyLegend(top: base(key), caption: "hold L\(layer)", tone: .special)
        case .layer(let op, let layer) where layerText:
            let kinds: [LayerOp: String] = [.momentary: "Momentary", .toggle: "Toggle", .to: "Activate Only",
                                            .oneShot: "One-shot", .tapToggle: "Tap-toggle", .default: "Set Default",
                                            .persistentDefault: "Save Default"]
            return KeyLegend(top: "Layer \(layer)", caption: kinds[op] ?? "", tone: .special)
        case .layerMod(let layer, let mods) where layerText:
            return KeyLegend(top: "\(symbols(mods))+Layer \(layer)", tone: .special)
        case .layer(let op, let layer):
            let names: [LayerOp: String] = [.momentary: "MO", .toggle: "TG", .to: "TO", .default: "DF",
                                            .persistentDefault: "PDF", .oneShot: "OSL", .tapToggle: "TT"]
            return KeyLegend(top: "\(names[op] ?? "")(\(layer))", tone: .special)
        case .layerMod(let layer, let mods):
            return KeyLegend(top: "LM(\(layer))", caption: symbols(mods), tone: .special)
        case .oneShotMod(let mods):
            return KeyLegend(top: symbols(mods), caption: "one shot", tone: .special)
        case .swapHandsTap(let key):
            return KeyLegend(top: base(key), caption: "hold swap", tone: .special)
        case .tapDance(let index):
            return KeyLegend(top: "TD(\(index))", tone: .special)
        case .macro(let index):
            return KeyLegend(top: "M\(index)", tone: .special)
        case .unknown(let raw):
            return KeyLegend(top: keycode.name, caption: raw > 0xFF ? "unknown" : "", tone: .faint)
        }
    }

    static let layerStyleKey = "layerLegendStyle"

    static var layerText: Bool { UserDefaults.standard.string(forKey: layerStyleKey) == "text" }

    static func displayLabel(_ label: String) -> String {
        guard label.contains("<->") else { return label }
        return label
            .replacingOccurrences(of: "\\<->", with: "Backslash ⇄ ")
            .replacingOccurrences(of: "`<->", with: "Grave ⇄ ")
            .replacingOccurrences(of: "<->", with: " ⇄ ")
    }

    static func title(_ keycode: Keycode, version: Qmk.KeycodeVersion) -> String {
        if case .named(let name) = keycode, let mac = macNames[name] {
            return mac.caption.isEmpty ? mac.top.capitalized : mac.caption.capitalized
        }
        if case .named(let name) = keycode, let entry = Qmk.find(name: name, version: version), !entry.label.isEmpty {
            return displayLabel(entry.label)
        }
        return keycode.name
    }

    static func describe(_ keycode: Keycode, version: Qmk.KeycodeVersion) -> String {
        if case .named(let name) = keycode, let entry = Qmk.find(name: name, version: version), !entry.label.isEmpty {
            return "\(displayLabel(entry.label)) (\(name))"
        }
        return keycode.name
    }
}
