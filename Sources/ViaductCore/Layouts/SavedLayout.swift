import Foundation

public struct SavedLayout: Sendable, Equatable {
    public enum Format: Sendable {
        case vil, via
    }

    public struct Knob: Sendable, Equatable {
        public var clockwise: Keycode?
        public var counterClockwise: Keycode?

        public init(clockwise: Keycode? = nil, counterClockwise: Keycode? = nil) {
            self.clockwise = clockwise
            self.counterClockwise = counterClockwise
        }
    }

    public struct UnreadableKey: Sendable, Equatable {
        public var layer: UInt8
        public var row: UInt8
        public var column: UInt8
        public var text: String
    }

    public var format: Format = .vil
    public var uid: UInt64?
    public var vialProtocol: Int32 = -1
    public var viaProtocol: Int32 = -1
    public var vendorId: UInt16?
    public var productId: UInt16?
    public var keycodeVersion: Qmk.KeycodeVersion = .latest
    public var keymap: [[[Keycode?]]] = []
    public var knobs: [[Knob]] = []
    public var layoutOptions: UInt32?
    public var macros: [[MacroAction]?] = []
    public var tapDances: [TapDance?] = []
    public var combos: [Combo?] = []
    public var keyOverrides: [KeyOverride?] = []
    public var altRepeatKeys: [AltRepeatKey?] = []
    public var qmkSettings: [UInt16: UInt32] = [:]
    public var unreadableKeys: [UnreadableKey] = []

    public init() {}

    public var rows: Int { keymap.first?.count ?? 0 }
    public var columns: Int { keymap.first?.first?.count ?? 0 }
    public var isRectangular: Bool {
        keymap.allSatisfy { grid in grid.count == rows && grid.allSatisfy { $0.count == columns } }
    }
}

public struct SavedLayoutError: Error, CustomStringConvertible, Sendable, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

private struct VialNames {
    let table: Vial.NameTable
    let version: Qmk.KeycodeVersion

    func raw(_ item: JSONTree?) -> UInt16? {
        switch item {
        case .text(let text)?: Vial.readKeycodeName(text, table: table)
        case .integer(let number)?: UInt16(exactly: number)
        default: nil
        }
    }

    func key(_ item: JSONTree?) -> Keycode?? {
        guard let value = raw(item) else { return .none }
        return .some(value == 0 ? nil : Qmk.decode(value, version: version))
    }

    func spell(_ keycode: Keycode?) -> JSONTree {
        guard let keycode, let value = Qmk.encode(keycode, version: version) else { return .text("KC_NO") }
        return .text(Vial.spellKeycode(value, table: table))
    }
}

extension Vial {
    private static let macroTags: [String: MacroAction.Kind] = ["tap": .tap, "down": .press, "up": .release]

    public static func readSavedLayout(_ bytes: [UInt8], boardVersion: Qmk.KeycodeVersion) throws -> SavedLayout {
        guard let file = try? JSONTree.decode(bytes), file.isMap else { throw SavedLayoutError("The file isn’t a Vial layout file.") }
        guard let layers = file["layout"]?.listValue else {
            throw SavedLayoutError("The file isn’t a Vial layout file because it has no keymap.")
        }
        var layout = SavedLayout()
        layout.format = .vil
        layout.uid = file["uid"]?.unsignedValue
        layout.vialProtocol = Int32(clamping: file["vial_protocol"]?.intValue ?? -1)
        layout.viaProtocol = Int32(clamping: file["via_protocol"]?.intValue ?? -1)
        let table = NameTable(vialProtocol: UInt32(clamping: max(layout.vialProtocol, 0)))
        layout.keycodeVersion = table == .v6 ? (boardVersion.isLegacy ? keycodeVersion(forVialProtocol: 6) : boardVersion) : .legacy
        let names = VialNames(table: table, version: layout.keycodeVersion)

        for (layer, rows) in layers.enumerated() {
            var grid: [[Keycode?]] = []
            for (row, cells) in (rows.listValue ?? []).enumerated() {
                var line: [Keycode?] = []
                for (column, cell) in (cells.listValue ?? []).enumerated() {
                    if case .integer(let number) = cell, number < 0 { line.append(nil); continue }
                    if let value = names.raw(cell) {
                        line.append(Qmk.decode(value, version: layout.keycodeVersion))
                    } else {
                        line.append(nil)
                        layout.unreadableKeys.append(SavedLayout.UnreadableKey(layer: UInt8(clamping: layer), row: UInt8(clamping: row),
                                                                               column: UInt8(clamping: column),
                                                                               text: cell.stringValue ?? cell.encoded()))
                    }
                }
                grid.append(line)
            }
            layout.keymap.append(grid)
        }
        layout.knobs = (file["encoder_layout"]?.listValue ?? []).map { layer in
            (layer.listValue ?? []).map { pair in
                SavedLayout.Knob(clockwise: names.raw(pair[1]).map { Qmk.decode($0, version: layout.keycodeVersion) },
                                 counterClockwise: names.raw(pair[0]).map { Qmk.decode($0, version: layout.keycodeVersion) })
            }
        }
        if let options = file["layout_options"]?.intValue, options >= 0 { layout.layoutOptions = UInt32(truncatingIfNeeded: options) }
        layout.macros = (file["macro"]?.listValue ?? []).map { macro -> [MacroAction]? in
            var actions: [MacroAction] = []
            for item in macro.listValue ?? [] {
                guard let parts = item.listValue, let tag = parts.first?.stringValue else { return nil }
                switch tag {
                case "text":
                    actions += (parts.dropFirst().first?.stringValue ?? "").unicodeScalars.map { MacroAction(.character, $0.value) }
                case "delay":
                    actions.append(MacroAction(.wait, UInt32(clamping: parts.dropFirst().first?.intValue ?? 0)))
                default:
                    guard let kind = macroTags[tag] else { return nil }
                    for name in parts.dropFirst() {
                        guard let value = names.raw(name) else { return nil }
                        actions.append(MacroAction(kind, UInt32(value)))
                    }
                }
            }
            return actions
        }
        layout.tapDances = (file["tap_dance"]?.listValue ?? []).map { item in
            guard let parts = item.listValue, parts.count >= 5 else { return nil }
            let keys = parts.prefix(4).map { names.key($0) }
            guard keys.allSatisfy({ $0 != nil }), let term = parts[4].intValue else { return nil }
            return TapDance(actions: keys.map { $0 ?? nil }, tappingTerm: UInt16(clamping: term))
        }
        layout.combos = (file["combo"]?.listValue ?? []).map { item in
            guard let parts = item.listValue, parts.count >= 5 else { return nil }
            let keys = parts.prefix(5).map { names.key($0) }
            guard keys.allSatisfy({ $0 != nil }) else { return nil }
            return Combo(inputs: keys.prefix(4).map { $0 ?? nil }, output: keys[4] ?? nil)
        }
        func byte(_ item: JSONTree, _ name: String) -> UInt8? { item[name]?.intValue.flatMap { UInt8(exactly: $0) } }
        layout.keyOverrides = (file["key_override"]?.listValue ?? []).map { item in
            guard let trigger = names.key(item["trigger"]), let replacement = names.key(item["replacement"]),
                  let layers = item["layers"]?.intValue.flatMap({ UInt16(exactly: $0) }), let held = byte(item, "trigger_mods"),
                  let notHeld = byte(item, "negative_mod_mask"), let hidden = byte(item, "suppressed_mods"),
                  let options = byte(item, "options") else { return nil }
            return KeyOverride(trigger: trigger, replacement: replacement, layers: layers, held: Mods(rawValue: held),
                               notHeld: Mods(rawValue: notHeld), hidden: Mods(rawValue: hidden),
                               options: KeyOverride.Options(rawValue: options))
        }
        layout.altRepeatKeys = (file["alt_repeat_key"]?.listValue ?? []).map { item in
            guard let last = names.key(item["keycode"]), let alternate = names.key(item["alt_keycode"]),
                  let allowed = byte(item, "allowed_mods"), let options = byte(item, "options") else { return nil }
            return AltRepeatKey(lastKey: last, altKey: alternate, allowed: Mods(rawValue: allowed),
                                options: AltRepeatKey.Options(rawValue: options))
        }
        for (key, value) in file["settings"]?.mapValue ?? [:] {
            guard let qsid = UInt16(key), let number = value.unsignedValue else { continue }
            layout.qmkSettings[qsid] = UInt32(truncatingIfNeeded: number)
        }
        return layout
    }

    public static func writeSavedLayout(_ layout: SavedLayout) -> String {
        let table = NameTable(vialProtocol: UInt32(clamping: max(layout.vialProtocol, layout.keycodeVersion.isLegacy ? 0 : 6)))
        let names = VialNames(table: table, version: layout.keycodeVersion)
        var file: [String: JSONTree] = ["version": .integer(1)]
        if let uid = layout.uid { file["uid"] = .large(uid) }
        file["layout"] = .list(layout.keymap.map { layer in
            .list(layer.map { row in .list(row.map { key in key.map { names.spell($0) } ?? .integer(-1) }) })
        })
        file["encoder_layout"] = .list(layout.knobs.map { layer in
            .list(layer.map { knob in
                .list([knob.counterClockwise.map { names.spell($0) } ?? .integer(-1), knob.clockwise.map { names.spell($0) } ?? .integer(-1)])
            })
        })
        file["layout_options"] = .integer(Int64(layout.layoutOptions ?? 0))
        file["macro"] = .list(layout.macros.map { macro in
            var items: [JSONTree] = []
            var text = ""
            func flush() {
                if !text.isEmpty { items.append(.list([.text("text"), .text(text)])) }
                text = ""
            }
            for action in macro ?? [] {
                switch action.kind {
                case .character:
                    text += Unicode.Scalar(action.value).map { String($0) } ?? ""
                case .wait:
                    flush()
                    items.append(.list([.text("delay"), .integer(Int64(action.value))]))
                case .tap, .press, .release:
                    flush()
                    let tag = action.kind == .tap ? "tap" : action.kind == .press ? "down" : "up"
                    items.append(.list([.text(tag), .text(Vial.spellKeycode(UInt16(truncatingIfNeeded: action.value), table: table))]))
                }
            }
            flush()
            return .list(items)
        })
        file["vial_protocol"] = .integer(Int64(layout.vialProtocol))
        file["via_protocol"] = .integer(Int64(layout.viaProtocol))
        file["tap_dance"] = .list(layout.tapDances.map { dance in
            let entry = dance ?? TapDance()
            return .list(entry.actions.map { names.spell($0) } + [.integer(Int64(entry.tappingTerm))])
        })
        file["combo"] = .list(layout.combos.map { combo in
            let entry = combo ?? Combo()
            return .list(entry.inputs.map { names.spell($0) } + [names.spell(entry.output)])
        })
        file["key_override"] = .list(layout.keyOverrides.map { rule in
            let entry = rule ?? KeyOverride()
            return .map(["trigger": names.spell(entry.trigger), "replacement": names.spell(entry.replacement),
                         "layers": .integer(Int64(entry.layers)), "trigger_mods": .integer(Int64(entry.held.rawValue)),
                         "negative_mod_mask": .integer(Int64(entry.notHeld.rawValue)),
                         "suppressed_mods": .integer(Int64(entry.hidden.rawValue)), "options": .integer(Int64(entry.options.rawValue))])
        })
        file["alt_repeat_key"] = .list(layout.altRepeatKeys.map { rule in
            let entry = rule ?? AltRepeatKey()
            return .map(["keycode": names.spell(entry.lastKey), "alt_keycode": names.spell(entry.altKey),
                         "allowed_mods": .integer(Int64(entry.allowed.rawValue)), "options": .integer(Int64(entry.options.rawValue))])
        })
        file["settings"] = .map(Dictionary(uniqueKeysWithValues: layout.qmkSettings.map { (String($0.key), JSONTree.integer(Int64($0.value))) }))
        return JSONTree.map(file).encoded(pretty: true)
    }
}

extension Via {
    public static func isSavedLayout(_ bytes: [UInt8]) -> Bool {
        guard let file = try? JSONTree.decode(bytes) else { return false }
        return file["layers"]?.isList == true && file["vendorProductId"]?.unsignedValue != nil
    }

    private static func macroActions(_ expression: String, _ table: NameTable) -> [MacroAction]? {
        var actions: [MacroAction] = []
        var text = ""
        var escaped = false
        var tag: String?
        func flush() {
            actions += text.unicodeScalars.map { MacroAction(.character, $0.value) }
            text = ""
        }
        for character in expression {
            if var open = tag {
                if character == "}" {
                    tag = nil
                    flush()
                    let body = open.trimmingCharacters(in: .whitespaces)
                    if let delay = UInt32(body) {
                        actions.append(MacroAction(.wait, delay))
                        continue
                    }
                    let sign = body.first.flatMap { "+-".contains($0) ? $0 : nil }
                    let names = body.dropFirst(sign == nil ? 0 : 1).split(separator: ",")
                        .map { $0.trimmingCharacters(in: .whitespaces).uppercased() }.filter { !$0.isEmpty }
                    let values = names.map { readKeycodeName($0, table: table) }
                    guard !values.isEmpty, values.allSatisfy({ $0 != nil }) else { return nil }
                    let codes = values.map { UInt32($0 ?? 0) }
                    switch sign {
                    case "+": actions.append(MacroAction(.press, codes[0]))
                    case "-": actions.append(MacroAction(.release, codes[0]))
                    default:
                        if codes.count == 1 {
                            actions.append(MacroAction(.tap, codes[0]))
                        } else {
                            actions += codes.map { MacroAction(.press, $0) } + codes.reversed().map { MacroAction(.release, $0) }
                        }
                    }
                } else {
                    open.append(character)
                    tag = open
                }
                continue
            }
            if escaped {
                escaped = false
                if character == "{" {
                    text.append("{")
                    continue
                }
                text.append("\\")
                if character == "\\" {
                    escaped = true
                    continue
                }
                text.append(character)
            } else if character == "\\" {
                escaped = true
            } else if character == "{" {
                tag = ""
            } else {
                text.append(character)
            }
        }
        if escaped { text.append("\\") }
        guard tag == nil else { return nil }
        flush()
        return actions
    }

    public static func readSavedLayout(_ bytes: [UInt8], table: NameTable, boardVersion: Qmk.KeycodeVersion,
                                       rows: Int, columns: Int) throws -> SavedLayout {
        guard let file = try? JSONTree.decode(bytes), file.isMap else { throw SavedLayoutError("The file isn’t a VIA layout file.") }
        guard let layers = file["layers"]?.listValue, let combined = file["vendorProductId"]?.unsignedValue else {
            throw SavedLayoutError("The file isn’t a VIA layout file because it has no layers or keyboard ID.")
        }
        var layout = SavedLayout()
        layout.format = .via
        layout.vendorId = UInt16(truncatingIfNeeded: combined >> 16)
        layout.productId = UInt16(truncatingIfNeeded: combined)
        layout.keycodeVersion = boardVersion
        func read(_ name: String?) -> Keycode?? {
            guard let name, !name.isEmpty else { return .some(nil) }
            guard let value = readKeycodeName(name, table: table) else { return .none }
            return .some(Qmk.decode(value, version: boardVersion))
        }
        let cells = layers.map { $0.listValue ?? [] }
        if rows > 0, columns > 0, cells.allSatisfy({ $0.count == rows * columns }) {
            for (layer, keys) in cells.enumerated() {
                var grid: [[Keycode?]] = []
                for row in 0..<rows {
                    var line: [Keycode?] = []
                    for column in 0..<columns {
                        let item = keys[row * columns + column]
                        if let key = read(item.stringValue) {
                            line.append(key)
                        } else {
                            line.append(nil)
                            layout.unreadableKeys.append(SavedLayout.UnreadableKey(layer: UInt8(clamping: layer), row: UInt8(clamping: row),
                                                                                   column: UInt8(clamping: column),
                                                                                   text: item.stringValue ?? item.encoded()))
                        }
                    }
                    grid.append(line)
                }
                layout.keymap.append(grid)
            }
        }
        let encoders = (file["encoders"]?.listValue ?? []).map { $0.listValue ?? [] }
        let layerCount = encoders.map(\.count).max() ?? 0
        layout.knobs = (0..<layerCount).map { layer in
            encoders.map { encoder in
                guard layer < encoder.count, let pair = encoder[layer].listValue, pair.count == 2 else { return SavedLayout.Knob() }
                return SavedLayout.Knob(clockwise: read(pair[1].stringValue) ?? nil, counterClockwise: read(pair[0].stringValue) ?? nil)
            }
        }
        layout.macros = (file["macros"]?.listValue ?? []).map { $0.stringValue.flatMap { macroActions($0, table) } }
        return layout
    }
}
