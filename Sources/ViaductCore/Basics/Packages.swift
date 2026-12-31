import Foundation

public enum XZ {
    public static func decompress(_ compressed: [UInt8], maxSize: Int, what: String) throws -> [UInt8] {
        guard !compressed.isEmpty else { throw ProtocolError("\(what) is empty.") }
        let output: Data
        do {
            output = try (Data(compressed) as NSData).decompressed(using: .lzma) as Data
        } catch {
            throw ProtocolError("\(what) is damaged.")
        }
        guard !output.isEmpty else { throw ProtocolError("\(what) is empty.") }
        guard output.count <= maxSize else { throw ProtocolError("\(what) is too large to open.") }
        return Array(output)
    }
}

struct TarArchive {
    let bytes: [UInt8]
    let members: [String: Range<Int>]

    init(_ bytes: [UInt8]) throws {
        self.bytes = bytes
        var found: [String: Range<Int>] = [:]
        var header = 0
        while header + 512 <= bytes.count {
            let block = bytes[header..<header + 512]
            if block.allSatisfy({ $0 == 0 }) { break }
            guard Array(bytes[header + 257..<header + 262]) == Array("ustar".utf8) else {
                throw ProtocolError("The definitions bundle is damaged.")
            }
            let stored = Self.octal(bytes[header + 148..<header + 156])
            let computed = block.enumerated().reduce(0) { sum, item in
                sum + ((148..<156).contains(item.offset) ? 0x20 : Int(item.element))
            }
            guard stored == computed else { throw ProtocolError("The definitions bundle is damaged.") }
            let size = Self.octal(bytes[header + 124..<header + 136])
            let dataStart = header + 512
            guard dataStart + size <= bytes.count else { throw ProtocolError("The definitions bundle is incomplete.") }
            let kind = bytes[header + 156]
            if kind == UInt8(ascii: "0") || kind == 0 {
                let name = Self.text(bytes[header..<header + 100])
                let prefix = Self.text(bytes[header + 345..<header + 500])
                var path = prefix.isEmpty ? name : prefix + "/" + name
                while path.hasPrefix("./") && path.count > 2 { path.removeFirst(2) }
                found[path] = dataStart..<dataStart + size
            }
            header = dataStart + (size + 511) / 512 * 512
        }
        members = found
    }

    func file(_ path: String) -> [UInt8]? {
        members[path].map { Array(bytes[$0]) }
    }

    private static func octal(_ field: ArraySlice<UInt8>) -> Int {
        field.drop { $0 == 0x20 }.prefix { $0 != 0 && $0 != 0x20 }.reduce(0) { value, digit in
            (UInt8(ascii: "0")...UInt8(ascii: "7")).contains(digit) ? value * 8 + Int(digit - UInt8(ascii: "0")) : value
        }
    }

    private static func text(_ field: ArraySlice<UInt8>) -> String {
        String(decoding: field.prefix { $0 != 0 }, as: UTF8.self)
    }
}
