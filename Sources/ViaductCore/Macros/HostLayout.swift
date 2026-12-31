import Carbon
import Foundation

public struct HostLegend: Sendable, Equatable {
    public var plain: String
    public var shifted: String
    public var altgr: String
    public var shiftAltgr: String
    public var dead: UInt8

    public init(_ plain: String, _ shifted: String, _ altgr: String = "", _ shiftAltgr: String = "", dead: UInt8 = 0) {
        self.plain = plain
        self.shifted = shifted
        self.altgr = altgr
        self.shiftAltgr = shiftAltgr
        self.dead = dead
    }

    func text(level: UInt8) -> String {
        switch level {
        case 0: plain
        case 1: shifted
        case 2: altgr
        default: shiftAltgr
        }
    }

    func isDead(level: UInt8) -> Bool { dead & (1 << level) != 0 }
}

public struct HostStroke: Sendable, Hashable {
    public var key: String
    public var level: UInt8

    public init(_ key: String, _ level: UInt8 = 0) {
        self.key = key
        self.level = level
    }
}

public struct HostLayout: Sendable, Equatable {
    public var id: String
    public var name: String
    public var legends: [String: HostLegend]
    var composed: [UInt32: [HostStroke]] = [:]

    var typesLikeUS: Bool {
        HostLayout.us.legends.allSatisfy { key, legend in
            legends[key].map { $0.plain == legend.plain && $0.shifted == legend.shifted && $0.dead & 0b11 == 0 } ?? false
        }
    }

    public init(id: String, name: String, legends: [String: HostLegend]) {
        self.id = id
        self.name = name
        self.legends = legends
    }

    private static let usPairs: [(String, String, String)] = [
        ("KC_1", "1", "!"), ("KC_2", "2", "@"), ("KC_3", "3", "#"), ("KC_4", "4", "$"), ("KC_5", "5", "%"),
        ("KC_6", "6", "^"), ("KC_7", "7", "&"), ("KC_8", "8", "*"), ("KC_9", "9", "("), ("KC_0", "0", ")"),
        ("KC_MINS", "-", "_"), ("KC_EQL", "=", "+"), ("KC_LBRC", "[", "{"), ("KC_RBRC", "]", "}"),
        ("KC_BSLS", "\\", "|"), ("KC_SCLN", ";", ":"), ("KC_QUOT", "'", "\""), ("KC_GRV", "`", "~"),
        ("KC_COMM", ",", "<"), ("KC_DOT", ".", ">"), ("KC_SLSH", "/", "?"),
    ]

    public static let us: HostLayout = {
        var legends: [String: HostLegend] = [:]
        for letter in "abcdefghijklmnopqrstuvwxyz" {
            legends["KC_" + letter.uppercased()] = HostLegend(String(letter), letter.uppercased())
        }
        for (key, plain, shifted) in usPairs { legends[key] = HostLegend(plain, shifted) }
        return HostLayout(id: "us", name: "US", legends: legends)
    }()

    static let macKeys: [(String, Int)] = [
        ("KC_A", kVK_ANSI_A), ("KC_B", kVK_ANSI_B), ("KC_C", kVK_ANSI_C), ("KC_D", kVK_ANSI_D), ("KC_E", kVK_ANSI_E),
        ("KC_F", kVK_ANSI_F), ("KC_G", kVK_ANSI_G), ("KC_H", kVK_ANSI_H), ("KC_I", kVK_ANSI_I), ("KC_J", kVK_ANSI_J),
        ("KC_K", kVK_ANSI_K), ("KC_L", kVK_ANSI_L), ("KC_M", kVK_ANSI_M), ("KC_N", kVK_ANSI_N), ("KC_O", kVK_ANSI_O),
        ("KC_P", kVK_ANSI_P), ("KC_Q", kVK_ANSI_Q), ("KC_R", kVK_ANSI_R), ("KC_S", kVK_ANSI_S), ("KC_T", kVK_ANSI_T),
        ("KC_U", kVK_ANSI_U), ("KC_V", kVK_ANSI_V), ("KC_W", kVK_ANSI_W), ("KC_X", kVK_ANSI_X), ("KC_Y", kVK_ANSI_Y),
        ("KC_Z", kVK_ANSI_Z), ("KC_1", kVK_ANSI_1), ("KC_2", kVK_ANSI_2), ("KC_3", kVK_ANSI_3), ("KC_4", kVK_ANSI_4),
        ("KC_5", kVK_ANSI_5), ("KC_6", kVK_ANSI_6), ("KC_7", kVK_ANSI_7), ("KC_8", kVK_ANSI_8), ("KC_9", kVK_ANSI_9),
        ("KC_0", kVK_ANSI_0), ("KC_MINS", kVK_ANSI_Minus), ("KC_EQL", kVK_ANSI_Equal), ("KC_LBRC", kVK_ANSI_LeftBracket),
        ("KC_RBRC", kVK_ANSI_RightBracket), ("KC_BSLS", kVK_ANSI_Backslash), ("KC_SCLN", kVK_ANSI_Semicolon),
        ("KC_QUOT", kVK_ANSI_Quote), ("KC_GRV", kVK_ANSI_Grave), ("KC_COMM", kVK_ANSI_Comma), ("KC_DOT", kVK_ANSI_Period),
        ("KC_SLSH", kVK_ANSI_Slash), ("KC_NUHS", kVK_ANSI_Backslash), ("KC_NUBS", kVK_ISO_Section), ("KC_INT1", kVK_JIS_Underscore), ("KC_INT3", kVK_JIS_Yen),
    ]

    public static func current() -> HostLayout? {
        guard let source = TISCopyCurrentKeyboardLayoutInputSource()?.takeRetainedValue() else { return nil }
        return from(source)
    }

    public static func from(_ source: TISInputSource) -> HostLayout? {
        func property(_ key: CFString) -> UnsafeMutableRawPointer? { TISGetInputSourceProperty(source, key) }
        guard let raw = property(kTISPropertyUnicodeKeyLayoutData) else { return nil }
        let data = Unmanaged<CFData>.fromOpaque(raw).takeUnretainedValue() as Data
        let identifier = property(kTISPropertyInputSourceID).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? ""
        let title = property(kTISPropertyLocalizedName).map { Unmanaged<CFString>.fromOpaque($0).takeUnretainedValue() as String } ?? identifier
        let modifiers: [UInt32] = [0, UInt32(shiftKey >> 8), UInt32(optionKey >> 8), UInt32((shiftKey | optionKey) >> 8)]

        return data.withUnsafeBytes { buffer -> HostLayout? in
            guard let base = buffer.baseAddress?.assumingMemoryBound(to: UCKeyboardLayout.self) else { return nil }
            func translate(_ key: Int, _ modifier: UInt32, _ state: inout UInt32) -> String {
                var length = 0
                var characters = [UniChar](repeating: 0, count: 8)
                let status = UCKeyTranslate(base, UInt16(key), UInt16(kUCKeyActionDown), modifier, UInt32(LMGetKbdType()),
                                            0, &state, characters.count, &length, &characters)
                return status == noErr ? String(utf16CodeUnits: characters, count: length) : ""
            }
            var legends: [String: HostLegend] = [:]
            var deadStates: [(HostStroke, UInt32)] = []
            for (name, code) in macKeys {
                var texts: [String] = []
                var dead: UInt8 = 0
                for (level, modifier) in modifiers.enumerated() {
                    var state: UInt32 = 0
                    var text = translate(code, modifier, &state)
                    if state != 0 {
                        dead |= 1 << UInt8(level)
                        deadStates.append((HostStroke(name, UInt8(level)), state))
                        var follow = state
                        text = translate(kVK_Space, 0, &follow)
                    }
                    texts.append(text.unicodeScalars.allSatisfy { $0.properties.generalCategory != .control } ? text : "")
                }
                legends[name] = HostLegend(texts[0], texts[1], texts[2], texts[3], dead: dead)
            }
            var layout = HostLayout(id: identifier, name: title, legends: legends)
            for (deadStroke, state) in deadStates {
                for (name, code) in [("KC_SPC", kVK_Space)] + macKeys {
                    for (level, modifier) in modifiers.enumerated() where name != "KC_SPC" || level == 0 {
                        var follow = state
                        let text = translate(code, modifier, &follow)
                        guard text.unicodeScalars.count == 1, let scalar = text.unicodeScalars.first,
                              scalar.properties.generalCategory != .control,
                              layout.composed[scalar.value] == nil, HostTyping.direct(scalar, layout) == nil else { continue }
                        layout.composed[scalar.value] = [deadStroke, HostStroke(name, UInt8(level))]
                    }
                }
            }
            return layout
        }
    }
}

public enum HostTyping {
    public static let shiftLevel: UInt8 = 1
    public static let altGrLevel: UInt8 = 2

    static let fixedKeys: [UInt32: String] = [0x20: "KC_SPC", 0x0A: "KC_ENT", 0x09: "KC_TAB", 0x08: "KC_BSPC", 0x1B: "KC_ESC", 0x7F: "KC_DEL"]

    static func direct(_ target: Unicode.Scalar, _ layout: HostLayout) -> HostStroke? {
        if let key = fixedKeys[target.value] { return HostStroke(key) }
        let wanted = String(target)
        let known = HostLayout.macKeys.map(\.0)
        let order = known.filter { layout.legends[$0] != nil } + layout.legends.keys.filter { !known.contains($0) }.sorted()
        for level in UInt8(0)...3 {
            for name in order {
                guard let legend = layout.legends[name], !legend.isDead(level: level), legend.text(level: level) == wanted else { continue }
                return HostStroke(name, level)
            }
        }
        return nil
    }

    public static func strokes(of target: Unicode.Scalar, _ layout: HostLayout) -> [HostStroke]? {
        if let stroke = direct(target, layout) { return [stroke] }
        return layout.composed[target.value]
    }

    public static func typed(by strokes: [HostStroke], _ layout: HostLayout) -> Unicode.Scalar? {
        if strokes.count == 1, strokes[0].level == 0, let fixed = fixedKeys.first(where: { $0.value == strokes[0].key }) {
            return Unicode.Scalar(fixed.key)
        }
        if strokes.count == 1, let legend = layout.legends[strokes[0].key], !legend.isDead(level: strokes[0].level),
           let scalar = legend.text(level: strokes[0].level).unicodeScalars.first,
           legend.text(level: strokes[0].level).unicodeScalars.count == 1 {
            return scalar
        }
        return layout.composed.first { $0.value == strokes }.flatMap { Unicode.Scalar($0.key) }
    }
}
