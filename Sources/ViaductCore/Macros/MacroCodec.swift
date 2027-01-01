public enum MacroFormat: Sendable {
    case unprefixed, via, vialBasic, vialExtended

    public init(report: BoardReport) {
        guard report.isVial else { self = report.viaProtocol >= 11 ? .via : .unprefixed; return }
        switch report.vialProtocol {
        case ..<2: self = .unprefixed
        case ..<5: self = .vialBasic
        default: self = .vialExtended
        }
    }

    public var hasWaits: Bool { longestWait > 0 }
    public var holdsAnyKeycode: Bool { self == .vialExtended }

    public var longestWait: UInt32 {
        switch self {
        case .unprefixed: 0
        case .via: 9999
        case .vialBasic, .vialExtended: 254 + 254 * 255
        }
    }

    var prefixed: Bool { self != .unprefixed }
}

public struct MacroAction: Sendable, Equatable {
    public enum Kind: Sendable {
        case character, tap, press, release, wait
    }

    public var kind: Kind
    public var value: UInt32

    public init(_ kind: Kind, _ value: UInt32) {
        self.kind = kind
        self.value = value
    }
}

public enum MacroCodec {
    private static let prefix: UInt8 = 1
    private static let tapCode: UInt8 = 1
    private static let downCode: UInt8 = 2
    private static let upCode: UInt8 = 3
    private static let delayCode: UInt8 = 4
    private static let wideOffset: UInt8 = 4

    private static func kind(_ code: UInt8) -> MacroAction.Kind? {
        switch code {
        case tapCode: .tap
        case downCode: .press
        case upCode: .release
        default: nil
        }
    }

    private static func code(_ kind: MacroAction.Kind) -> UInt8 {
        switch kind {
        case .tap: tapCode
        case .press: downCode
        default: upCode
        }
    }

    public static func macrosEnd(_ bytes: [UInt8], count: Int) -> Int? {
        guard count > 0 else { return 0 }
        var seen = 0
        for (index, byte) in bytes.enumerated() where byte == 0 {
            seen += 1
            if seen == count { return index + 1 }
        }
        return nil
    }

    private static func parse(_ bytes: ArraySlice<UInt8>, _ format: MacroFormat) -> [MacroAction] {
        var actions: [MacroAction] = []
        var text: [UInt8] = []
        func flush() {
            guard !text.isEmpty else { return }
            actions += text.map { MacroAction(.character, UInt32($0)) }
            text = []
        }
        var at = bytes.startIndex
        func byte(_ offset: Int) -> UInt8? { at + offset < bytes.endIndex ? bytes[at + offset] : nil }
        while at < bytes.endIndex {
            let first = bytes[at]
            if !format.prefixed {
                if let kind = kind(first) {
                    guard let key = byte(1) else { break }
                    flush()
                    actions.append(MacroAction(kind, UInt32(key)))
                    at += 2
                    continue
                }
            } else if first == prefix {
                guard let action = byte(1) else { break }
                flush()
                if let kind = kind(action) {
                    guard let key = byte(2) else { break }
                    actions.append(MacroAction(kind, UInt32(key)))
                    at += 3
                } else if format.holdsAnyKeycode, action > wideOffset, let kind = kind(action - wideOffset) {
                    guard let low = byte(2), let high = byte(3) else { break }
                    var key = UInt16(low) | UInt16(high) << 8
                    if key > 0xFF00 { key = (key & 0xFF) << 8 }
                    actions.append(MacroAction(kind, UInt32(key)))
                    at += 4
                } else if action == delayCode, format == .via {
                    var cursor = at + 2
                    var milliseconds: UInt32 = 0
                    while cursor < bytes.endIndex, (UInt8(ascii: "0")...UInt8(ascii: "9")).contains(bytes[cursor]) {
                        milliseconds = milliseconds &* 10 &+ UInt32(bytes[cursor] - UInt8(ascii: "0"))
                        cursor += 1
                    }
                    cursor = min(cursor + 1, bytes.endIndex)
                    actions.append(MacroAction(.wait, milliseconds))
                    at = cursor
                } else if action == delayCode {
                    guard let low = byte(2), let high = byte(3) else { break }
                    actions.append(MacroAction(.wait, UInt32(low &- 1) + UInt32(high &- 1) * 255))
                    at += 4
                } else {
                    at += 2
                }
                continue
            }
            text.append(first)
            at += 1
        }
        flush()
        return actions
    }

    public static func decode(_ bytes: [UInt8], count: Int, format: MacroFormat) -> [[MacroAction]] {
        var macros: [[MacroAction]] = []
        var start = bytes.startIndex
        while macros.count < count {
            guard start < bytes.endIndex else { macros.append([]); continue }
            let end = bytes[start...].firstIndex(of: 0) ?? bytes.endIndex
            macros.append(parse(bytes[start..<end], format))
            start = min(end + 1, bytes.endIndex)
        }
        return macros
    }

    private static func bytes(of action: MacroAction, format: MacroFormat) -> [UInt8]? {
        switch action.kind {
        case .character:
            guard action.value <= 0xFF, action.value > UInt32(format.prefixed ? prefix : upCode) else { return nil }
            return [UInt8(action.value)]
        case .tap, .press, .release:
            guard action.value != 0 else { return nil }
            let lead: [UInt8] = format.prefixed ? [prefix] : []
            if action.value <= 0xFF { return lead + [code(action.kind), UInt8(action.value)] }
            guard format.holdsAnyKeycode, action.value <= 0xFFFF else { return nil }
            var key = UInt16(action.value)
            if key & 0xFF == 0 { key = 0xFF00 | key >> 8 }
            return lead + [code(action.kind) + wideOffset, UInt8(key & 0xFF), UInt8(key >> 8)]
        case .wait:
            guard format.hasWaits, action.value <= format.longestWait else { return nil }
            if format == .via { return [prefix, delayCode] + Array(String(action.value).utf8) + [UInt8(ascii: "|")] }
            return [prefix, delayCode, UInt8(action.value % 255 + 1), UInt8(action.value / 255 + 1)]
        }
    }

    public static func size(of action: MacroAction, format: MacroFormat) -> Int? {
        bytes(of: action, format: format)?.count
    }

    public static func encode(_ macros: [[MacroAction]], format: MacroFormat) throws -> [UInt8] {
        var output: [UInt8] = []
        for (index, macro) in macros.enumerated() {
            for action in macro {
                guard let piece = bytes(of: action, format: format) else {
                    let what = switch action.kind {
                    case .character: "a character"
                    case .wait: "a wait"
                    default: "a key"
                    }
                    throw InvalidArgumentError("Macro \(index) contains \(what), which this keyboard’s firmware can’t store.")
                }
                output += piece
            }
            output.append(0)
        }
        return output
    }

    public static func byteCount(of actions: [MacroAction], format: MacroFormat) -> Int {
        actions.reduce(1) { $0 + (size(of: $1, format: format) ?? 0) }
    }
}
