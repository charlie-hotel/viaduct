public enum Lighting {
    public enum Kind: Sendable {
        case backlight, underglow, rgbMatrix

        public var name: String {
            switch self {
            case .backlight: "Backlight"
            case .underglow: "Underglow"
            case .rgbMatrix: "RGB Matrix"
            }
        }
    }

    public enum Wire: Sendable {
        case channel, legacy, vialRgb
    }

    public struct Target: Sendable, Equatable {
        public var kind: Kind
        public var wire: Wire
    }

    public struct Values: Sendable, Equatable {
        public var on: Bool?
        public var effect: UInt16 = 0
        public var brightness: UInt8 = 0
        public var speed: UInt8 = 0
        public var hue: UInt8 = 0
        public var saturation: UInt8 = 0

        public init() {}
    }

    public struct UnderglowEffect: Sendable, Equatable {
        public var name: String
        public var first: UInt8
        public var count: UInt8 = 1
    }

    public struct RgbMatrixEffect: Sendable, Equatable {
        public var value: UInt16
        public var name: String
        let identifier: String
    }

    public enum Line: Sendable {
        case on, effect, brightness, speed, colour, any
    }

    public static let underglowEffects: [UnderglowEffect] = generatedUnderglow.map {
        UnderglowEffect(name: $0.0, first: $0.1, count: $0.2)
    }

    public static let viaRgbMatrixEffects: [RgbMatrixEffect] = generatedViaRgbMatrix.map {
        RgbMatrixEffect(value: $0.0, name: $0.2, identifier: $0.1)
    }

    public static let vialRgbEffects: [RgbMatrixEffect] = generatedVialRgb.map {
        RgbMatrixEffect(value: $0.0, name: $0.2, identifier: $0.1)
    }

    public static func targets(of keyboard: Keyboard) -> [Target] {
        let definition = keyboard.definition
        let usesChannels = !keyboard.report.isVial && keyboard.report.viaProtocol >= 12
        var names = Set(definition.menuIds)
        if !definition.lighting.isEmpty { names.insert(definition.lighting) }
        let wire: Wire = usesChannels ? .channel : .legacy
        var found: [Target] = []
        if names.contains("qmk_backlight") || names.contains("qmk_backlight_rgblight") { found.append(Target(kind: .backlight, wire: wire)) }
        if names.contains("qmk_rgblight") || names.contains("qmk_backlight_rgblight") { found.append(Target(kind: .underglow, wire: wire)) }
        if names.contains("vialrgb") && keyboard.report.isVial {
            found.append(Target(kind: .rgbMatrix, wire: .vialRgb))
        } else if names.contains("qmk_rgb_matrix") && usesChannels {
            found.append(Target(kind: .rgbMatrix, wire: .channel))
        }
        return found
    }

    public static func rgbMatrixEffects(_ wire: Wire) -> [RgbMatrixEffect] {
        wire == .vialRgb ? vialRgbEffects : viaRgbMatrixEffects
    }

    public static func rgbMatrixEffect(_ wire: Wire, _ value: UInt16) -> RgbMatrixEffect? {
        rgbMatrixEffects(wire).first { $0.value == value }
    }

    public struct VialRgbInfo: Sendable, Equatable {
        public var version: UInt16 = 0
        public var maxBrightness: UInt8 = 255
    }

    private enum Field {
        case brightness, effect, speed, color

        func id(_ target: Target) -> UInt8 {
            switch (target.wire, target.kind, self) {
            case (.legacy, .backlight, .brightness): 0x09
            case (.legacy, .backlight, _): 0x0A
            case (.legacy, _, .brightness): 0x80
            case (.legacy, _, .effect): 0x81
            case (.legacy, _, .speed): 0x82
            case (.legacy, _, .color): 0x83
            case (_, _, .brightness): 1
            case (_, _, .effect): 2
            case (_, _, .speed): 3
            case (_, _, .color): 4
            }
        }
    }

    private static let vialRgbInfo: UInt8 = 0x40
    private static let vialRgbMode: UInt8 = 0x41
    private static let vialRgbSupported: UInt8 = 0x42

    private static func channel(_ target: Target) -> UInt8? {
        guard target.wire == .channel else { return nil }
        switch target.kind {
        case .backlight: return Via.Channel.qmkBacklight.rawValue
        case .underglow: return Via.Channel.qmkRgbLight.rawValue
        case .rgbMatrix: return Via.Channel.qmkRgbMatrix.rawValue
        }
    }

    private static func get(_ via: ViaProtocol, _ target: Target, _ field: Field, _ length: Int) async throws -> [UInt8] {
        let bytes = try await via.customValue(channel: channel(target), valueId: field.id(target), length: length)
        guard bytes.count == length else { throw ProtocolError("The keyboard sent an empty lighting value.") }
        return bytes
    }

    private static func set(_ via: ViaProtocol, _ target: Target, _ field: Field, _ bytes: [UInt8]) async throws {
        try await via.setCustomValue(channel: channel(target), valueId: field.id(target), bytes)
    }

    public static func readVialRgbInfo(_ via: ViaProtocol) async throws -> VialRgbInfo {
        let bytes = try await via.customValue(channel: nil, valueId: vialRgbInfo, length: 3)
        guard bytes.count == 3 else { throw ProtocolError("The keyboard sent incomplete lighting information.") }
        return VialRgbInfo(version: UInt16(bytes[0]) | UInt16(bytes[1]) << 8, maxBrightness: bytes[2])
    }

    public static func readVialRgbEffects(_ via: ViaProtocol) async throws -> [UInt16] {
        var found: [UInt16] = []
        var cursor: UInt16 = 0
        while cursor < 0xFFFF {
            let reply = try await via.customReply([vialRgbSupported, UInt8(cursor & 0xFF), UInt8(cursor >> 8)])
            var reader = ByteReader(Array(reply[2...]))
            var advanced = false
            while reader.remaining >= 2 {
                let effect = reader.u16le()
                if effect != 0xFFFF, !found.contains(effect) { found.append(effect) }
                if effect > cursor { cursor = effect; advanced = true }
            }
            if !advanced { break }
        }
        return found.sorted()
    }

    private static func scaled(_ value: UInt8, from: UInt8, to: UInt8) -> UInt8 {
        guard from > 0 else { return 0 }
        return UInt8(min(Int(to), (Int(value) * Int(to) + Int(from) / 2) / Int(from)))
    }

    public static func read(_ via: ViaProtocol, _ target: Target, maxBrightness: UInt8 = 255) async throws -> Values {
        var values = Values()
        if target.wire == .vialRgb {
            let bytes = try await via.customValue(channel: nil, valueId: vialRgbMode, length: 6)
            guard bytes.count == 6 else { throw ProtocolError("The keyboard sent incomplete lighting information.") }
            values.effect = UInt16(bytes[0]) | UInt16(bytes[1]) << 8
            values.speed = bytes[2]
            values.hue = bytes[3]
            values.saturation = bytes[4]
            values.brightness = scaled(bytes[5], from: maxBrightness, to: 255)
            return values
        }
        values.brightness = try await get(via, target, .brightness, 1)[0]
        values.effect = UInt16(try await get(via, target, .effect, 1)[0])
        if target.kind != .backlight {
            values.speed = try await get(via, target, .speed, 1)[0]
            let color = try await via.customValue(channel: channel(target), valueId: Field.color.id(target), length: 2)
            guard color.count == 2 else { throw ProtocolError("The keyboard sent an incomplete color.") }
            values.hue = color[0]
            values.saturation = color[1]
        }
        return values
    }

    public static func write(_ via: ViaProtocol, _ target: Target, line: Line, _ values: Values,
                             maxBrightness: UInt8 = 255) async throws {
        if target.wire == .vialRgb {
            guard line != .on else { return }
            var bytes = [UInt8(values.effect & 0xFF), UInt8(values.effect >> 8), values.speed, values.hue, values.saturation]
            bytes.append(scaled(values.brightness, from: 255, to: maxBrightness))
            try await via.setCustomValue(channel: nil, valueId: vialRgbMode, bytes)
            return
        }
        let fields: [Field]
        switch line {
        case .on: fields = []
        case .effect: fields = [.effect]
        case .brightness: fields = [.brightness]
        case .speed: fields = target.kind == .backlight ? [] : [.speed]
        case .colour: fields = target.kind == .backlight ? [] : [.color]
        case .any: fields = target.kind == .backlight ? [.brightness, .effect] : [.brightness, .effect, .speed, .color]
        }
        for field in fields {
            switch field {
            case .brightness: try await set(via, target, field, [values.brightness])
            case .effect: try await set(via, target, field, [UInt8(truncatingIfNeeded: values.effect)])
            case .speed: try await set(via, target, field, [values.speed])
            case .color: try await set(via, target, field, [values.hue, values.saturation])
            }
        }
    }

    public static func save(_ via: ViaProtocol, _ target: Target) async throws {
        try await via.saveCustomValues(channel: channel(target))
    }
}

public enum Audio {
    public struct Values: Sendable, Equatable {
        public var on = false
        public var clicky = false
    }

    public enum Setting: UInt8, Sendable {
        case on = 1
        case clicky = 2
    }

    private static let channel = Via.Channel.qmkAudio.rawValue

    public static func read(_ via: ViaProtocol) async throws -> Values {
        let on = try await via.customValue(channel: channel, valueId: Setting.on.rawValue, length: 1)
        let clicky = try await via.customValue(channel: channel, valueId: Setting.clicky.rawValue, length: 1)
        return Values(on: on.first.map { $0 != 0 } ?? false, clicky: clicky.first.map { $0 != 0 } ?? false)
    }

    public static func write(_ via: ViaProtocol, _ setting: Setting, _ value: Bool) async throws {
        try await via.setCustomValue(channel: channel, valueId: setting.rawValue, [value ? 1 : 0])
        try await via.saveCustomValues(channel: channel)
    }

    public static func playIndication(_ via: ViaProtocol) async throws {
        try await via.setKeyboardValue(.deviceIndication, 0)
    }
}
