public typealias CustomValues = [String: [UInt8]]

public enum CustomMenuValues {
    public static let firmwareVersionName = "id_firmware_version"

    public static func width(_ control: CustomControl) -> Int {
        switch control.kind {
        case .keycode, .colour: 2
        case .range: control.maximum > 255 ? 2 : 1
        case .toggle: max(control.off.count, control.on.count)
        case .label: Via.reportSize - min(Via.reportSize - 1, 3 + control.extra.count)
        case .dropdown, .button: 1
        }
    }

    public static func rangeValue(_ control: CustomControl, _ value: [UInt8]) -> Int {
        guard let first = value.first else { return control.minimum }
        if control.maximum > 255 { return Int(first) << 8 | Int(value.dropFirst().first ?? 0) }
        return Int(first)
    }

    public static func rangeBytes(_ control: CustomControl, _ value: Int) -> [UInt8] {
        let clamped = min(max(value, 0), 0xFFFF)
        return control.maximum > 255 ? [UInt8(clamped >> 8), UInt8(clamped & 0xFF)] : [UInt8(min(clamped, 0xFF))]
    }

    public static func isToggledOn(_ control: CustomControl, _ value: [UInt8]) -> Bool {
        !control.on.isEmpty && Array(value.prefix(control.on.count)) == control.on
    }

    public static func text(of value: [UInt8]) -> String {
        String(decoding: value.prefix { $0 != 0 }, as: UTF8.self)
    }

    indirect enum Condition {
        case number(Int)
        case value(String, Int)
        case not(Condition)
        case binary(String, Condition, Condition)
    }

    struct ConditionReader {
        private let characters: [Character]
        private var at = 0
        private static let levels: [[String]] = [["||"], ["&&"], ["==", "!="], ["<", "<=", ">", ">="]]

        init(_ text: String) { characters = Array(text) }

        static func read(_ text: String) -> Condition? {
            var reader = ConditionReader(text)
            guard let condition = reader.expression(0) else { return nil }
            reader.skipBlanks()
            return reader.at == reader.characters.count ? condition : nil
        }

        private mutating func skipBlanks() {
            while at < characters.count, characters[at].isWhitespace { at += 1 }
        }

        private mutating func symbol(_ choices: [String]) -> String? {
            skipBlanks()
            for choice in choices.sorted(by: { $0.count > $1.count }) {
                let end = at + choice.count
                guard end <= characters.count, String(characters[at..<end]) == choice else { continue }
                if choice == "<" || choice == ">", end < characters.count, characters[end] == "=" { continue }
                at = end
                return choice
            }
            return nil
        }

        private mutating func expression(_ level: Int) -> Condition? {
            guard level < Self.levels.count else { return unary() }
            guard var left = expression(level + 1) else { return nil }
            while let op = symbol(Self.levels[level]) {
                guard let right = expression(level + 1) else { return nil }
                left = .binary(op, left, right)
            }
            return left
        }

        private mutating func unary() -> Condition? {
            skipBlanks()
            guard at < characters.count else { return nil }
            let character = characters[at]
            if character == "!", !(at + 1 < characters.count && characters[at + 1] == "=") {
                at += 1
                return unary().map { .not($0) }
            }
            if character == "(" {
                at += 1
                guard let inner = expression(0), symbol([")"]) != nil else { return nil }
                return inner
            }
            if character == "{" {
                at += 1
                let start = at
                while at < characters.count, characters[at].isLetter || characters[at].isNumber || characters[at] == "_" || characters[at] == "-" { at += 1 }
                let name = String(characters[start..<at])
                var index = 0
                if at < characters.count, characters[at] == "." {
                    at += 1
                    let digits = at
                    while at < characters.count, characters[at].isNumber { at += 1 }
                    guard let parsed = Int(String(characters[digits..<at])) else { return nil }
                    index = parsed
                }
                guard !name.isEmpty, at < characters.count, characters[at] == "}" else { return nil }
                at += 1
                return .value(name, index)
            }
            if character.isNumber {
                let start = at
                while at < characters.count, characters[at].isNumber { at += 1 }
                return Int(String(characters[start..<at])).map { .number($0) }
            }
            return nil
        }
    }

    private static func evaluate(_ condition: Condition, _ values: CustomValues, _ firmwareVersion: UInt32) -> Int? {
        switch condition {
        case .number(let number):
            return number
        case .value(let name, let index):
            if name == firmwareVersionName { return Int(firmwareVersion) }
            guard let bytes = values[name], index < bytes.count else { return nil }
            return Int(bytes[index])
        case .not(let inner):
            return evaluate(inner, values, firmwareVersion).map { $0 == 0 ? 1 : 0 }
        case .binary(let op, let lhs, let rhs):
            guard let left = evaluate(lhs, values, firmwareVersion), let right = evaluate(rhs, values, firmwareVersion) else { return nil }
            let outcome: Bool
            switch op {
            case "||": outcome = left != 0 || right != 0
            case "&&": outcome = left != 0 && right != 0
            case "==": outcome = left == right
            case "!=": outcome = left != right
            case "<": outcome = left < right
            case "<=": outcome = left <= right
            case ">": outcome = left > right
            default: outcome = left >= right
            }
            return outcome ? 1 : 0
        }
    }

    public static func holds(_ condition: String, _ values: CustomValues, firmwareVersion: UInt32) -> Bool {
        guard let parsed = ConditionReader.read(condition), let result = evaluate(parsed, values, firmwareVersion) else { return false }
        return result != 0
    }

    public static func allHold(_ conditions: [String], _ values: CustomValues, firmwareVersion: UInt32) -> Bool {
        conditions.allSatisfy { holds($0, values, firmwareVersion: firmwareVersion) }
    }

    public static func isReadable(_ condition: String) -> Bool {
        ConditionReader.read(condition) != nil
    }

    public static func names(in condition: String) -> [String] {
        guard let parsed = ConditionReader.read(condition) else { return [] }
        var found: [String] = []
        func walk(_ node: Condition) {
            switch node {
            case .number: break
            case .value(let name, _): if !found.contains(name) { found.append(name) }
            case .not(let inner): walk(inner)
            case .binary(_, let lhs, let rhs): walk(lhs); walk(rhs)
            }
        }
        walk(parsed)
        return found
    }

    private static func boundary(_ rule: RangeConstraint, _ reference: Int) -> Int {
        let compared = reference + rule.offset
        switch rule.operation {
        case .greater: return compared + 1
        case .less: return compared - 1
        case .greaterOrEqual, .lessOrEqual: return compared
        }
    }

    private static func breaks(_ value: Int, _ rule: RangeConstraint, _ reference: Int) -> Bool {
        let compared = reference + rule.offset
        switch rule.operation {
        case .greater: return value <= compared
        case .greaterOrEqual: return value < compared
        case .less: return value >= compared
        case .lessOrEqual: return value > compared
        }
    }

    private static func raisesFloor(_ rule: RangeConstraint) -> Bool {
        rule.operation == .greater || rule.operation == .greaterOrEqual
    }

    public static func resolveRange(_ ranges: [CustomControl], _ values: CustomValues, name: String,
                                    requested: Int) -> [String: Int] {
        let byName = Dictionary(ranges.map { ($0.name, $0) }, uniquingKeysWith: { first, _ in first })
        guard byName[name] != nil else { return [:] }
        let before = byName.compactMapValues { control in values[control.name].map { rangeValue(control, $0) } }
        var working = before
        var active: Set<String> = []

        func settle(_ id: String, _ wanted: Int, skipping: String?) {
            guard let control = byName[id] else { return }
            working[id] = min(max(wanted, control.minimum), control.maximum)
            active.insert(id)
            for rule in control.constraints {
                guard rule.reference != skipping, let reference = working[rule.reference],
                      let current = working[id], breaks(current, rule, reference) else { continue }
                if rule.push, !active.contains(rule.reference) {
                    let nudge = rule.operation == .greater ? -1 : rule.operation == .less ? 1 : 0
                    settle(rule.reference, current - rule.offset + nudge, skipping: id)
                }
                let limit = boundary(rule, working[rule.reference] ?? reference)
                working[id] = raisesFloor(rule) ? max(working[id] ?? limit, limit) : min(working[id] ?? limit, limit)
            }
            active.remove(id)
        }

        settle(name, requested, skipping: nil)
        return working.filter { before[$0.key] != $0.value }
    }

    public static func rangeBounds(_ control: CustomControl, _ ranges: [CustomControl], _ values: CustomValues) -> (Int, Int) {
        var low = control.minimum
        var high = control.maximum
        for rule in control.constraints {
            guard let other = ranges.first(where: { $0.name == rule.reference }), let bytes = values[other.name] else { continue }
            let limit = boundary(rule, rangeValue(other, bytes))
            if raisesFloor(rule) { low = max(low, limit) } else { high = min(high, limit) }
        }
        return (low, high)
    }

    public static func read(_ via: ViaProtocol, _ control: CustomControl) async throws -> [UInt8] {
        try await via.customValue(channel: control.channel, valueId: control.valueId, arguments: control.extra, length: width(control))
    }

    public static func write(_ via: ViaProtocol, _ control: CustomControl, _ value: [UInt8]) async throws {
        try await via.setCustomValue(channel: control.channel, valueId: control.valueId, control.extra + value)
    }
}
