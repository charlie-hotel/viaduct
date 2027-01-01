public enum Via {
    public enum Command: UInt8, Sendable {
        case getProtocolVersion = 0x01
        case getKeyboardValue = 0x02
        case setKeyboardValue = 0x03
        case dynamicKeymapGetKeycode = 0x04
        case dynamicKeymapSetKeycode = 0x05
        case dynamicKeymapReset = 0x06
        case customSetValue = 0x07
        case customGetValue = 0x08
        case customSave = 0x09
        case eepromReset = 0x0A
        case bootloaderJump = 0x0B
        case macroGetCount = 0x0C
        case macroGetBufferSize = 0x0D
        case macroGetBuffer = 0x0E
        case macroSetBuffer = 0x0F
        case macroReset = 0x10
        case dynamicKeymapGetLayerCount = 0x11
        case dynamicKeymapGetBuffer = 0x12
        case dynamicKeymapSetBuffer = 0x13
        case dynamicKeymapGetEncoder = 0x14
        case dynamicKeymapSetEncoder = 0x15
        case vialPrefix = 0xFE
        case unhandled = 0xFF
    }

    public enum KeyboardValue: UInt8, Sendable {
        case uptime = 0x01
        case layoutOptions = 0x02
        case switchMatrixState = 0x03
        case firmwareVersion = 0x04
        case deviceIndication = 0x05
        case keycodesVersion = 0x06
    }

    public enum Channel: UInt8, Sendable {
        case custom = 0
        case qmkBacklight = 1
        case qmkRgbLight = 2
        case qmkRgbMatrix = 3
        case qmkAudio = 4
        case qmkLedMatrix = 5
    }

    public static let reportSize = 32
    public static let bufferChunk = 28

    public enum SwitchMatrixFormat: Sendable {
        case paged
        case whole
    }

    public static func switchMatrixFormat(forViaProtocol viaProtocol: UInt16) -> SwitchMatrixFormat {
        viaProtocol >= 12 ? .paged : .whole
    }

    public static func wholeMatrixFits(rows: UInt8, columns: UInt8) -> Bool {
        Int(rows) * ((Int(columns) + 7) / 8) <= reportSize - 2
    }

    public struct SwitchMatrixState: Sendable, Equatable {
        public var rows: UInt8
        public var columns: UInt8
        public var bytes: [UInt8]

        public func isPressed(row: UInt8, column: UInt8) -> Bool {
            let width = (Int(columns) + 7) / 8
            let byte = Int(row) * width + (width - 1 - Int(column) / 8)
            guard row < rows, column < columns, byte < bytes.count else { return false }
            return bytes[byte] & (1 << (column % 8)) != 0
        }
    }
}

public class ViaProtocol: @unchecked Sendable {
    public let channel: any DeviceChannel

    public init(channel: any DeviceChannel) {
        self.channel = channel
    }

    static func frame(_ bytes: [UInt8]) -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: Via.reportSize)
        for (index, byte) in bytes.prefix(Via.reportSize).enumerated() { frame[index] = byte }
        return frame
    }

    static func echoCheck(_ sent: [UInt8], length: Int) -> ReplyCheck {
        let expected = Array(sent.prefix(length))
        return { reply in
            guard reply.count >= expected.count else { return false }
            if reply.first == Via.Command.unhandled.rawValue { return true }
            return Array(reply.prefix(expected.count)) == expected
        }
    }

    static func describe(_ command: UInt8, _ sub: UInt8?) -> String {
        let base = "command \(hexByte(command))"
        return sub.map { base + " (sub-id \(hexByte($0)))" } ?? base
    }

    static func hexByte(_ value: UInt8) -> String {
        "0x" + String(value, radix: 16, uppercase: true).leftPadded(to: 2)
    }

    func exchange(_ bytes: [UInt8], echo: Int = 1) async throws -> [UInt8] {
        let sent = Self.frame(bytes)
        let reply = try await channel.request(sent, isReply: Self.echoCheck(sent, length: echo))
        guard reply.count >= Via.reportSize else { throw ProtocolError("The keyboard sent an incomplete reply.") }
        if reply[0] == Via.Command.unhandled.rawValue {
            throw ProtocolError("This keyboard’s firmware doesn’t support \(Self.describe(bytes[0], bytes.count > 1 ? bytes[1] : nil)).")
        }
        return reply
    }

    func exchange(_ command: Via.Command, _ arguments: [UInt8] = [], echo: Int = 1) async throws -> [UInt8] {
        try await exchange([command.rawValue] + arguments, echo: echo)
    }

    public func protocolVersion() async throws -> UInt16 {
        let reply = try await exchange(.getProtocolVersion)
        return UInt16(reply[1]) << 8 | UInt16(reply[2])
    }

    public func keyboardValue(_ value: Via.KeyboardValue) async throws -> UInt32 {
        var reader = ByteReader(try await exchange(.getKeyboardValue, [value.rawValue], echo: 2), at: 2)
        return reader.u32be()
    }

    public func setKeyboardValue(_ value: Via.KeyboardValue, _ data: UInt32) async throws {
        var writer = ByteWriter([value.rawValue])
        if value == .deviceIndication { writer.u8(UInt8(truncatingIfNeeded: data)) } else { writer.u32be(data) }
        _ = try await exchange(.setKeyboardValue, writer.bytes, echo: 2)
    }

    public func layerCount() async throws -> UInt8 {
        try await exchange(.dynamicKeymapGetLayerCount)[1]
    }

    public func keycode(layer: UInt8, row: UInt8, column: UInt8) async throws -> UInt16 {
        var reader = ByteReader(try await exchange(.dynamicKeymapGetKeycode, [layer, row, column], echo: 4), at: 4)
        return reader.u16be()
    }

    public func setKeycode(layer: UInt8, row: UInt8, column: UInt8, _ keycode: UInt16) async throws {
        var writer = ByteWriter([layer, row, column])
        writer.u16be(keycode)
        _ = try await exchange(.dynamicKeymapSetKeycode, writer.bytes, echo: 4)
    }

    public func encoder(layer: UInt8, index: UInt8, clockwise: Bool) async throws -> UInt16 {
        var reader = ByteReader(try await exchange(.dynamicKeymapGetEncoder, [layer, index, clockwise ? 1 : 0], echo: 4), at: 4)
        return reader.u16be()
    }

    public func setEncoder(layer: UInt8, index: UInt8, clockwise: Bool, _ keycode: UInt16) async throws {
        var writer = ByteWriter([layer, index, clockwise ? 1 : 0])
        writer.u16be(keycode)
        _ = try await exchange(.dynamicKeymapSetEncoder, writer.bytes, echo: 4)
    }

    private func readBuffer(_ command: Via.Command, offset: UInt16, length: UInt16) async throws -> [UInt8] {
        var collected: [UInt8] = []
        var position = offset
        let end = UInt32(offset) + UInt32(length)
        while UInt32(position) < end {
            let size = UInt8(min(UInt32(Via.bufferChunk), end - UInt32(position)))
            var writer = ByteWriter()
            writer.u16be(position)
            writer.u8(size)
            let reply = try await exchange(command, writer.bytes, echo: 4)
            collected += reply[4..<(4 + Int(size))]
            position &+= UInt16(size)
        }
        return collected
    }

    public func keymapBuffer(offset: UInt16, length: UInt16) async throws -> [UInt8] {
        try await readBuffer(.dynamicKeymapGetBuffer, offset: offset, length: length)
    }

    public func switchMatrixState(format: Via.SwitchMatrixFormat, rows: UInt8, columns: UInt8) async throws -> Via.SwitchMatrixState {
        let width = (Int(columns) + 7) / 8
        var bytes: [UInt8] = []
        switch format {
        case .whole:
            let reply = try await exchange(.getKeyboardValue, [Via.KeyboardValue.switchMatrixState.rawValue], echo: 2)
            bytes = Array(reply[2..<min(reply.count, 2 + Int(rows) * width)])
        case .paged:
            let perPage = max(1, Via.bufferChunk / max(width, 1))
            var row = 0
            while row < Int(rows) {
                let reply = try await exchange(.getKeyboardValue, [Via.KeyboardValue.switchMatrixState.rawValue, UInt8(row)], echo: 3)
                let count = min(perPage, Int(rows) - row)
                bytes += reply[3..<(3 + count * width)]
                row += count
            }
        }
        return Via.SwitchMatrixState(rows: rows, columns: columns, bytes: bytes)
    }

    public func macroCount() async throws -> UInt8 {
        try await exchange(.macroGetCount)[1]
    }

    public func macroBufferSize() async throws -> UInt16 {
        let reply = try await exchange(.macroGetBufferSize)
        return UInt16(reply[1]) << 8 | UInt16(reply[2])
    }

    public func macroBuffer(offset: UInt16, length: UInt16) async throws -> [UInt8] {
        try await readBuffer(.macroGetBuffer, offset: offset, length: length)
    }

    public func setMacroBuffer(offset: UInt16, _ bytes: [UInt8]) async throws {
        var start = 0
        while start < bytes.count {
            let piece = Array(bytes[start..<min(bytes.count, start + Via.bufferChunk)])
            var writer = ByteWriter()
            writer.u16be(offset &+ UInt16(start))
            writer.u8(UInt8(piece.count))
            writer.append(piece)
            _ = try await exchange(.macroSetBuffer, writer.bytes, echo: 4)
            start += piece.count
        }
    }

    public func readMacros(count: UInt8, bufferSize: UInt16) async throws -> [UInt8] {
        var collected: [UInt8] = []
        var terminators = 0
        while collected.count < Int(bufferSize), terminators < Int(count) {
            let size = UInt16(min(Via.bufferChunk, Int(bufferSize) - collected.count))
            let piece = try await macroBuffer(offset: UInt16(collected.count), length: size)
            collected += piece
            terminators += piece.filter { $0 == 0 }.count
        }
        return collected
    }

    public func writeMacros(stored: [UInt8], _ bytes: [UInt8], bufferSize: UInt16) async throws {
        guard bytes.count <= Int(bufferSize) else {
            throw ProtocolError("The macros need \(bytes.count) bytes, but this keyboard has room for \(bufferSize).")
        }
        let marker = bufferSize - 1
        try await setMacroBuffer(offset: marker, [0xFF])
        var start = 0
        while start < bytes.count {
            let end = min(bytes.count, start + Via.bufferChunk)
            let piece = Array(bytes[start..<end])
            let before = stored.count >= end ? Array(stored[start..<end]) : nil
            if piece != before { try await setMacroBuffer(offset: UInt16(start), piece) }
            start = end
        }
        try await setMacroBuffer(offset: marker, [bytes.count > Int(marker) ? bytes[Int(marker)] : 0x00])
    }

    public func resetKeymap() async throws { _ = try await exchange(.dynamicKeymapReset) }

    public func resetMacros() async throws { _ = try await exchange(.macroReset) }

    public func jumpToBootloader() async throws {
        try await channel.send(Self.frame([Via.Command.bootloaderJump.rawValue]))
    }

    private func customPrefix(_ channel: UInt8?, _ valueId: UInt8) -> [UInt8] {
        channel.map { [$0, valueId] } ?? [valueId]
    }

    public func customValue(channel: UInt8?, valueId: UInt8, arguments: [UInt8] = [], length: Int) async throws -> [UInt8] {
        let prefix = customPrefix(channel, valueId) + arguments
        let reply = try await exchange(.customGetValue, prefix, echo: 1 + prefix.count)
        let start = 1 + prefix.count
        return Array(reply[start..<min(reply.count, start + length)])
    }

    func customReply(_ arguments: [UInt8]) async throws -> [UInt8] {
        try await exchange(.customGetValue, arguments, echo: 2)
    }

    public func setCustomValue(channel: UInt8?, valueId: UInt8, _ value: [UInt8]) async throws {
        let prefix = customPrefix(channel, valueId)
        _ = try await exchange(.customSetValue, prefix + value, echo: 1 + prefix.count)
    }

    public func saveCustomValues(channel: UInt8?) async throws {
        _ = try await exchange(.customSave, channel.map { [$0] } ?? [], echo: channel == nil ? 1 : 2)
    }

    public func supports(_ command: Via.Command, _ arguments: [UInt8] = []) async throws -> Bool {
        let sent = Self.frame([command.rawValue] + arguments)
        let reply = try await channel.request(sent, isReply: Self.echoCheck(sent, length: 1))
        return reply.first != Via.Command.unhandled.rawValue
    }
}
