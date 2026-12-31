public enum Vial {
    public enum Command: UInt8, Sendable {
        case getKeyboardId = 0x00
        case getSize = 0x01
        case getDefinition = 0x02
        case getEncoder = 0x03
        case setEncoder = 0x04
        case getUnlockStatus = 0x05
        case unlockStart = 0x06
        case unlockPoll = 0x07
        case lock = 0x08
        case qmkSettingsQuery = 0x09
        case qmkSettingsGet = 0x0A
        case qmkSettingsSet = 0x0B
        case qmkSettingsReset = 0x0C
        case dynamicEntryOp = 0x0D
    }

    public enum DynamicEntry: UInt8, Sendable {
        case getNumberOfEntries = 0x00
        case tapDanceGet = 0x01
        case tapDanceSet = 0x02
        case comboGet = 0x03
        case comboSet = 0x04
        case keyOverrideGet = 0x05
        case keyOverrideSet = 0x06
        case altRepeatKeyGet = 0x07
        case altRepeatKeySet = 0x08
    }

    public static let unlockSteps: UInt8 = 50

    public struct Identity: Sendable, Equatable {
        public var protocolVersion: UInt32
        public var keyboardUid: UInt64
        public var supportsVialRgb: Bool
    }

    public struct EntryCounts: Sendable, Equatable {
        public var tapDance: UInt8 = 0
        public var combo: UInt8 = 0
        public var keyOverride: UInt8 = 0
        public var altRepeatKey: UInt8 = 0
        public var capsWord = false
        public var layerLock = false
    }

    public struct TapDanceEntry: Sendable, Equatable {
        public var onTap: UInt16 = 0
        public var onHold: UInt16 = 0
        public var onDoubleTap: UInt16 = 0
        public var onTapHold: UInt16 = 0
        public var tappingTerm: UInt16 = 0

        public init(onTap: UInt16 = 0, onHold: UInt16 = 0, onDoubleTap: UInt16 = 0, onTapHold: UInt16 = 0, tappingTerm: UInt16 = 0) {
            self.onTap = onTap
            self.onHold = onHold
            self.onDoubleTap = onDoubleTap
            self.onTapHold = onTapHold
            self.tappingTerm = tappingTerm
        }
    }

    public struct ComboEntry: Sendable, Equatable {
        public var inputs: [UInt16] = [0, 0, 0, 0]
        public var output: UInt16 = 0

        public init(inputs: [UInt16] = [0, 0, 0, 0], output: UInt16 = 0) {
            self.inputs = inputs
            self.output = output
        }
    }

    public struct KeyOverrideEntry: Sendable, Equatable {
        public var trigger: UInt16 = 0
        public var replacement: UInt16 = 0
        public var layers: UInt16 = 0
        public var triggerMods: UInt8 = 0
        public var negativeModMask: UInt8 = 0
        public var suppressedMods: UInt8 = 0
        public var options: UInt8 = 0

        public init(trigger: UInt16 = 0, replacement: UInt16 = 0, layers: UInt16 = 0, triggerMods: UInt8 = 0,
                    negativeModMask: UInt8 = 0, suppressedMods: UInt8 = 0, options: UInt8 = 0) {
            self.trigger = trigger
            self.replacement = replacement
            self.layers = layers
            self.triggerMods = triggerMods
            self.negativeModMask = negativeModMask
            self.suppressedMods = suppressedMods
            self.options = options
        }
    }

    public struct AltRepeatKeyEntry: Sendable, Equatable {
        public var keycode: UInt16 = 0
        public var altKeycode: UInt16 = 0
        public var allowedMods: UInt8 = 0
        public var options: UInt8 = 0

        public init(keycode: UInt16 = 0, altKeycode: UInt16 = 0, allowedMods: UInt8 = 0, options: UInt8 = 0) {
            self.keycode = keycode
            self.altKeycode = altKeycode
            self.allowedMods = allowedMods
            self.options = options
        }
    }

    public struct UnlockStatus: Sendable, Equatable {
        public var unlocked = false
        public var inProgress = false
        public var unlockKeys: [(row: UInt8, column: UInt8)] = []

        public static func == (lhs: UnlockStatus, rhs: UnlockStatus) -> Bool {
            lhs.unlocked == rhs.unlocked && lhs.inProgress == rhs.inProgress
                && lhs.unlockKeys.map { [$0.row, $0.column] } == rhs.unlockKeys.map { [$0.row, $0.column] }
        }
    }

    public struct UnlockProgress: Sendable, Equatable {
        public var unlocked = false
        public var inProgress = false
        public var countdown: UInt8 = 0
    }

    public struct EncoderPair: Sendable, Equatable {
        public var counterClockwise: UInt16
        public var clockwise: UInt16
    }
}

public final class VialProtocol: ViaProtocol, @unchecked Sendable {
    private static let definitionLimit: UInt32 = 4 << 20

    private func vial(_ command: Vial.Command, _ arguments: [UInt8] = []) async throws -> [UInt8] {
        let sent = Self.frame([Via.Command.vialPrefix.rawValue, command.rawValue] + arguments)
        let reply = try await channel.request(sent, isReply: nil)
        guard reply.count >= Via.reportSize else { throw ProtocolError("The keyboard sent an incomplete reply.") }
        return reply
    }

    private func entry(_ op: Vial.DynamicEntry, _ arguments: [UInt8] = []) async throws -> [UInt8] {
        try await vial(.dynamicEntryOp, [op.rawValue] + arguments)
    }

    public func detect() async throws -> Vial.Identity? {
        let sent = Self.frame([Via.Command.vialPrefix.rawValue, Vial.Command.getKeyboardId.rawValue])
        let reply = try await channel.request(sent, isReply: nil)
        guard reply.count >= 13, reply[0] != Via.Command.unhandled.rawValue, Array(reply.prefix(2)) != Array(sent.prefix(2)) else { return nil }
        var reader = ByteReader(reply)
        let version = reader.u32le()
        let uid = UInt64(reader.u32le()) | UInt64(reader.u32le()) << 32
        return Vial.Identity(protocolVersion: version, keyboardUid: uid, supportsVialRgb: reply[12] & 1 != 0)
    }

    public func definitionSize() async throws -> UInt32 {
        var reader = ByteReader(try await vial(.getSize))
        return reader.u32le()
    }

    public func downloadDefinition() async throws -> [UInt8] {
        let size = try await definitionSize()
        guard size <= Self.definitionLimit else { throw ProtocolError("The keyboard reported a definition too large to download.") }
        var collected: [UInt8] = []
        var page: UInt16 = 0
        while collected.count < Int(size) {
            var writer = ByteWriter()
            writer.u16le(page)
            let reply = try await vial(.getDefinition, writer.bytes)
            collected += reply.prefix(Int(size) - collected.count)
            page &+= 1
        }
        return collected
    }

    public func entryCounts() async throws -> Vial.EntryCounts {
        let reply = try await entry(.getNumberOfEntries)
        let features = reply[Via.reportSize - 1]
        return Vial.EntryCounts(tapDance: reply[0], combo: reply[1], keyOverride: reply[2], altRepeatKey: reply[3],
                                capsWord: features & 0x01 != 0, layerLock: features & 0x02 != 0)
    }

    private func fetch(_ op: Vial.DynamicEntry, _ index: UInt8, _ what: String) async throws -> ByteReader {
        let reply = try await entry(op, [index])
        guard reply[0] == 0 else { throw ProtocolError("This keyboard has no \(what) \(index).") }
        return ByteReader(reply, at: 1)
    }

    private func store(_ op: Vial.DynamicEntry, _ index: UInt8, _ body: ByteWriter) async throws {
        _ = try await entry(op, [index] + body.bytes)
    }

    public func tapDance(_ index: UInt8) async throws -> Vial.TapDanceEntry {
        var reader = try await fetch(.tapDanceGet, index, "tap dance")
        return Vial.TapDanceEntry(onTap: reader.u16le(), onHold: reader.u16le(), onDoubleTap: reader.u16le(),
                                  onTapHold: reader.u16le(), tappingTerm: reader.u16le())
    }

    public func setTapDance(_ index: UInt8, _ entry: Vial.TapDanceEntry) async throws {
        var writer = ByteWriter()
        [entry.onTap, entry.onHold, entry.onDoubleTap, entry.onTapHold, entry.tappingTerm].forEach { writer.u16le($0) }
        try await store(.tapDanceSet, index, writer)
    }

    public func combo(_ index: UInt8) async throws -> Vial.ComboEntry {
        var reader = try await fetch(.comboGet, index, "combo")
        let inputs = (0..<4).map { _ in reader.u16le() }
        return Vial.ComboEntry(inputs: inputs, output: reader.u16le())
    }

    public func setCombo(_ index: UInt8, _ entry: Vial.ComboEntry) async throws {
        var writer = ByteWriter()
        (entry.inputs + [UInt16](repeating: 0, count: 4)).prefix(4).forEach { writer.u16le($0) }
        writer.u16le(entry.output)
        try await store(.comboSet, index, writer)
    }

    public func keyOverride(_ index: UInt8) async throws -> Vial.KeyOverrideEntry {
        var reader = try await fetch(.keyOverrideGet, index, "key override")
        return Vial.KeyOverrideEntry(trigger: reader.u16le(), replacement: reader.u16le(), layers: reader.u16le(),
                                     triggerMods: reader.u8(), negativeModMask: reader.u8(), suppressedMods: reader.u8(),
                                     options: reader.u8())
    }

    public func setKeyOverride(_ index: UInt8, _ entry: Vial.KeyOverrideEntry) async throws {
        var writer = ByteWriter()
        writer.u16le(entry.trigger)
        writer.u16le(entry.replacement)
        writer.u16le(entry.layers)
        [entry.triggerMods, entry.negativeModMask, entry.suppressedMods, entry.options].forEach { writer.u8($0) }
        try await store(.keyOverrideSet, index, writer)
    }

    public func altRepeatKey(_ index: UInt8) async throws -> Vial.AltRepeatKeyEntry {
        var reader = try await fetch(.altRepeatKeyGet, index, "alt repeat key")
        return Vial.AltRepeatKeyEntry(keycode: reader.u16le(), altKeycode: reader.u16le(), allowedMods: reader.u8(), options: reader.u8())
    }

    public func setAltRepeatKey(_ index: UInt8, _ entry: Vial.AltRepeatKeyEntry) async throws {
        var writer = ByteWriter()
        writer.u16le(entry.keycode)
        writer.u16le(entry.altKeycode)
        writer.u8(entry.allowedMods)
        writer.u8(entry.options)
        try await store(.altRepeatKeySet, index, writer)
    }

    public func qmkSetting(_ id: UInt16, width: Int) async throws -> UInt32 {
        var writer = ByteWriter()
        writer.u16le(id)
        let reply = try await vial(.qmkSettingsGet, writer.bytes)
        guard reply[0] == 0 else { throw ProtocolError("This keyboard has no QMK setting \(id).") }
        return reply[1..<(1 + min(width, 4))].reversed().reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
    }

    public func setQmkSetting(_ id: UInt16, _ value: UInt32) async throws {
        var writer = ByteWriter()
        writer.u16le(id)
        let width = QmkSetting.width(id)
        for shift in stride(from: 0, to: width * 8, by: 8) { writer.u8(UInt8(truncatingIfNeeded: value >> UInt32(shift))) }
        let reply = try await vial(.qmkSettingsSet, writer.bytes)
        guard reply[0] == 0 else { throw ProtocolError("The keyboard refused QMK setting \(id).") }
    }

    public func queryQmkSettings(after: UInt16) async throws -> [UInt16] {
        var writer = ByteWriter()
        writer.u16le(after)
        var reader = ByteReader(try await vial(.qmkSettingsQuery, writer.bytes))
        var found: [UInt16] = []
        while reader.remaining >= 2 {
            let id = reader.u16le()
            if id == 0xFFFF { break }
            found.append(id)
        }
        return found
    }

    public func listQmkSettings() async throws -> [UInt16] {
        var all: [UInt16] = []
        var cursor: UInt16 = 0
        while cursor != 0xFFFF {
            var reader = ByteReader(try await vial(.qmkSettingsQuery, [UInt8(cursor & 0xFF), UInt8(cursor >> 8)]))
            var advanced = false
            while reader.remaining >= 2 {
                let id = reader.u16le()
                if id > cursor { cursor = id; advanced = true }
                if id != 0xFFFF, !all.contains(id) { all.append(id) }
            }
            if !advanced { break }
        }
        return all
    }

    public func resetQmkSettings() async throws { _ = try await vial(.qmkSettingsReset) }

    public func unlockStatus() async throws -> Vial.UnlockStatus {
        let reply = try await vial(.getUnlockStatus)
        var keys: [(row: UInt8, column: UInt8)] = []
        for slot in 0..<15 where reply[2 + slot * 2] != 0xFF && reply[3 + slot * 2] != 0xFF {
            keys.append((reply[2 + slot * 2], reply[3 + slot * 2]))
        }
        return Vial.UnlockStatus(unlocked: reply[0] != 0, inProgress: reply[1] != 0, unlockKeys: keys)
    }

    public func startUnlock() async throws { _ = try await vial(.unlockStart) }

    public func pollUnlock() async throws -> Vial.UnlockProgress {
        let reply = try await vial(.unlockPoll)
        return Vial.UnlockProgress(unlocked: reply[0] != 0, inProgress: reply[1] != 0, countdown: reply[2])
    }

    public func lock() async throws { _ = try await vial(.lock) }

    public func vialEncoder(layer: UInt8, index: UInt8) async throws -> Vial.EncoderPair {
        var reader = ByteReader(try await vial(.getEncoder, [layer, index]))
        let counterClockwise = reader.u16be()
        return Vial.EncoderPair(counterClockwise: counterClockwise, clockwise: reader.u16be())
    }

    public func setVialEncoder(layer: UInt8, index: UInt8, clockwise: Bool, _ keycode: UInt16) async throws {
        var writer = ByteWriter([layer, index, clockwise ? 1 : 0])
        writer.u16be(keycode)
        _ = try await vial(.setEncoder, writer.bytes)
    }
}
