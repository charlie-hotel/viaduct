import Foundation
import SwiftProtobuf

public struct StudioError: Error, Sendable, CustomStringConvertible {
    public enum Kind: Sendable, Equatable {
        case unlockRequired
        case notFound
        case decodeFailed
        case encodeFailed
        case generic
        case noResponse
        case timeout
        case disconnected
        case unexpected
    }

    public let kind: Kind
    public let detail: String

    public init(_ kind: Kind, _ detail: String) {
        self.kind = kind
        self.detail = detail
    }

    public var description: String { detail }

    static func from(_ condition: Zmk_Meta_ErrorConditions) -> StudioError {
        switch condition {
        case .unlockRequired: StudioError(.unlockRequired, "Unlock the keyboard first.")
        case .rpcNotFound: StudioError(.notFound, "The keyboard doesn’t support this request.")
        case .msgDecodeFailed: StudioError(.decodeFailed, "The keyboard couldn’t read the request.")
        case .msgEncodeFailed: StudioError(.encodeFailed, "The keyboard couldn’t send its reply.")
        default: StudioError(.generic, "The keyboard reported an error.")
        }
    }
}

public enum StudioNotification: Sendable, Equatable {
    case lockState(unlocked: Bool)
    case unsavedChanges(Bool)
}

public actor StudioClient {
    public static let requestTimeout: Duration = .seconds(5)

    private let transport: any StudioTransport
    private var decoder = StudioFraming.Decoder()
    private var nextRequestID: UInt32 = 0
    private var pending: (id: UInt32, continuation: CheckedContinuation<Zmk_Studio_RequestResponse, Error>)?
    private var waiting: [CheckedContinuation<Void, Never>] = []
    private var busy = false
    private var readTask: Task<Void, Never>?
    private var notificationContinuation: AsyncStream<StudioNotification>.Continuation?
    private var closed = false
    public nonisolated let notifications: AsyncStream<StudioNotification>

    public init(transport: any StudioTransport) {
        self.transport = transport
        let (stream, continuation) = AsyncStream<StudioNotification>.makeStream()
        notifications = stream
        notificationContinuation = continuation
    }

    public func connect() async throws {
        let incoming = try await transport.open()
        readTask = Task { [weak self] in
            for await chunk in incoming {
                await self?.receive(chunk)
            }
            await self?.disconnected()
        }
    }

    public func close() {
        closed = true
        readTask?.cancel()
        transport.close()
        failPending(StudioError(.disconnected, "The connection was closed."))
        notificationContinuation?.finish()
    }

    private func disconnected() {
        failPending(StudioError(.disconnected, "The keyboard disconnected."))
        notificationContinuation?.finish()
    }

    private func failPending(_ error: Error) {
        if let pending {
            self.pending = nil
            pending.continuation.resume(throwing: error)
        }
    }

    private func receive(_ chunk: [UInt8]) {
        for frame in decoder.feed(chunk) {
            guard let response = try? Zmk_Studio_Response(serializedBytes: frame) else { continue }
            switch response.type {
            case .requestResponse(let reply):
                if let pending, pending.id == reply.requestID {
                    self.pending = nil
                    pending.continuation.resume(returning: reply)
                }
            case .notification(let notification):
                switch notification.subsystem {
                case .core(let core):
                    if case .lockStateChanged(let state) = core.notificationType {
                        notificationContinuation?.yield(.lockState(unlocked: state == .zmkStudioCoreLockStateUnlocked))
                    }
                case .keymap(let keymap):
                    if case .unsavedChangesStatusChanged(let unsaved) = keymap.notificationType {
                        notificationContinuation?.yield(.unsavedChanges(unsaved))
                    }
                case nil:
                    break
                }
            case nil:
                break
            }
        }
    }

    private func acquire() async {
        if !busy {
            busy = true
            return
        }
        await withCheckedContinuation { waiting.append($0) }
    }

    private func release() {
        if waiting.isEmpty {
            busy = false
        } else {
            waiting.removeFirst().resume()
        }
    }

    public func call(_ build: (inout Zmk_Studio_Request) -> Void) async throws -> Zmk_Studio_RequestResponse {
        await acquire()
        defer { release() }
        guard !closed else { throw StudioError(.disconnected, "The connection was closed.") }
        var request = Zmk_Studio_Request()
        request.requestID = nextRequestID
        nextRequestID &+= 1
        build(&request)
        let bytes: [UInt8]
        do {
            bytes = try request.serializedBytes()
        } catch {
            throw StudioError(.encodeFailed, "The request couldn’t be prepared.")
        }
        let id = request.requestID
        let timeout = Task { [weak self] in
            try? await Task.sleep(for: Self.requestTimeout)
            await self?.expire(id)
        }
        defer { timeout.cancel() }
        let reply: Zmk_Studio_RequestResponse = try await withCheckedThrowingContinuation { continuation in
            pending = (id, continuation)
            Task {
                do {
                    try await transport.write(StudioFraming.encode(bytes))
                } catch {
                    self.writeFailed(id, error)
                }
            }
        }
        if case .meta(let meta) = reply.subsystem {
            switch meta.responseType {
            case .noResponse: throw StudioError(.noResponse, "The keyboard sent no response.")
            case .simpleError(let condition): throw StudioError.from(condition)
            case nil: throw StudioError(.unexpected, "The keyboard reported an unknown error.")
            }
        }
        return reply
    }

    private func expire(_ id: UInt32) {
        guard let pending, pending.id == id else { return }
        self.pending = nil
        pending.continuation.resume(throwing: StudioError(.timeout, "The keyboard didn’t respond in time."))
    }

    private func writeFailed(_ id: UInt32, _ error: Error) {
        guard let pending, pending.id == id else { return }
        self.pending = nil
        pending.continuation.resume(throwing: error)
    }

    private func core(_ build: (inout Zmk_Core_Request) -> Void) async throws -> Zmk_Core_Response {
        let reply = try await call { request in
            var core = Zmk_Core_Request()
            build(&core)
            request.core = core
        }
        guard case .core(let response) = reply.subsystem else { throw StudioError(.unexpected, "The keyboard sent an unexpected reply.") }
        return response
    }

    private func behaviors(_ build: (inout Zmk_Behaviors_Request) -> Void) async throws -> Zmk_Behaviors_Response {
        let reply = try await call { request in
            var behaviors = Zmk_Behaviors_Request()
            build(&behaviors)
            request.behaviors = behaviors
        }
        guard case .behaviors(let response) = reply.subsystem else { throw StudioError(.unexpected, "The keyboard sent an unexpected reply.") }
        return response
    }

    private func keymap(_ build: (inout Zmk_Keymap_Request) -> Void) async throws -> Zmk_Keymap_Response {
        let reply = try await call { request in
            var keymap = Zmk_Keymap_Request()
            build(&keymap)
            request.keymap = keymap
        }
        guard case .keymap(let response) = reply.subsystem else { throw StudioError(.unexpected, "The keyboard sent an unexpected reply.") }
        return response
    }

    private static func unexpected() -> StudioError { StudioError(.unexpected, "The keyboard sent an unexpected reply.") }

    public func deviceInfo() async throws -> Zmk_Core_GetDeviceInfoResponse {
        guard case .getDeviceInfo(let info) = try await core({ $0.getDeviceInfo = true }).responseType else { throw Self.unexpected() }
        return info
    }

    public func isUnlocked() async throws -> Bool {
        guard case .getLockState(let state) = try await core({ $0.getLockState = true }).responseType else { throw Self.unexpected() }
        return state == .zmkStudioCoreLockStateUnlocked
    }

    public func lock() async throws {
        _ = try await core { $0.lock = true }
    }

    public func resetSettings() async throws -> Bool {
        guard case .resetSettings(let ok) = try await core({ $0.resetSettings = true }).responseType else { throw Self.unexpected() }
        return ok
    }

    public func behaviorIDs() async throws -> [UInt32] {
        guard case .listAllBehaviors(let list) = try await behaviors({ $0.listAllBehaviors = true }).responseType else {
            throw Self.unexpected()
        }
        return list.behaviors
    }

    public func behaviorDetails(_ id: UInt32) async throws -> Zmk_Behaviors_GetBehaviorDetailsResponse {
        let response = try await behaviors { request in
            var details = Zmk_Behaviors_GetBehaviorDetailsRequest()
            details.behaviorID = id
            request.getBehaviorDetails = details
        }
        guard case .getBehaviorDetails(let details) = response.responseType else { throw Self.unexpected() }
        return details
    }

    public func keymap() async throws -> Zmk_Keymap_Keymap {
        guard case .getKeymap(let keymap) = try await keymap({ $0.getKeymap = true }).responseType else { throw Self.unexpected() }
        return keymap
    }

    public func physicalLayouts() async throws -> Zmk_Keymap_PhysicalLayouts {
        guard case .getPhysicalLayouts(let layouts) = try await keymap({ $0.getPhysicalLayouts = true }).responseType else {
            throw Self.unexpected()
        }
        return layouts
    }

    public func setBinding(layerID: UInt32, position: Int32, binding: Zmk_Keymap_BehaviorBinding) async throws {
        let response = try await keymap { request in
            var set = Zmk_Keymap_SetLayerBindingRequest()
            set.layerID = layerID
            set.keyPosition = position
            set.binding = binding
            request.setLayerBinding = set
        }
        guard case .setLayerBinding(let result) = response.responseType else { throw Self.unexpected() }
        switch result {
        case .setLayerBindingRespOk: return
        case .setLayerBindingRespInvalidLocation: throw StudioError(.generic, "The key position isn’t valid.")
        case .setLayerBindingRespInvalidBehavior: throw StudioError(.generic, "The behavior isn’t valid.")
        case .setLayerBindingRespInvalidParameters: throw StudioError(.generic, "The behavior’s settings aren’t valid.")
        default: throw StudioError(.generic, "The keyboard refused the change.")
        }
    }

    public func hasUnsavedChanges() async throws -> Bool {
        guard case .checkUnsavedChanges(let unsaved) = try await keymap({ $0.checkUnsavedChanges = true }).responseType else {
            throw Self.unexpected()
        }
        return unsaved
    }

    public func saveChanges() async throws {
        guard case .saveChanges(let result) = try await keymap({ $0.saveChanges = true }).responseType else { throw Self.unexpected() }
        switch result.result {
        case .ok: return
        case .err(let code):
            switch code {
            case .saveChangesErrNotSupported: throw StudioError(.generic, "The keyboard can’t save changes.")
            case .saveChangesErrNoSpace: throw StudioError(.generic, "The keyboard has no space left to save changes.")
            default: throw StudioError(.generic, "The keyboard couldn’t save changes.")
            }
        case nil: throw Self.unexpected()
        }
    }

    public func discardChanges() async throws {
        guard case .discardChanges = try await keymap({ $0.discardChanges = true }).responseType else { throw Self.unexpected() }
    }

    public func setActivePhysicalLayout(_ index: UInt32) async throws -> Zmk_Keymap_Keymap {
        guard case .setActivePhysicalLayout(let result) = try await keymap({ $0.setActivePhysicalLayout = index }).responseType else {
            throw Self.unexpected()
        }
        switch result.result {
        case .ok(let keymap): return keymap
        case .err: throw StudioError(.generic, "The keyboard couldn’t switch to that layout.")
        case nil: throw Self.unexpected()
        }
    }

    public func moveLayer(from start: UInt32, to destination: UInt32) async throws -> Zmk_Keymap_Keymap {
        let response = try await keymap { request in
            var move = Zmk_Keymap_MoveLayerRequest()
            move.startIndex = start
            move.destIndex = destination
            request.moveLayer = move
        }
        guard case .moveLayer(let result) = response.responseType else { throw Self.unexpected() }
        switch result.result {
        case .ok(let keymap): return keymap
        case .err: throw StudioError(.generic, "The keyboard couldn’t move the layer.")
        case nil: throw Self.unexpected()
        }
    }

    public func addLayer() async throws -> Zmk_Keymap_AddLayerResponseDetails {
        guard case .addLayer(let result) = try await keymap({ $0.addLayer = Zmk_Keymap_AddLayerRequest() }).responseType else {
            throw Self.unexpected()
        }
        switch result.result {
        case .ok(let details): return details
        case .err(let code):
            throw StudioError(.generic, code == .addLayerErrNoSpace ? "The keyboard has no free layers." : "The keyboard couldn’t add a layer.")
        case nil: throw Self.unexpected()
        }
    }

    public func removeLayer(at index: UInt32) async throws {
        let response = try await keymap { request in
            var remove = Zmk_Keymap_RemoveLayerRequest()
            remove.layerIndex = index
            request.removeLayer = remove
        }
        guard case .removeLayer(let result) = response.responseType else { throw Self.unexpected() }
        if case .err = result.result { throw StudioError(.generic, "The keyboard couldn’t remove the layer.") }
    }

    public func restoreLayer(id: UInt32, at index: UInt32) async throws -> Zmk_Keymap_Layer {
        let response = try await keymap { request in
            var restore = Zmk_Keymap_RestoreLayerRequest()
            restore.layerID = id
            restore.atIndex = index
            request.restoreLayer = restore
        }
        guard case .restoreLayer(let result) = response.responseType else { throw Self.unexpected() }
        switch result.result {
        case .ok(let layer): return layer
        case .err: throw StudioError(.generic, "The keyboard couldn’t restore the layer.")
        case nil: throw Self.unexpected()
        }
    }

    public func renameLayer(id: UInt32, name: String) async throws {
        let response = try await keymap { request in
            var props = Zmk_Keymap_SetLayerPropsRequest()
            props.layerID = id
            props.name = name
            request.setLayerProps = props
        }
        guard case .setLayerProps(let result) = response.responseType else { throw Self.unexpected() }
        if result != .setLayerPropsRespOk { throw StudioError(.generic, "The keyboard couldn’t rename the layer.") }
    }
}
