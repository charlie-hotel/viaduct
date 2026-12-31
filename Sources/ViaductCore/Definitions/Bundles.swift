public enum Tar {
    public static func forEachFile(_ tar: [UInt8], _ visit: (String, Range<Int>) throws -> Bool) throws {
        let archive = try TarArchive(tar)
        for (path, range) in archive.members.sorted(by: { $0.value.lowerBound < $1.value.lowerBound }) {
            if try !visit(path, range) { return }
        }
    }

    public static func extract(_ tar: [UInt8], path: String) throws -> [UInt8]? {
        try TarArchive(tar).file(path)
    }
}

private func unpack(_ bundle: [UInt8], _ what: String) throws -> TarArchive {
    try TarArchive(try XZ.decompress(bundle, maxSize: 256 << 20, what: what))
}

public struct ViaDefinitionBundle: Sendable {
    public struct Manifest: Sendable, Equatable {
        public var commit: String
        public var v2: Int
        public var v3: Int
    }

    public let manifest: Manifest?
    private let archive: TarArchive

    public static func path(vendorId: UInt16, productId: UInt16, viaProtocol: UInt16) -> String {
        (viaProtocol >= 11 ? "v3/" : "v2/") + String(UInt32(vendorId) << 16 | UInt32(productId)) + ".json"
    }

    public init(_ bundle: [UInt8]) throws {
        archive = try unpack(bundle, "The VIA definitions bundle")
        manifest = archive.file("manifest.json").flatMap { try? JSONTree.decode($0) }.map { document in
            Manifest(commit: document["commit"]?.stringValue ?? "", v2: Int(document["v2"]?.intValue ?? 0),
                     v3: Int(document["v3"]?.intValue ?? 0))
        }
    }

    public func find(vendorId: UInt16, productId: UInt16, viaProtocol: UInt16) -> [UInt8]? {
        archive.file(Self.path(vendorId: vendorId, productId: productId, viaProtocol: viaProtocol))
    }
}

public struct CommunityDefinition: Sendable, Equatable {
    public var path = ""
    public var name = ""
    public var vendorId: UInt16 = 0
    public var productId: UInt16 = 0
    public var publisher = ""
    public var licence = ""
    public var status = ""
}

public struct CommunityDefinitionBundle: Sendable {
    public struct Manifest: Sendable, Equatable {
        public var release: String
        public var definitions: Int
    }

    public let definitions: [CommunityDefinition]
    public let manifest: Manifest?
    private let archive: TarArchive

    public init(_ bundle: [UInt8]) throws {
        archive = try unpack(bundle, "The community definitions bundle")
        guard let index = archive.file("index.json"), let entries = (try? JSONTree.decode(index))?.listValue else {
            throw ProtocolError("The community definitions bundle has no index.")
        }
        definitions = entries.compactMap { entry in
            guard let path = entry["path"]?.stringValue,
                  let vendor = entry["vendorId"].flatMap({ try? KeyboardDefinition.usbId($0) }),
                  let product = entry["productId"].flatMap({ try? KeyboardDefinition.usbId($0) }) else { return nil }
            return CommunityDefinition(path: path, name: entry["name"]?.stringValue ?? "", vendorId: vendor, productId: product,
                                       publisher: entry["publisher"]?.stringValue ?? "", licence: entry["licence"]?.stringValue ?? "",
                                       status: entry["status"]?.stringValue ?? "")
        }
        manifest = archive.file("manifest.json").flatMap { try? JSONTree.decode($0) }.map { document in
            Manifest(release: document["release"]?.stringValue ?? "", definitions: Int(document["definitions"]?.intValue ?? 0))
        }
    }

    public func find(vendorId: UInt16, productId: UInt16) -> [CommunityDefinition] {
        definitions.filter { $0.vendorId == vendorId && $0.productId == productId }
    }

    public func entry(path: String) -> CommunityDefinition? {
        definitions.first { $0.path == path }
    }

    public func bytes(path: String) -> [UInt8]? {
        archive.file(path)
    }
}
