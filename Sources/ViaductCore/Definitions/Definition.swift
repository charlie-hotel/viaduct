import Foundation

public struct DefinitionKey: Sendable, Equatable {
    public var x = 0.0
    public var y = 0.0
    public var width = 1.0
    public var height = 1.0
    public var secondX = 0.0
    public var secondY = 0.0
    public var secondWidth = 0.0
    public var secondHeight = 0.0
    public var rotation = 0.0
    public var rotationX = 0.0
    public var rotationY = 0.0
    public var row: UInt8 = 0
    public var column: UInt8 = 0
    public var layoutIndex = -1
    public var layoutOption = -1
    public var decal = false
    public var encoderIndex = -1
    public var encoderDirection = -1
    public var encoderPush = false

    public init() {}

    public var hasSecondRectangle: Bool { secondWidth > 0 && secondHeight > 0 }

    public var isSwitch: Bool { !decal && (encoderIndex < 0 || encoderPush) }
}

public struct RangeConstraint: Sendable, Equatable {
    public enum Operation: Sendable {
        case less, lessOrEqual, greater, greaterOrEqual
    }

    public var operation: Operation = .greaterOrEqual
    public var reference = ""
    public var offset = 0
    public var push = false
}

public struct CustomControl: Sendable, Equatable {
    public enum Kind: Sendable {
        case label, range, dropdown, toggle, keycode, colour, button
    }

    public var kind: Kind = .label
    public var label = ""
    public var conditions: [String] = []
    public var isBound = false
    public var name = ""
    public var channel: UInt8 = 0
    public var valueId: UInt8 = 0
    public var extra: [UInt8] = []
    public var minimum = 0
    public var maximum = 255
    public var unit = ""
    public var constraints: [RangeConstraint] = []
    public var options: [(name: String, value: UInt8)] = []
    public var off: [UInt8] = [0]
    public var on: [UInt8] = [1]
    public var text = ""

    public static func == (lhs: CustomControl, rhs: CustomControl) -> Bool {
        lhs.kind == rhs.kind && lhs.label == rhs.label && lhs.conditions == rhs.conditions && lhs.isBound == rhs.isBound
            && lhs.name == rhs.name && lhs.channel == rhs.channel && lhs.valueId == rhs.valueId && lhs.extra == rhs.extra
            && lhs.minimum == rhs.minimum && lhs.maximum == rhs.maximum && lhs.unit == rhs.unit
            && lhs.constraints == rhs.constraints && lhs.off == rhs.off && lhs.on == rhs.on && lhs.text == rhs.text
            && lhs.options.map(\.name) == rhs.options.map(\.name) && lhs.options.map(\.value) == rhs.options.map(\.value)
    }
}

public struct CustomSubmenu: Sendable, Equatable {
    public var label: String
    public var conditions: [String]
    public var controls: [CustomControl]
}

public struct CustomMenu: Sendable, Equatable {
    public var label: String
    public var conditions: [String]
    public var submenus: [CustomSubmenu]
}

public struct CustomKeycode: Sendable, Equatable {
    public var name = ""
    public var title = ""
    public var shortName = ""
}

public struct KeyboardDefinition: Sendable, Equatable {
    public var name = ""
    public var vendorId: UInt16 = 0
    public var productId: UInt16 = 0
    public var lighting = ""
    public var keycodeModules: [String] = []
    public var menuIds: [String] = []
    public var customMenus: [CustomMenu] = []
    public var customKeycodes: [CustomKeycode] = []
    public var matrixRows: UInt8 = 0
    public var matrixColumns: UInt8 = 0
    public var keys: [DefinitionKey] = []
    public var layoutLabels: [String] = []

    public init() {}
}

extension KeyboardDefinition {
    static let labelSeparator: Character = "\u{1F}"

    public static func parse(_ bytes: [UInt8]) throws -> KeyboardDefinition {
        let document: JSONTree
        do {
            document = try JSONTree.decode(bytes)
        } catch let error as ProtocolError {
            throw ProtocolError("The definition isn’t a valid JSON file. \(error.message)")
        }
        guard document.isMap else { throw ProtocolError("The definition isn’t in the VIA definition format.") }
        var definition = KeyboardDefinition()
        definition.name = displayName(document["name"])
        if let combined = document["vendorProductId"]?.unsignedValue {
            definition.vendorId = UInt16(truncatingIfNeeded: combined >> 16)
            definition.productId = UInt16(truncatingIfNeeded: combined)
        }
        if let vendor = document["vendorId"] { definition.vendorId = try usbId(vendor) }
        if let product = document["productId"] { definition.productId = try usbId(product) }

        guard let matrix = document["matrix"], matrix.isMap else { throw ProtocolError("The definition has no matrix section.") }
        guard let rows = matrix["rows"]?.intValue, let columns = matrix["cols"]?.intValue,
              (1...255).contains(rows), (1...255).contains(columns) else {
            throw ProtocolError("The definition’s matrix has no rows or columns.")
        }
        definition.matrixRows = UInt8(rows)
        definition.matrixColumns = UInt8(columns)

        switch document["lighting"] {
        case .text(let name)?: definition.lighting = name
        case .map(let members)?: definition.lighting = members["extends"]?.stringValue ?? ""
        default: break
        }
        definition.keycodeModules = document["keycodes"]?.listValue?.compactMap(\.stringValue) ?? []
        for item in document["menus"]?.listValue ?? [] {
            if let id = item.stringValue {
                definition.menuIds.append(id)
            } else if let menu = try menu(item) {
                definition.customMenus.append(menu)
            }
        }
        definition.customKeycodes = (document["customKeycodes"]?.listValue ?? []).map { entry in
            CustomKeycode(name: entry["name"]?.stringValue ?? "", title: entry["title"]?.stringValue ?? "",
                          shortName: entry["shortName"]?.stringValue ?? "")
        }

        guard let layouts = document["layouts"], layouts.isMap else { throw ProtocolError("The definition has no layouts section.") }
        definition.layoutLabels = (layouts["labels"]?.listValue ?? []).map { label in
            if let list = label.listValue { return list.compactMap(\.stringValue).joined(separator: String(labelSeparator)) }
            return label.stringValue ?? ""
        }
        if let keymap = layouts["keymap"]?.listValue {
            definition.keys = try KeyLayoutReader.read(keymap)
        } else if let placed = layouts["keys"]?.listValue {
            definition.keys = try placed.map { try placedKey($0) }
            let groups = layouts["optionKeys"]?.mapValue ?? [:]
            for group in groups.keys.sorted(by: numericOrder) {
                let options = groups[group]?.mapValue ?? [:]
                for option in options.keys.sorted(by: numericOrder) {
                    for item in options[option]?.listValue ?? [] {
                        var key = try placedKey(item)
                        key.layoutIndex = Int(group) ?? -1
                        key.layoutOption = Int(option) ?? -1
                        definition.keys.append(key)
                    }
                }
            }
        } else {
            throw ProtocolError("The definition has no keymap.")
        }
        guard !definition.keys.isEmpty else { throw ProtocolError("The definition describes no keys.") }
        return definition
    }

    private static func numericOrder(_ a: String, _ b: String) -> Bool {
        (Int(a) ?? .max, a) < (Int(b) ?? .max, b)
    }

    private static func displayName(_ value: JSONTree?) -> String {
        if let text = value?.stringValue { return text }
        return value?["options"]?.listValue?.first?.stringValue ?? ""
    }

    static func usbId(_ value: JSONTree) throws -> UInt16 {
        if let number = value.unsignedValue, number <= 0xFFFF { return UInt16(number) }
        if let text = value.stringValue?.trimmingCharacters(in: .whitespaces) {
            let digits = text.lowercased().hasPrefix("0x") ? String(text.dropFirst(2)) : text
            if let number = UInt16(digits, radix: 16) { return number }
        }
        throw ProtocolError("The definition’s USB vendor and product ID can’t be read.")
    }

    private static func placedKey(_ item: JSONTree) throws -> DefinitionKey {
        guard item.isMap else { throw ProtocolError("The definition’s keys can’t be read.") }
        func number(_ name: String) -> Double? { item[name]?.doubleValue }
        var key = DefinitionKey()
        key.x = number("x") ?? 0
        key.y = number("y") ?? 0
        key.width = number("w") ?? 1
        key.height = number("h") ?? 1
        key.rotation = number("r") ?? 0
        key.rotationX = number("rx") ?? 0
        key.rotationY = number("ry") ?? 0
        if number("x2") != nil || number("y2") != nil || number("w2") != nil || number("h2") != nil {
            key.secondX = number("x2") ?? 0
            key.secondY = number("y2") ?? 0
            key.secondWidth = number("w2") ?? key.width
            key.secondHeight = number("h2") ?? key.height
        }
        key.decal = item["d"]?.boolValue ?? false
        let row = item["row"]?.intValue ?? -1
        let column = item["col"]?.intValue ?? -1
        if let encoder = item["ei"]?.intValue {
            key.encoderIndex = Int(encoder)
            key.encoderPush = row >= 0 && column >= 0
        }
        key.row = UInt8(clamping: max(row, 0))
        key.column = UInt8(clamping: max(column, 0))
        return key
    }

    private static func conditions(_ item: JSONTree, _ inherited: [String]) -> [String] {
        item["showIf"]?.stringValue.map { inherited + [$0] } ?? inherited
    }

    private static func menu(_ item: JSONTree) throws -> CustomMenu? {
        guard item.isMap else { return nil }
        var submenus: [CustomSubmenu] = []
        func collectSubmenus(_ entries: [JSONTree], _ inherited: [String]) throws {
            for entry in entries {
                let guards = conditions(entry, inherited)
                if entry["label"] == nil, let nested = entry["content"]?.listValue {
                    try collectSubmenus(nested, guards)
                    continue
                }
                var controls: [CustomControl] = []
                try collectControls(entry["content"]?.listValue ?? [], [], into: &controls)
                submenus.append(CustomSubmenu(label: entry["label"]?.stringValue ?? "", conditions: guards, controls: controls))
            }
        }
        try collectSubmenus(item["content"]?.listValue ?? [], [])
        return CustomMenu(label: item["label"]?.stringValue ?? "", conditions: conditions(item, []), submenus: submenus)
    }

    private static func collectControls(_ entries: [JSONTree], _ inherited: [String], into controls: inout [CustomControl]) throws {
        for entry in entries {
            let guards = conditions(entry, inherited)
            if entry["type"] == nil, let nested = entry["content"]?.listValue, !(nested.first?.stringValue != nil && nested.count >= 3) {
                try collectControls(nested, guards, into: &controls)
                continue
            }
            if let control = try control(entry, guards) { controls.append(control) }
        }
    }

    private static func bytes(_ value: JSONTree?) -> [UInt8]? {
        if let number = value?.intValue { return [UInt8(truncatingIfNeeded: number)] }
        return value?.listValue?.compactMap { $0.intValue.map { UInt8(truncatingIfNeeded: $0) } }
    }

    private static func control(_ entry: JSONTree, _ guards: [String]) throws -> CustomControl? {
        var control = CustomControl()
        control.label = entry["label"]?.stringValue ?? ""
        control.conditions = guards
        switch entry["type"]?.stringValue {
        case "range": control.kind = .range
        case "dropdown": control.kind = .dropdown
        case "toggle": control.kind = .toggle
        case "keycode": control.kind = .keycode
        case "color": control.kind = .colour
        case "button": control.kind = .button
        case "label", nil: control.kind = .label
        default: return nil
        }
        let content = entry["content"]?.listValue ?? []
        if let id = content.first?.stringValue, content.count >= 3,
           let channel = content[1].intValue, let valueId = content[2].intValue {
            control.isBound = true
            control.name = id
            control.channel = UInt8(truncatingIfNeeded: channel)
            control.valueId = UInt8(truncatingIfNeeded: valueId)
            control.extra = content.dropFirst(3).compactMap { $0.intValue.map { UInt8(truncatingIfNeeded: $0) } }
        } else {
            control.text = content.first?.stringValue ?? entry["content"]?.stringValue ?? ""
        }
        let options = entry["options"]?.listValue ?? []
        switch control.kind {
        case .range:
            control.minimum = Int(options.first?.intValue ?? 0)
            control.maximum = Int(options.dropFirst().first?.intValue ?? 255)
            control.unit = entry["unit"]?.stringValue ?? ""
            control.constraints = (entry["constraints"]?.listValue ?? []).compactMap { item in
                var rule = RangeConstraint()
                switch item["operator"]?.stringValue {
                case "<": rule.operation = .less
                case "<=": rule.operation = .lessOrEqual
                case ">": rule.operation = .greater
                case ">=": rule.operation = .greaterOrEqual
                default: return nil
                }
                guard let reference = item["reference"]?.stringValue ?? item["reference"]?[0]?.stringValue else { return nil }
                rule.reference = reference
                rule.offset = Int(item["offset"]?.intValue ?? 0)
                rule.push = item["onViolation"]?.stringValue == "push"
                return rule
            }
        case .dropdown:
            control.options = options.enumerated().compactMap { index, option in
                if let name = option.stringValue { return (name, UInt8(truncatingIfNeeded: index)) }
                if let pair = option.listValue, let name = pair.first?.stringValue, let value = pair.dropFirst().first?.intValue {
                    return (name, UInt8(truncatingIfNeeded: value))
                }
                return nil
            }
        case .toggle:
            if options.count >= 2, let off = bytes(options[0]), let on = bytes(options[1]) {
                control.off = off
                control.on = on
            }
        case .button:
            control.on = bytes(options.first) ?? [1]
        case .label, .keycode, .colour:
            break
        }
        return control
    }
}
