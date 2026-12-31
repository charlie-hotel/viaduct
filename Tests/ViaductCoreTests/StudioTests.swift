import Foundation
import Testing
@testable import Viaduct
@testable import ViaductCore

@Suite struct StudioFramingTests {
    @Test func escapesControlBytes() {
        let payload: [UInt8] = [0x01, 0xAB, 0x02, 0xAC, 0xAD, 0x03]
        let framed = StudioFraming.encode(payload)
        #expect(framed == [0xAB, 0x01, 0xAC, 0xAB, 0x02, 0xAC, 0xAC, 0xAC, 0xAD, 0x03, 0xAD])
        var decoder = StudioFraming.Decoder()
        #expect(decoder.feed(framed) == [payload])
    }

    @Test func reassemblesSplitFramesAndSkipsNoise() {
        let first = StudioFraming.encode([0x10, 0xAD])
        let second = StudioFraming.encode([0x20])
        var decoder = StudioFraming.Decoder()
        let stream = [0x55, 0x66] + first + second
        var frames: [[UInt8]] = []
        for byte in stream { frames += decoder.feed([byte]) }
        #expect(frames == [[0x10, 0xAD], [0x20]])
        #expect(decoder.discarded == 2)
    }
}

@Suite struct StudioModelTests {
    @Test func hidUsagePacking() {
        let value = HIDUsage.make(page: HIDUsage.keyboardPage, id: 0x04, mods: [.leftShift, .rightGui])
        #expect(value == 0x8207_0004)
        #expect(HIDUsage.page(value) == 0x07)
        #expect(HIDUsage.id(value) == 0x04)
        #expect(HIDUsage.mods(value) == [.leftShift, .rightGui])
    }

    @Test func parameterAcceptance() {
        let usage = StudioParameter(name: "Key", kind: .hidUsage(keyboardMax: 0xFF, consumerMax: 0xFFF))
        #expect(usage.accepts(0x0007_0004, layerIDs: []))
        #expect(usage.accepts(0x000C_00CD, layerIDs: []))
        #expect(!usage.accepts(0x0001_0081, layerIDs: []))
        let layer = StudioParameter(name: "Layer", kind: .layer)
        #expect(layer.accepts(2, layerIDs: [0, 2]))
        #expect(!layer.accepts(1, layerIDs: [0, 2]))
        let range = StudioParameter(name: "Level", kind: .range(-3, 3))
        #expect(range.accepts(UInt32(bitPattern: -2), layerIDs: []))
        #expect(!range.accepts(4, layerIDs: []))
    }

    @Test func dependentSecondParameter() {
        let bluetooth = StudioBehavior(id: 7, name: "Bluetooth", sets: [
            StudioParameterSet(param1: [StudioParameter(name: "Clear", kind: .constant(0))], param2: []),
            StudioParameterSet(param1: [StudioParameter(name: "Select", kind: .constant(3))],
                               param2: [StudioParameter(name: "Profile", kind: .range(0, 4))]),
        ])
        #expect(bluetooth.param1Options.count == 2)
        #expect(bluetooth.param2Options(param1: 0, layerIDs: []).isEmpty)
        #expect(bluetooth.param2Options(param1: 3, layerIDs: []) == [StudioParameter(name: "Profile", kind: .range(0, 4))])
    }

    @Test func physicalKeyUnits() {
        var attributes = Zmk_Keymap_KeyPhysicalAttrs()
        attributes.width = 150
        attributes.height = 100
        attributes.x = 225
        attributes.y = 100
        attributes.r = 1500
        attributes.rx = 300
        attributes.ry = 200
        let key = StudioPhysicalLayout.key(attributes)
        #expect(key.width == 1.5 && key.x == 2.25 && key.y == 1)
        #expect(key.rotation == 15 && key.rotationX == 3 && key.rotationY == 2)
    }
}

final class FakeStudioTransport: StudioTransport, @unchecked Sendable {
    let kind = StudioTransportKind.usb
    let label = "Fake"
    private let lock = NSLock()
    private var decoder = StudioFraming.Decoder()
    private var continuation: AsyncStream<[UInt8]>.Continuation?
    private let respond: @Sendable (Zmk_Studio_Request) -> [Zmk_Studio_Response]

    init(respond: @escaping @Sendable (Zmk_Studio_Request) -> [Zmk_Studio_Response]) {
        self.respond = respond
    }

    func open() async throws -> AsyncStream<[UInt8]> {
        let (stream, continuation) = AsyncStream<[UInt8]>.makeStream()
        lock.withLock { self.continuation = continuation }
        return stream
    }

    func write(_ bytes: [UInt8]) async throws {
        let frames = lock.withLock { decoder.feed(bytes) }
        for frame in frames {
            let request = try Zmk_Studio_Request(serializedBytes: frame)
            for response in respond(request) {
                let encoded: [UInt8] = try response.serializedBytes()
                let framed = StudioFraming.encode(encoded)
                let continuation = lock.withLock { self.continuation }
                continuation?.yield(Array(framed.prefix(3)))
                continuation?.yield(Array(framed.dropFirst(3)))
            }
        }
    }

    func close() {
        lock.withLock { continuation?.finish() }
    }
}

@Suite struct StudioClientTests {
    static func reply(_ id: UInt32, _ build: (inout Zmk_Studio_RequestResponse) -> Void) -> Zmk_Studio_Response {
        var reply = Zmk_Studio_RequestResponse()
        reply.requestID = id
        build(&reply)
        var response = Zmk_Studio_Response()
        response.requestResponse = reply
        return response
    }

    @Test func requestsNotificationsAndErrors() async throws {
        let transport = FakeStudioTransport { request in
            switch request.subsystem {
            case .core(let core):
                switch core.requestType {
                case .getDeviceInfo:
                    var info = Zmk_Core_GetDeviceInfoResponse()
                    info.name = "Corne"
                    var response = Zmk_Core_Response()
                    response.getDeviceInfo = info
                    var notification = Zmk_Studio_Response()
                    var core = Zmk_Core_Notification()
                    core.lockStateChanged = .zmkStudioCoreLockStateUnlocked
                    notification.notification.core = core
                    return [notification, Self.reply(request.requestID) { $0.core = response }]
                default:
                    return []
                }
            case .keymap:
                var meta = Zmk_Meta_Response()
                meta.simpleError = .unlockRequired
                return [Self.reply(request.requestID) { $0.meta = meta }]
            default:
                return []
            }
        }
        let client = StudioClient(transport: transport)
        try await client.connect()
        let info = try await client.deviceInfo()
        #expect(info.name == "Corne")
        var iterator = client.notifications.makeAsyncIterator()
        #expect(await iterator.next() == .lockState(unlocked: true))
        await #expect(throws: StudioError.self) { _ = try await client.keymap() }
        do {
            _ = try await client.keymap()
        } catch let error as StudioError {
            #expect(error.kind == .unlockRequired)
        }
        await client.close()
    }
}

@MainActor
@Suite struct StudioKeycodeTests {
    static func board() -> StudioBoard {
        let usage = StudioParameter(name: "Key", kind: .hidUsage(keyboardMax: 0xFF, consumerMax: 0xFFF))
        let layer = StudioParameter(name: "Layer", kind: .layer)
        func behavior(_ id: UInt32, _ name: String, _ first: [StudioParameter], _ second: [StudioParameter] = []) -> StudioBehavior {
            StudioBehavior(id: id, name: name, sets: first.isEmpty ? [] : [StudioParameterSet(param1: first, param2: second)])
        }
        var keymap = Zmk_Keymap_Keymap()
        for id in [UInt32(0), 3] {
            var entry = Zmk_Keymap_Layer()
            entry.id = id
            entry.bindings = [Zmk_Keymap_BehaviorBinding()]
            keymap.layers.append(entry)
        }
        return StudioBoard(name: "Test", serialNumber: [], behaviors: [
            behavior(1, "Key Press", [usage]), behavior(2, "Momentary Layer", [layer]), behavior(3, "Layer-Tap", [layer], [usage]),
            behavior(4, "Mod-Tap", [usage], [usage]), behavior(5, "Transparent", []), behavior(6, "None", []),
            behavior(7, "Bluetooth", [StudioParameter(name: "Clear", kind: .constant(0))]),
        ], keymap: StudioBoardLoader.keymap(keymap), layouts: [], activeLayout: 0, unsavedChanges: false)
    }

    @Test func expressionsRoundTrip() {
        let board = Self.board()
        let cases: [(String, StudioBinding)] = [
            ("KC_A", StudioBinding(behavior: 1, param1: 0x0007_0004)),
            ("LSFT(KC_1)", StudioBinding(behavior: 1, param1: 0x0207_001E)),
            ("KC_VOLU", StudioBinding(behavior: 1, param1: 0x000C_00E9)),
            ("MO(1)", StudioBinding(behavior: 2, param1: 3)),
            ("LT(1,KC_SPC)", StudioBinding(behavior: 3, param1: 3, param2: 0x0007_002C)),
            ("KC_TRNS", StudioBinding(behavior: 5)),
            ("KC_NO", StudioBinding(behavior: 6)),
        ]
        for (text, expected) in cases {
            let parsed = StudioKeycodes.parse(text, board: board)
            #expect(parsed == expected, "\(text)")
            #expect(parsed.map { StudioKeycodes.text(for: $0, board: board) } == text, "\(text)")
        }
        let modTap = StudioKeycodes.binding(for: .modTap(.leftCtrl, key: "KC_A"), board: board)
        #expect(modTap == StudioBinding(behavior: 4, param1: 0x0007_00E0, param2: 0x0007_0004))
        #expect(modTap.flatMap { StudioKeycodes.keycode(for: $0, board: board) } == .modTap(.leftCtrl, key: "KC_A"))
        let bluetooth = StudioBinding(behavior: 7)
        #expect(StudioKeycodes.text(for: bluetooth, board: board) == "zmk:7:0:0")
        #expect(StudioKeycodes.parse("zmk:7:0:0", board: board) == bluetooth)
        #expect(StudioKeycodes.parse("TD(1)", board: board) == nil)
    }
}
