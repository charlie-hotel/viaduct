import CryptoKit
import Foundation
import Observation
import ViaductCore

struct SidebarItem: Hashable {
    let device: UInt64
    let section: BoardSection
}

@MainActor
@Observable
final class AppModel {
    private(set) var devices: [HIDDeviceInfo] = []
    private(set) var sessions: [UInt64: BoardSession] = [:]
    private(set) var studioSessions: [UInt64: StudioSession] = [:]
    var selection: SidebarItem?

    var selectedDevice: UInt64? { selection?.device }
    private(set) var host: HostLayout = HostLayout.current() ?? .us
    private(set) var library: DefinitionLibrary?
    private(set) var libraryError: String?
    private(set) var libraryRevision = 0
    private(set) var sources = BoardLoader.DefinitionSources()
    private(set) var bundlesLoaded = false

    @ObservationIgnored private let monitor = HIDDeviceMonitor()
    @ObservationIgnored private var monitorTask: Task<Void, Never>?
    @ObservationIgnored private let serialMonitor = SerialPortMonitor()
    @ObservationIgnored private let bluetooth = StudioBluetoothCentral()
    @ObservationIgnored private var serialTask: Task<Void, Never>?
    @ObservationIgnored private var bluetoothTask: Task<Void, Never>?
    @ObservationIgnored private var layoutObserver: NSObjectProtocol?
    @ObservationIgnored private var bundleWaiters: [CheckedContinuation<Void, Never>] = []

    nonisolated static var supportFolder: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Viaduct", isDirectory: true)
    }

    init() {
        do {
            library = try DefinitionLibrary(folder: Self.supportFolder)
        } catch {
            libraryError = "\(error)"
        }
        let updates = monitor.updates
        monitorTask = Task { [weak self] in
            for await list in updates { self?.update(list) }
        }
        let serialUpdates = serialMonitor.updates
        serialTask = Task { [weak self] in
            for await list in serialUpdates { self?.updateSerial(list) }
        }
        bluetooth.start()
        let bluetoothUpdates = bluetooth.updates
        bluetoothTask = Task { [weak self] in
            for await list in bluetoothUpdates { self?.updateBluetooth(list) }
        }
        layoutObserver = DistributedNotificationCenter.default().addObserver(
            forName: NSNotification.Name("com.apple.Carbon.TISNotifySelectedKeyboardInputSourceChanged"),
            object: nil, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.host = HostLayout.current() ?? .us }
        }
        Task { await loadBundles() }
    }

    var selectedSession: BoardSession? {
        selectedDevice.flatMap { sessions[$0] }
    }

    var selectedStudioSession: StudioSession? {
        selectedDevice.flatMap { studioSessions[$0] }.flatMap { $0.isVisible ? $0 : nil }
    }

    var visibleStudioSessions: [StudioSession] {
        studioSessions.values.filter(\.isVisible).sorted { $0.id < $1.id }
    }

    private func isPresent(_ id: UInt64) -> Bool {
        sessions[id] != nil || studioSessions[id]?.isVisible == true
    }

    func ensureSelection() {
        if let selected = selectedDevice, !isPresent(selected) { selection = nil }
        guard selection == nil else { return }
        if let first = devices.first?.id ?? visibleStudioSessions.first?.id {
            selection = SidebarItem(device: first, section: .keymap)
        }
    }

    private func updateSerial(_ list: [SerialPortInfo]) {
        let present = Set(list.map(\.id))
        for (id, session) in studioSessions where session.kind == .usb && !present.contains(id) {
            session.close()
            studioSessions[id] = nil
        }
        for port in list where studioSessions[port.id] == nil {
            let session = StudioSession(id: port.id, transport: SerialStudioTransport(port: port))
            studioSessions[port.id] = session
            session.start()
        }
        ensureSelection()
    }

    private func updateBluetooth(_ list: [BluetoothBoardInfo]) {
        let present = Set(list.map(\.id))
        for (id, session) in studioSessions where session.kind == .bluetooth && !present.contains(id) {
            session.close()
            studioSessions[id] = nil
        }
        for board in list where studioSessions[board.id] == nil {
            let session = StudioSession(id: board.id, transport: bluetooth.transport(for: board))
            studioSessions[board.id] = session
            session.start()
        }
        ensureSelection()
    }

    private func update(_ list: [HIDDeviceInfo]) {
        devices = list
        let present = Set(list.map(\.id))
        for (id, session) in sessions where !present.contains(id) {
            session.close()
            sessions[id] = nil
        }
        for info in list where sessions[info.id] == nil {
            let session = BoardSession(info: info, app: self)
            sessions[info.id] = session
            session.start()
        }
        ensureSelection()
    }

    nonisolated private static func bundleURL(_ name: String) -> URL? {
        let support = supportFolder.appendingPathComponent(name)
        if FileManager.default.fileExists(atPath: support.path) { return support }
        #if SWIFT_PACKAGE
        return Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Resources")
        #else
        return Bundle.main.url(forResource: name, withExtension: nil, subdirectory: "Resources")
        #endif
    }

    private func loadBundles() async {
        let loaded = await Task.detached(priority: .utility) {
            () -> (ViaDefinitionBundle?, CommunityDefinitionBundle?, [String: [UInt8]]) in
            let official = Self.bundleURL("via_definitions.tar.xz")
                .flatMap { try? Data(contentsOf: $0) }.flatMap { try? ViaDefinitionBundle(Array($0)) }
            let community = Self.bundleURL("community_definitions.tar.xz")
                .flatMap { try? Data(contentsOf: $0) }.flatMap { try? CommunityDefinitionBundle(Array($0)) }
            var extra: [String: [UInt8]] = [:]
            if let folder = Self.bundleURL("Definitions"),
               let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) {
                for file in files where file.pathExtension == "json" {
                    if let data = try? Data(contentsOf: file) { extra[file.lastPathComponent] = Array(data) }
                }
            }
            return (official, community, extra)
        }.value
        sources.official = loaded.0
        sources.community = loaded.1
        sources.extra = loaded.2
        bundlesLoaded = true
        let waiters = bundleWaiters
        bundleWaiters.removeAll()
        waiters.forEach { $0.resume() }
        for session in sessions.values where session.isWaitingForDefinition { session.start() }
        if loaded.1 == nil { await downloadCommunityBundle() }
    }

    nonisolated static let communityRepository = "mymakercorner/nazg-community-definitions"
    nonisolated static let communityAsset = "community_definitions.tar.xz"

    nonisolated private static func communityPin() -> (tag: String, digest: String)? {
        guard let url = bundleURL("community-definitions.release"), let text = try? String(contentsOf: url, encoding: .utf8) else {
            return nil
        }
        var fields: [String: String] = [:]
        for line in text.split(separator: "\n") {
            let parts = line.split(separator: " ", maxSplits: 1).map { String($0).trimmingCharacters(in: .whitespaces) }
            if parts.count == 2 { fields[parts[0]] = parts[1] }
        }
        guard let tag = fields["tag"], let digest = fields["sha256"] else { return nil }
        return (tag, digest.lowercased())
    }

    private func downloadCommunityBundle() async {
        guard let pin = Self.communityPin(),
              let url = URL(string: "https://github.com/\(Self.communityRepository)/releases/download/\(pin.tag)/\(Self.communityAsset)") else {
            return
        }
        let result = await Task.detached(priority: .utility) { () -> CommunityDefinitionBundle? in
            guard let (data, response) = try? await URLSession.shared.data(from: url),
                  (response as? HTTPURLResponse)?.statusCode == 200,
                  SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == pin.digest,
                  let bundle = try? CommunityDefinitionBundle(Array(data)) else { return nil }
            let destination = Self.supportFolder.appendingPathComponent(Self.communityAsset)
            try? FileManager.default.createDirectory(at: Self.supportFolder, withIntermediateDirectories: true)
            try? data.write(to: destination, options: .atomic)
            return bundle
        }.value
        guard let result else { return }
        sources.community = result
        for session in sessions.values where session.isWaitingForDefinition { session.start() }
    }

    func bundlesReady() async {
        if bundlesLoaded { return }
        await withCheckedContinuation { bundleWaiters.append($0) }
    }

    func definitionSources(for identity: DeviceIdentity) -> BoardLoader.DefinitionSources {
        var result = sources
        result.user = (try? library?.candidates(vendorId: identity.vendorId, productId: identity.productId)) ?? []
        return result
    }

    func chosenDefinition(for identity: DeviceIdentity) -> DefinitionRef? {
        library?.findChoice(identity)?.definition
    }

    func remember(_ ref: DefinitionRef, for identity: DeviceIdentity) {
        try? library?.choose(identity, ref)
    }

    @discardableResult
    func importDefinitions(_ urls: [URL]) -> [String] {
        guard let library else { return [libraryError ?? "The definitions library isn’t available."] }
        var messages: [String] = []
        let now = ISO8601DateFormatter().string(from: Date())
        for url in urls {
            let access = url.startAccessingSecurityScopedResource()
            defer { if access { url.stopAccessingSecurityScopedResource() } }
            do {
                let bytes = Array(try Data(contentsOf: url))
                if let same = library.findSameBoard(try KeyboardDefinition.parse(bytes)) {
                    try library.replace(same.id, with: bytes, origin: url.path)
                    messages.append("Replaced \(same.name) with \(url.lastPathComponent).")
                } else {
                    let entry = try library.importDefinition(bytes, origin: url.path, added: now)
                    messages.append("Imported \(entry.name).")
                }
            } catch {
                messages.append("\(url.lastPathComponent) was not imported: \(error).")
            }
        }
        libraryRevision += 1
        for session in sessions.values where session.isWaitingForDefinition { session.start() }
        return messages
    }

    func removeDefinition(_ id: UInt32) throws {
        try library?.remove(id)
        libraryRevision += 1
    }

    func restoreDefinition(_ id: UInt32) throws {
        try library?.restorePrevious(id)
        libraryRevision += 1
    }
}
