struct ByteReader {
    private let bytes: [UInt8]
    private(set) var position: Int

    init(_ bytes: [UInt8], at position: Int = 0) {
        self.bytes = bytes
        self.position = position
    }

    var remaining: Int { max(bytes.count - position, 0) }

    mutating func u8() -> UInt8 {
        defer { position += 1 }
        return position < bytes.count ? bytes[position] : 0
    }

    mutating func u16be() -> UInt16 { UInt16(u8()) << 8 | UInt16(u8()) }

    mutating func u16le() -> UInt16 { UInt16(u8()) | UInt16(u8()) << 8 }

    mutating func u32be() -> UInt32 { UInt32(u16be()) << 16 | UInt32(u16be()) }

    mutating func u32le() -> UInt32 { UInt32(u16le()) | UInt32(u16le()) << 16 }

    mutating func skip(_ count: Int) { position += count }

    mutating func take(_ count: Int) -> [UInt8] {
        let start = min(position, bytes.count)
        let end = min(position + count, bytes.count)
        position += count
        return Array(bytes[start..<end])
    }
}

struct ByteWriter {
    private(set) var bytes: [UInt8] = []

    init(_ prefix: [UInt8] = []) { bytes = prefix }

    mutating func u8(_ value: UInt8) { bytes.append(value) }

    mutating func u16be(_ value: UInt16) { bytes += [UInt8(value >> 8), UInt8(value & 0xFF)] }

    mutating func u16le(_ value: UInt16) { bytes += [UInt8(value & 0xFF), UInt8(value >> 8)] }

    mutating func u32be(_ value: UInt32) { u16be(UInt16(value >> 16)); u16be(UInt16(value & 0xFFFF)) }

    mutating func u32le(_ value: UInt32) { u16le(UInt16(value & 0xFFFF)); u16le(UInt16(value >> 16)) }

    mutating func append(_ more: [UInt8]) { bytes += more }
}
