#!/usr/bin/env swift
import Foundation

let repository = "the-via/keyboards"
let root = URL(fileURLWithPath: realpath(#filePath, nil).map { String(cString: $0) } ?? #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
let pin = root.appendingPathComponent("resources/via-keyboards.commit")
let output = root.appendingPathComponent("Sources/Viaduct/Resources/via_definitions.tar.xz")
let cache = root.appendingPathComponent(".build/bundle-cache")
let folders = ["v3": "v3", "src": "v2"]

let usage = """
usage: update_via_bundle.swift [-h] [--update]

Build the bundle of VIA's official keyboard definitions.

options:
  -h, --help  show this help message and exit
  --update    move the pin to the repository's master first
"""

struct BundleError: Error {
    let message: String
    init(_ message: String) { self.message = message }
}

func isCommit(_ text: String) -> Bool {
    text.utf8.count == 40 && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
}

func readPin() throws -> String {
    let text = try String(contentsOf: pin, encoding: .utf8)
    let commits = text.split(separator: "\n", omittingEmptySubsequences: false)
        .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
        .filter { !$0.isEmpty }
    guard commits.count == 1, isCommit(commits[0]) else {
        throw BundleError("\(pin.path) must hold one full commit id")
    }
    return commits[0]
}

func download(_ url: String) async throws -> Data {
    print("downloading \(url)")
    var request = URLRequest(url: URL(string: url)!, timeoutInterval: 120)
    request.setValue("viaduct-update-via-bundle", forHTTPHeaderField: "User-Agent")
    let (data, response) = try await URLSession.shared.data(for: request)
    if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
        throw BundleError("\(url): HTTP \(http.statusCode)")
    }
    return data
}

let crcTable: [UInt32] = (0..<256).map { index in
    var value = UInt32(index)
    for _ in 0..<8 {
        value = value & 1 == 1 ? 0xEDB8_8320 ^ (value >> 1) : value >> 1
    }
    return value
}

func crc32(_ bytes: [UInt8]) -> UInt32 {
    var value: UInt32 = 0xFFFF_FFFF
    for byte in bytes {
        value = crcTable[Int((value ^ UInt32(byte)) & 0xFF)] ^ (value >> 8)
    }
    return value ^ 0xFFFF_FFFF
}

func little32(_ bytes: [UInt8], _ at: Int) -> UInt32 {
    (0..<4).reduce(UInt32(0)) { $0 | UInt32(bytes[at + $1]) << (8 * $1) }
}

func gunzip(_ data: Data) throws -> [UInt8] {
    let bytes = [UInt8](data)
    guard bytes.count >= 18, bytes[0] == 0x1F, bytes[1] == 0x8B, bytes[2] == 8 else {
        throw BundleError("the tarball is not gzip data")
    }
    let flags = bytes[3]
    var offset = 10
    if flags & 0x04 != 0 {
        guard offset + 2 <= bytes.count else { throw BundleError("the tarball's gzip header is truncated") }
        offset += 2 + Int(bytes[offset]) + Int(bytes[offset + 1]) << 8
    }
    for flag in [UInt8(0x08), 0x10] where flags & flag != 0 {
        guard let end = bytes[offset...].firstIndex(of: 0) else { throw BundleError("the tarball's gzip header is truncated") }
        offset = end + 1
    }
    if flags & 0x02 != 0 { offset += 2 }
    guard offset <= bytes.count - 8 else { throw BundleError("the tarball's gzip header is truncated") }
    let deflated = Data(bytes[offset..<bytes.count - 8])
    let inflated = [UInt8](try (deflated as NSData).decompressed(using: .zlib) as Data)
    guard crc32(inflated) == little32(bytes, bytes.count - 8),
          UInt32(truncatingIfNeeded: inflated.count) == little32(bytes, bytes.count - 4) else {
        throw BundleError("the tarball fails its gzip check")
    }
    return inflated
}

struct Member {
    let path: String
    let data: [UInt8]
}

struct Tarball {
    var globals: [String: String] = [:]
    var members: [Member] = []
}

func field(_ block: ArraySlice<UInt8>) -> String {
    let end = block.firstIndex(of: 0) ?? block.endIndex
    return String(decoding: block[block.startIndex..<end], as: UTF8.self)
}

func octal(_ block: ArraySlice<UInt8>) throws -> Int {
    let text = field(block).trimmingCharacters(in: CharacterSet(charactersIn: " "))
    if text.isEmpty { return 0 }
    guard let value = Int(text, radix: 8) else { throw BundleError("the tarball has an unreadable number") }
    return value
}

func paxRecords(_ bytes: ArraySlice<UInt8>) throws -> [String: String] {
    var records: [String: String] = [:]
    var position = bytes.startIndex
    while position < bytes.endIndex, bytes[position] != 0 {
        guard let space = bytes[position...].firstIndex(of: 0x20),
              let length = Int(String(decoding: bytes[position..<space], as: UTF8.self)),
              length > 0, position + length <= bytes.endIndex else {
            throw BundleError("the tarball has an unreadable pax header")
        }
        let record = bytes[(space + 1)..<(position + length - 1)]
        guard let equals = record.firstIndex(of: 0x3D) else { throw BundleError("the tarball has an unreadable pax header") }
        records[String(decoding: record[record.startIndex..<equals], as: UTF8.self)] =
            String(decoding: record[(equals + 1)...], as: UTF8.self)
        position += length
    }
    return records
}

func readTarball(_ bytes: [UInt8]) throws -> Tarball {
    var tarball = Tarball()
    var offset = 0
    var local: [String: String] = [:]
    var longName: String?
    while offset + 512 <= bytes.count {
        let start = offset
        let header = bytes[start..<start + 512]
        if header.allSatisfy({ $0 == 0 }) { break }
        var checksum = header.enumerated().reduce(0) { $0 + ((148..<156).contains($1.offset) ? 0x20 : Int($1.element)) }
        checksum &= 0x7FFF_FFFF
        guard try octal(header[(start + 148)..<(start + 156)]) == checksum else {
            throw BundleError("the tarball has a bad header checksum")
        }
        let type = bytes[start + 156]
        var size = try octal(header[(start + 124)..<(start + 136)])
        if let paxSize = local["size"] ?? tarball.globals["size"], let value = Int(paxSize) { size = value }
        let dataStart = start + 512
        guard dataStart + size <= bytes.count else { throw BundleError("the tarball is truncated") }
        let content = bytes[dataStart..<dataStart + size]
        offset = dataStart + (size + 511) / 512 * 512
        switch type {
        case UInt8(ascii: "g"):
            tarball.globals.merge(try paxRecords(content)) { $1 }
            continue
        case UInt8(ascii: "x"):
            local = try paxRecords(content)
            continue
        case UInt8(ascii: "L"):
            longName = field(content)
            continue
        default:
            break
        }
        var name = field(bytes[start..<start + 100])
        let prefix = field(bytes[(start + 345)..<(start + 500)])
        if !prefix.isEmpty { name = prefix + "/" + name }
        if let longName { name = longName }
        if let path = local["path"] ?? tarball.globals["path"] { name = path }
        local = [:]
        longName = nil
        let regular = [UInt8(ascii: "0"), 0, UInt8(ascii: "7")].contains(type) && !(type == 0 && name.hasSuffix("/"))
        if regular {
            tarball.members.append(Member(path: name, data: Array(content)))
        }
    }
    return tarball
}

func tarballCommit(_ tarball: Tarball) throws -> String {
    let commit = tarball.globals["comment"] ?? ""
    guard isCommit(commit) else { throw BundleError("the tarball does not name its commit") }
    return commit
}

func fetchCommit(_ commit: String) async throws -> Tarball {
    let cached = cache.appendingPathComponent("keyboards-\(commit).tar.gz")
    let data: Data
    if FileManager.default.fileExists(atPath: cached.path) {
        data = try Data(contentsOf: cached)
    } else {
        data = try await download("https://codeload.github.com/\(repository)/tar.gz/\(commit)")
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try data.write(to: cached)
    }
    let tarball = try readTarball(try gunzip(data))
    guard try tarballCommit(tarball) == commit else {
        throw BundleError("the tarball for \(commit) has another commit")
    }
    return tarball
}

func describe(_ value: Any) -> String {
    if let text = value as? String { return "'\(text)'" }
    if let number = value as? NSNumber, CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? "True" : "False" }
    if value is NSNull { return "None" }
    return "\(value)"
}

func usbID(_ value: Any, _ what: String, _ path: String) throws -> Int {
    if let number = value as? NSNumber {
        if CFGetTypeID(number) == CFBooleanGetTypeID() { return number.boolValue ? 1 : 0 }
        if !CFNumberIsFloatType(number), let integer = Int(exactly: number), (0...0xFFFF).contains(integer) {
            return integer
        }
    }
    if let text = value as? String {
        var digits = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if digits.hasPrefix("0x") || digits.hasPrefix("0X") { digits.removeFirst(2) }
        if (1...4).contains(digits.count), digits.allSatisfy(\.isHexDigit), digits.allSatisfy(\.isASCII),
           let integer = Int(digits, radix: 16) {
            return integer
        }
    }
    throw BundleError("\(path): unreadable \(what) \(describe(value))")
}

func collect(_ members: [Member]) throws -> [String: (String, [UInt8])] {
    var definitions: [String: (String, [UInt8])] = [:]
    for member in members {
        let parts = member.path.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)
        let path = parts.count > 1 ? String(parts[1]) : member.path
        let folder = String(path.split(separator: "/", maxSplits: 1, omittingEmptySubsequences: false)[0])
        guard let target = folders[folder], path.hasSuffix(".json") else { continue }
        var body = member.data
        if body.starts(with: [0xEF, 0xBB, 0xBF]) { body.removeFirst(3) }
        let document: Any
        do {
            guard String(validating: body, as: UTF8.self) != nil else { throw BundleError("invalid UTF-8") }
            document = try JSONSerialization.jsonObject(with: Data(body), options: [.fragmentsAllowed])
        } catch {
            throw BundleError("\(path): not valid JSON: \((error as? BundleError)?.message ?? error.localizedDescription)")
        }
        guard let object = document as? [String: Any], let vendorValue = object["vendorId"], let productValue = object["productId"] else {
            throw BundleError("\(path): not a keyboard definition")
        }
        let vendor = try usbID(vendorValue, "vendorId", path)
        let product = try usbID(productValue, "productId", path)
        let name = "\(target)/\(vendor * 65536 + product).json"
        if let existing = definitions[name] {
            throw BundleError("\(path) and \(existing.0) are both \(String(format: "%04X:%04X", vendor, product))")
        }
        definitions[name] = (path, member.data)
    }
    return definitions
}

func ustarHeader(name: String, size: Int) throws -> [UInt8] {
    let nameBytes = Array(name.utf8)
    guard nameBytes.count <= 100 else { throw BundleError("\(name): too long for a ustar name") }
    func number(_ value: Int, _ width: Int) -> [UInt8] {
        let digits = String(value, radix: 8)
        return Array((String(repeating: "0", count: width - 1 - digits.count) + digits).utf8) + [0]
    }
    var header = nameBytes + [UInt8](repeating: 0, count: 100 - nameBytes.count)
    header += number(0o644, 8) + number(0, 8) + number(0, 8) + number(size, 12) + number(0, 12)
    header += Array("        ".utf8) + [UInt8(ascii: "0")]
    header += [UInt8](repeating: 0, count: 100)
    header += Array("ustar".utf8) + [0] + Array("00".utf8)
    header += [UInt8](repeating: 0, count: 512 - header.count)
    let checksum = header.reduce(0) { $0 + Int($1) }
    let digits = String(checksum, radix: 8)
    header.replaceSubrange(148..<155, with: Array((String(repeating: "0", count: 6 - digits.count) + digits).utf8) + [0])
    return header
}

func makeBundle(_ definitions: [String: (String, [UInt8])], _ commit: String) throws -> Data {
    let v2 = definitions.keys.filter { $0.hasPrefix("v2/") }.count
    let v3 = definitions.keys.filter { $0.hasPrefix("v3/") }.count
    let manifest = """
    {
      "source": "https://github.com/\(repository)",
      "commit": "\(commit)",
      "v2": \(v2),
      "v3": \(v3),
      "generator": "tools/update_via_bundle.swift"
    }

    """
    var entries = definitions.mapValues { $0.1 }
    entries["manifest.json"] = Array(manifest.utf8)
    var archive: [UInt8] = []
    for name in entries.keys.sorted(by: { $0.utf8.lexicographicallyPrecedes($1.utf8) }) {
        let data = entries[name]!
        archive += try ustarHeader(name: name, size: data.count)
        archive += data
        archive += [UInt8](repeating: 0, count: (512 - data.count % 512) % 512)
    }
    archive += [UInt8](repeating: 0, count: 1024)
    archive += [UInt8](repeating: 0, count: (10240 - archive.count % 10240) % 10240)
    return try (Data(archive) as NSData).compressed(using: .lzma) as Data
}

var update = false
for flag in CommandLine.arguments.dropFirst() {
    switch flag {
    case "-h", "--help":
        print(usage)
        exit(0)
    case "--update":
        update = true
    default:
        FileHandle.standardError.write(Data("\(usage)\nupdate_via_bundle.swift: error: unrecognized argument: \(flag)\n".utf8))
        exit(2)
    }
}

do {
    if update {
        let data = try await download("https://codeload.github.com/\(repository)/tar.gz/refs/heads/master")
        let commit = try tarballCommit(try readTarball(try gunzip(data)))
        try FileManager.default.createDirectory(at: cache, withIntermediateDirectories: true)
        try data.write(to: cache.appendingPathComponent("keyboards-\(commit).tar.gz"))
        try (commit + "\n").write(to: pin, atomically: false, encoding: .utf8)
    }
    let commit = try readPin()
    let definitions = try collect(try await fetchCommit(commit).members)
    let bundle = try makeBundle(definitions, commit)
    try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    try bundle.write(to: output)
    let v2 = definitions.keys.filter { $0.hasPrefix("v2/") }.count
    print("\(output.path): \(definitions.count) definitions (\(definitions.count - v2) V3, \(v2) V2), "
        + "\(String(format: "%.1f", Double(bundle.count) / 1024)) KB, from \(repository) \(commit)")
} catch let failure as BundleError {
    fflush(stdout)
    FileHandle.standardError.write(Data("error: \(failure.message)\n".utf8))
    exit(1)
} catch {
    fflush(stdout)
    FileHandle.standardError.write(Data("error: \(error.localizedDescription)\n".utf8))
    exit(1)
}
