import Foundation

public indirect enum JSONTree: Sendable, Equatable {
    case null
    case flag(Bool)
    case integer(Int64)
    case large(UInt64)
    case real(Double)
    case text(String)
    case list([JSONTree])
    case map([String: JSONTree])

    public static func decode(_ bytes: [UInt8]) throws -> JSONTree {
        let object: Any
        do {
            object = try JSONSerialization.jsonObject(with: Data(bytes), options: [.fragmentsAllowed])
        } catch {
            throw ProtocolError("The JSON can’t be read. \(error.localizedDescription)")
        }
        return JSONTree(foundation: object)
    }

    public static func decode(_ text: String) throws -> JSONTree { try decode(Array(text.utf8)) }

    init(foundation object: Any) {
        switch object {
        case let number as NSNumber:
            if CFGetTypeID(number) == CFBooleanGetTypeID() {
                self = .flag(number.boolValue)
            } else if CFNumberIsFloatType(number) {
                let value = number.doubleValue
                if value.rounded() == value, abs(value) < 9.0e15 { self = .integer(Int64(value)) } else { self = .real(value) }
            } else if number.compare(NSNumber(value: Int64.max)) == .orderedDescending {
                self = .large(number.uint64Value)
            } else {
                self = .integer(number.int64Value)
            }
        case let text as String: self = .text(text)
        case let array as [Any]: self = .list(array.map(JSONTree.init(foundation:)))
        case let dictionary as [String: Any]: self = .map(dictionary.mapValues(JSONTree.init(foundation:)))
        default: self = .null
        }
    }

    public subscript(key: String) -> JSONTree? {
        if case .map(let members) = self { return members[key] }
        return nil
    }

    public subscript(index: Int) -> JSONTree? {
        if case .list(let items) = self, items.indices.contains(index) { return items[index] }
        return nil
    }

    public var isMap: Bool { if case .map = self { true } else { false } }
    public var isList: Bool { if case .list = self { true } else { false } }
    public var isNull: Bool { self == .null }

    public var stringValue: String? { if case .text(let value) = self { value } else { nil } }
    public var boolValue: Bool? { if case .flag(let value) = self { value } else { nil } }
    public var listValue: [JSONTree]? { if case .list(let value) = self { value } else { nil } }
    public var mapValue: [String: JSONTree]? { if case .map(let value) = self { value } else { nil } }

    public var intValue: Int64? {
        switch self {
        case .integer(let value): value
        case .large(let value): value <= UInt64(Int64.max) ? Int64(value) : nil
        default: nil
        }
    }

    public var unsignedValue: UInt64? {
        switch self {
        case .integer(let value): value >= 0 ? UInt64(value) : nil
        case .large(let value): value
        default: nil
        }
    }

    public var doubleValue: Double? {
        switch self {
        case .integer(let value): Double(value)
        case .large(let value): Double(value)
        case .real(let value): value
        default: nil
        }
    }

    var foundation: Any {
        switch self {
        case .null: NSNull()
        case .flag(let value): value
        case .integer(let value): value
        case .large(let value): value
        case .real(let value): value
        case .text(let value): value
        case .list(let items): items.map(\.foundation)
        case .map(let members): members.mapValues(\.foundation)
        }
    }

    public func encoded(pretty: Bool = false) -> String {
        var options: JSONSerialization.WritingOptions = [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes]
        if pretty { options.insert(.prettyPrinted) }
        guard let data = try? JSONSerialization.data(withJSONObject: foundation, options: options) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }
}
