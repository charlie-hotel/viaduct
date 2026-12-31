public enum Qmk {
    public enum KeycodeVersion: UInt8, Sendable, Comparable, CaseIterable {
        case legacy = 1
        case legacyVia10
        case v0_0_1
        case v0_0_2
        case v0_0_3
        case v0_0_4
        case v0_0_5
        case v0_0_6
        case v0_0_7
        case v0_0_8
        case v0_0_9
        case never = 0xFF

        public static let latest: KeycodeVersion = .v0_0_9

        public static func < (lhs: KeycodeVersion, rhs: KeycodeVersion) -> Bool { lhs.rawValue < rhs.rawValue }

        public var isLegacy: Bool { self < .v0_0_1 }

        public var name: String {
            switch self {
            case .legacy: "before 0.0.1"
            case .legacyVia10: "before 0.0.1, VIA protocol 10"
            case .never: "?"
            default: "0.0.\(rawValue - KeycodeVersion.v0_0_1.rawValue + 1)"
            }
        }

        public init?(bcd: UInt32) {
            let digits = (0..<8).map { (bcd >> (4 * $0)) & 0xF }
            guard digits.allSatisfy({ $0 <= 9 }), bcd >> 16 == 0 else { return nil }
            let patch = digits[0] + digits[1] * 10 + digits[2] * 100 + digits[3] * 1000
            guard patch >= 1, let found = KeycodeVersion(rawValue: KeycodeVersion.v0_0_1.rawValue + UInt8(truncatingIfNeeded: patch - 1)),
                  found <= .latest else { return nil }
            self = found
        }
    }

    public struct KeycodeEntry: Sendable {
        public let value: UInt16
        public let since: KeycodeVersion
        public let removedIn: KeycodeVersion
        public let name: String
        public let group: String
        public let label: String
        let aliases: [String]

        init(_ value: UInt16, _ since: KeycodeVersion, _ removedIn: KeycodeVersion, _ names: [String], _ group: String, _ label: String) {
            self.value = value
            self.since = since
            self.removedIn = removedIn
            name = names[0]
            aliases = Array(names.dropFirst())
            self.group = group
            self.label = label
        }

        public func exists(in version: KeycodeVersion) -> Bool { since <= version && version < removedIn }
    }

    struct KeycodeRange: Sendable {
        let version: KeycodeVersion
        let name: String
        let first: UInt16
        let last: UInt16

        init(_ version: KeycodeVersion, _ name: String, _ first: UInt16, _ last: UInt16) {
            self.version = version
            self.name = name
            self.first = first
            self.last = last
        }

        func holds(_ value: UInt16) -> Bool { (first...last).contains(value) }
    }

    public static var keycodes: [KeycodeEntry] { generatedEntries }

    private struct Index: Sendable {
        var byValue: [UInt16: [Int]] = [:]
        var byName: [String: [Int]] = [:]
        var ranges: [KeycodeVersion: [String: KeycodeRange]] = [:]
    }

    private static let index: Index = {
        var index = Index()
        for (position, entry) in generatedEntries.enumerated() {
            index.byValue[entry.value, default: []].append(position)
            for name in [entry.name] + entry.aliases {
                index.byName[name, default: []].append(position)
            }
        }
        for range in generatedRanges {
            index.ranges[range.version, default: [:]][range.name] = range
        }
        return index
    }()

    public static func find(_ value: UInt16, version: KeycodeVersion) -> KeycodeEntry? {
        index.byValue[value]?.lazy.map { generatedEntries[$0] }.first { $0.exists(in: version) }
    }

    public static func find(name: String, version: KeycodeVersion) -> KeycodeEntry? {
        index.byName[name]?.lazy.map { generatedEntries[$0] }.first { $0.exists(in: version) }
    }

    static func range(_ name: String, _ version: KeycodeVersion) -> KeycodeRange? {
        index.ranges[version]?[name]
    }
}
