import Foundation

public struct DeviceIdentity: Sendable, Hashable {
    public var vendorId: UInt16 = 0
    public var productId: UInt16 = 0
    public var manufacturer = ""
    public var product = ""
    public var release: UInt16 = 0
    public var serial = ""

    public init(vendorId: UInt16 = 0, productId: UInt16 = 0, manufacturer: String = "", product: String = "",
                release: UInt16 = 0, serial: String = "") {
        self.vendorId = vendorId
        self.productId = productId
        self.manufacturer = manufacturer
        self.product = product
        self.release = release
        self.serial = serial
    }

    public init(_ info: HIDDeviceInfo) {
        self.init(vendorId: info.vendorId, productId: info.productId, manufacturer: info.manufacturer, product: info.product,
                  release: info.releaseNumber, serial: info.serialNumber)
    }

    public func isSameBoard(_ other: DeviceIdentity) -> Bool {
        vendorId == other.vendorId && productId == other.productId && manufacturer == other.manufacturer && product == other.product
    }
}

public enum DefinitionRef: Sendable, Hashable {
    case user(UInt32)
    case official(String)
    case community(String)

    public var formatted: String {
        switch self {
        case .user(let id): "user:\(id)"
        case .official(let path): "official:\(path)"
        case .community(let path): "community:\(path)"
        }
    }

    public init?(parsing text: String) {
        guard let colon = text.firstIndex(of: ":") else { return nil }
        let rest = String(text[text.index(after: colon)...])
        switch text[..<colon] {
        case "user":
            guard let id = UInt32(rest) else { return nil }
            self = .user(id)
        case "official" where !rest.isEmpty: self = .official(rest)
        case "community" where !rest.isEmpty: self = .community(rest)
        default: return nil
        }
    }
}

public struct DefinitionChoice: Sendable, Equatable {
    public var device: DeviceIdentity
    public var definition: DefinitionRef

    public static func find(_ choices: [DefinitionChoice], _ device: DeviceIdentity) -> DefinitionChoice? {
        choices.first { $0.device.isSameBoard(device) && ($0.device.serial.isEmpty || device.serial.isEmpty || $0.device.serial == device.serial) }
    }
}

public struct DefinitionCandidate: Sendable, Equatable {
    public var ref: DefinitionRef
    public var definition: KeyboardDefinition
    public var origin = ""
    public var status = ""
    public var file = ""
    public var version = ""

    public init(ref: DefinitionRef, definition: KeyboardDefinition, origin: String = "", status: String = "",
                file: String = "", version: String = "") {
        self.ref = ref
        self.definition = definition
        self.origin = origin
        self.status = status
        self.file = file
        self.version = version
    }

    private static func folded(_ text: String) -> String {
        String(text.lowercased().unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) && $0.isASCII }.map(Character.init))
    }

    private var sourceOrder: Int {
        switch ref {
        case .user: 0
        case .community: 1
        case .official: 2
        }
    }

    public static func rank(_ candidates: [DefinitionCandidate], product: String) -> [DefinitionCandidate] {
        let wanted = folded(product)
        return candidates.enumerated().sorted { lhs, rhs in
            let left = (wanted.isEmpty || folded(lhs.element.definition.name) != wanted ? 1 : 0, lhs.element.sourceOrder, lhs.offset)
            let right = (wanted.isEmpty || folded(rhs.element.definition.name) != wanted ? 1 : 0, rhs.element.sourceOrder, rhs.offset)
            return left < right
        }.map(\.element)
    }

    public static func resolve(_ candidates: [DefinitionCandidate], chosen: DefinitionRef?) -> Int? {
        if let chosen { return candidates.firstIndex { $0.ref == chosen } }
        return candidates.count == 1 ? 0 : nil
    }
}

public struct LibraryError: Error, CustomStringConvertible, Sendable, Equatable {
    public let message: String
    public init(_ message: String) { self.message = message }
    public var description: String { message }
}

public struct LibraryEntry: Sendable, Equatable, Identifiable {
    public var id: UInt32 = 0
    public var revision: UInt32 = 1
    public var previousRevision: UInt32 = 0
    public var origin = ""
    public var added = ""
    public var name = ""
    public var vendorId: UInt16 = 0
    public var productId: UInt16 = 0

    var fileName: String { "\(id)-r\(revision).json" }
}

public final class DefinitionLibrary {
    private static let storeFormat: Int64 = 1
    private static let storeFolder = "user_definitions"
    private static let indexFile = "index.json"

    public let folder: URL
    public private(set) var entries: [LibraryEntry] = []
    public private(set) var choices: [DefinitionChoice] = []
    private var nextId: UInt32 = 1

    private var store: URL { folder.appendingPathComponent(Self.storeFolder, isDirectory: true) }

    public init(folder: URL) throws {
        self.folder = folder
        do {
            try FileManager.default.createDirectory(at: store, withIntermediateDirectories: true)
        } catch {
            throw LibraryError("The definitions folder can’t be created. \(error.localizedDescription)")
        }
        let index = store.appendingPathComponent(Self.indexFile)
        if FileManager.default.fileExists(atPath: index.path) { try load(index) }
    }

    private static func hex(_ value: UInt16) -> String {
        "0x" + String(value, radix: 16, uppercase: true).leftPadded(to: 4)
    }

    private func load(_ url: URL) throws {
        let document: JSONTree
        do {
            document = try JSONTree.decode(try fileBytes(url))
        } catch is ProtocolError {
            throw LibraryError("The definitions list is damaged.")
        }
        guard let format = document["format"]?.intValue else { throw LibraryError("The definitions list is damaged.") }
        guard format <= Self.storeFormat else { throw LibraryError("The definitions list was saved by a newer version of Viaduct.") }
        guard let items = document["definitions"]?.listValue else { throw LibraryError("The definitions list is damaged.") }
        func id(_ value: JSONTree?) -> UInt16? { value.flatMap { try? KeyboardDefinition.usbId($0) } }
        entries = try items.map { item in
            guard let identifier = item["id"]?.unsignedValue, let vendor = id(item["vendorId"]), let product = id(item["productId"]) else {
                throw LibraryError("The definitions list is damaged.")
            }
            return LibraryEntry(id: UInt32(truncatingIfNeeded: identifier), revision: UInt32(item["revision"]?.unsignedValue ?? 1),
                                previousRevision: UInt32(item["previousRevision"]?.unsignedValue ?? 0),
                                origin: item["origin"]?.stringValue ?? "", added: item["added"]?.stringValue ?? "",
                                name: item["name"]?.stringValue ?? "", vendorId: vendor, productId: product)
        }
        choices = (document["choices"]?.listValue ?? []).compactMap { item in
            guard let vendor = id(item["vendorId"]), let product = id(item["productId"]),
                  let ref = item["definition"]?.stringValue.flatMap(DefinitionRef.init(parsing:)) else { return nil }
            let device = DeviceIdentity(vendorId: vendor, productId: product, manufacturer: item["manufacturer"]?.stringValue ?? "",
                                        product: item["product"]?.stringValue ?? "", release: id(item["release"]) ?? 0,
                                        serial: item["serial"]?.stringValue ?? "")
            return DefinitionChoice(device: device, definition: ref)
        }
        let highest = entries.map(\.id).max() ?? 0
        nextId = max(UInt32(truncatingIfNeeded: document["nextId"]?.unsignedValue ?? 1), highest + 1)
    }

    private func persist() throws {
        let definitions: [JSONTree] = entries.map { entry in
            .map(["id": .integer(Int64(entry.id)), "revision": .integer(Int64(entry.revision)),
                  "previousRevision": .integer(Int64(entry.previousRevision)), "origin": .text(entry.origin),
                  "added": .text(entry.added), "name": .text(entry.name),
                  "vendorId": .text(Self.hex(entry.vendorId)), "productId": .text(Self.hex(entry.productId))])
        }
        let remembered: [JSONTree] = choices.map { choice in
            .map(["vendorId": .text(Self.hex(choice.device.vendorId)), "productId": .text(Self.hex(choice.device.productId)),
                  "manufacturer": .text(choice.device.manufacturer), "product": .text(choice.device.product),
                  "release": .text(Self.hex(choice.device.release)), "serial": .text(choice.device.serial),
                  "definition": .text(choice.definition.formatted)])
        }
        let document = JSONTree.map(["format": .integer(Self.storeFormat), "nextId": .integer(Int64(nextId)),
                                     "definitions": .list(definitions), "choices": .list(remembered)])
        do {
            try Data(document.encoded(pretty: true).utf8).write(to: store.appendingPathComponent(Self.indexFile), options: .atomic)
        } catch {
            throw LibraryError("The definitions list can’t be saved. \(error.localizedDescription)")
        }
    }

    private func fileBytes(_ url: URL) throws -> [UInt8] {
        guard let data = try? Data(contentsOf: url) else { throw LibraryError("“\(url.lastPathComponent)” can’t be read.") }
        return Array(data)
    }

    private func storeFile(_ bytes: [UInt8], _ name: String) throws {
        let url = store.appendingPathComponent(name)
        do {
            try Data(bytes).write(to: url, options: .atomic)
        } catch {
            throw LibraryError("“\(url.lastPathComponent)” can’t be saved.")
        }
    }

    private static func describe(_ bytes: [UInt8]) throws -> KeyboardDefinition {
        let definition = try KeyboardDefinition.parse(bytes)
        guard definition.vendorId != 0 || definition.productId != 0 else {
            throw LibraryError("The definition doesn’t say which keyboard it’s for.")
        }
        return definition
    }

    @discardableResult
    public func importDefinition(_ bytes: [UInt8], origin: String, added: String) throws -> LibraryEntry {
        let definition = try Self.describe(bytes)
        let entry = LibraryEntry(id: nextId, origin: origin, added: added, name: definition.name,
                                 vendorId: definition.vendorId, productId: definition.productId)
        try storeFile(bytes, entry.fileName)
        nextId += 1
        entries.append(entry)
        try persist()
        return entry
    }

    public func remove(_ id: UInt32) throws {
        guard let entry = find(id) else { throw LibraryError("The definition can’t be found.") }
        entries.removeAll { $0.id == id }
        choices.removeAll { $0.definition == .user(id) }
        try persist()
        for revision in Set([entry.revision, entry.previousRevision]) where revision > 0 {
            try? FileManager.default.removeItem(at: store.appendingPathComponent("\(id)-r\(revision).json"))
        }
    }

    public func find(_ id: UInt32) -> LibraryEntry? {
        entries.first { $0.id == id }
    }

    public func findSameBoard(_ definition: KeyboardDefinition) -> LibraryEntry? {
        entries.first { $0.vendorId == definition.vendorId && $0.productId == definition.productId && $0.name == definition.name }
    }

    @discardableResult
    public func replace(_ id: UInt32, with bytes: [UInt8], origin: String) throws -> LibraryEntry {
        guard let position = entries.firstIndex(where: { $0.id == id }) else { throw LibraryError("The definition can’t be found.") }
        let definition = try Self.describe(bytes)
        var entry = entries[position]
        entry.previousRevision = entry.revision
        entry.revision += 1
        entry.origin = origin
        entry.name = definition.name
        entry.vendorId = definition.vendorId
        entry.productId = definition.productId
        try storeFile(bytes, entry.fileName)
        entries[position] = entry
        try persist()
        return entry
    }

    @discardableResult
    public func restorePrevious(_ id: UInt32) throws -> LibraryEntry {
        guard let position = entries.firstIndex(where: { $0.id == id }) else { throw LibraryError("The definition can’t be found.") }
        var entry = entries[position]
        guard entry.previousRevision > 0 else { throw LibraryError("The definition has no previous version.") }
        entry.revision = entry.previousRevision
        entry.previousRevision = 0
        let definition = try Self.describe(try read(entry))
        entry.name = definition.name
        entries[position] = entry
        try persist()
        return entry
    }

    public func read(_ entry: LibraryEntry) throws -> [UInt8] {
        try fileBytes(store.appendingPathComponent(entry.fileName))
    }

    public func candidates(vendorId: UInt16, productId: UInt16) throws -> [DefinitionCandidate] {
        try entries.filter { $0.vendorId == vendorId && $0.productId == productId }.map { entry in
            DefinitionCandidate(ref: .user(entry.id), definition: try KeyboardDefinition.parse(try read(entry)), origin: entry.origin,
                                file: entry.fileName, version: entry.added.isEmpty ? "" : "Imported " + entry.added.prefix(10))
        }
    }

    public func findChoice(_ device: DeviceIdentity) -> DefinitionChoice? {
        DefinitionChoice.find(choices, device)
    }

    public func choose(_ device: DeviceIdentity, _ definition: DefinitionRef) throws {
        choices.removeAll { $0.device.isSameBoard(device) && $0.device.serial == device.serial }
        choices.append(DefinitionChoice(device: device, definition: definition))
        try persist()
    }

    public func forget(_ device: DeviceIdentity) throws {
        choices.removeAll { $0.device.isSameBoard(device) }
        try persist()
    }

    public static func exportFileName(_ name: String) -> String {
        let cleaned = String(name.lowercased().map { $0.isASCII && ($0.isLetter || $0.isNumber) ? $0 : "_" })
        let trimmed = cleaned.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
        return (trimmed.isEmpty ? "definition" : trimmed) + ".json"
    }
}

extension BoardLoader {
    public struct DefinitionSources: Sendable {
        public var official: ViaDefinitionBundle?
        public var community: CommunityDefinitionBundle?
        public var user: [DefinitionCandidate]
        public var extra: [String: [UInt8]]

        public init(official: ViaDefinitionBundle? = nil, community: CommunityDefinitionBundle? = nil,
                    user: [DefinitionCandidate] = [], extra: [String: [UInt8]] = [:]) {
            self.official = official
            self.community = community
            self.user = user
            self.extra = extra
        }
    }

    public struct ViaCandidates: Sendable {
        public var candidates: [DefinitionCandidate] = []
        public var bundled: [DefinitionCandidate] = []
        public var bytes: [DefinitionRef: [UInt8]] = [:]
    }

    public static func viaCandidates(_ identity: DeviceIdentity, viaProtocol: UInt16, sources: DefinitionSources) -> ViaCandidates {
        var result = ViaCandidates()
        var found = sources.user.filter { $0.definition.vendorId == identity.vendorId && $0.definition.productId == identity.productId }
        if let community = sources.community {
            let release = community.manifest?.release ?? ""
            for entry in community.find(vendorId: identity.vendorId, productId: identity.productId) {
                guard let bytes = community.bytes(path: entry.path), let definition = try? KeyboardDefinition.parse(bytes) else { continue }
                let candidate = DefinitionCandidate(ref: .community(entry.path), definition: definition, origin: entry.publisher,
                                                    status: entry.status, file: entry.path,
                                                    version: release.isEmpty ? "" : "Community definitions " + release)
                found.append(candidate)
                result.bytes[candidate.ref] = bytes
            }
        }
        if let official = sources.official,
           let bytes = official.find(vendorId: identity.vendorId, productId: identity.productId, viaProtocol: viaProtocol),
           let definition = try? KeyboardDefinition.parse(bytes) {
            let path = ViaDefinitionBundle.path(vendorId: identity.vendorId, productId: identity.productId, viaProtocol: viaProtocol)
            let commit = official.manifest?.commit ?? ""
            let candidate = DefinitionCandidate(ref: .official(path), definition: definition, origin: "VIA", file: path,
                                                version: commit.isEmpty ? "" : "VIA keyboards " + commit.prefix(7))
            found.append(candidate)
            result.bytes[candidate.ref] = bytes
        }
        for file in sources.extra.keys.sorted() {
            guard let bytes = sources.extra[file], let definition = try? KeyboardDefinition.parse(bytes),
                  definition.vendorId == identity.vendorId, definition.productId == identity.productId else { continue }
            let path = "viaduct/" + file
            let candidate = DefinitionCandidate(ref: .community(path), definition: definition, origin: "Viaduct", file: path)
            result.bundled.append(candidate)
            result.bytes[candidate.ref] = bytes
        }
        result.candidates = DefinitionCandidate.rank(found, product: identity.product) + result.bundled
        return result
    }
}
