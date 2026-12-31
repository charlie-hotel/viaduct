import AppKit
import SwiftUI
import Testing
@testable import Viaduct
@testable import ViaductCore

@MainActor
@Suite struct RenderTests {
    @Test func boardRenders() throws {
        let definition = try KeyboardDefinition.parse(try fixture("ansi60.json"))
        var keymap = Keymap(layers: 2, rows: 5, columns: 15)
        let names = ["KC_GRV", "KC_1", "KC_2", "KC_3", "KC_4", "KC_5", "KC_6", "KC_7", "KC_8", "KC_9", "KC_0", "KC_MINS", "KC_EQL", "KC_BSPC", "KC_NO",
                     "KC_TAB", "KC_Q", "KC_W", "KC_E", "KC_R", "KC_T", "KC_Y", "KC_U", "KC_I", "KC_O", "KC_P", "KC_LBRC", "KC_RBRC", "KC_BSLS", "KC_NO",
                     "KC_CAPS", "KC_A", "KC_S", "KC_D", "KC_F", "KC_G", "KC_H", "KC_J", "KC_K", "KC_L", "KC_SCLN", "KC_QUOT", "KC_ENT", "KC_NO", "KC_NO",
                     "KC_LSFT", "KC_Z", "KC_X", "KC_C", "KC_V", "KC_B", "KC_N", "KC_M", "KC_COMM", "KC_DOT", "KC_SLSH", "KC_RSFT", "KC_NO", "KC_NO", "KC_NO",
                     "KC_LCTL", "KC_LGUI", "KC_LALT", "KC_SPC", "KC_RALT", "KC_RGUI", "KC_APP", "KC_RCTL", "KC_NO", "KC_NO", "KC_NO", "KC_NO", "KC_NO", "KC_NO", "KC_NO"]
        for (index, name) in names.enumerated() { keymap[0, UInt8(index / 15), UInt8(index % 15)] = .named(name) }
        keymap[0, 2, 0] = .modTap(.leftCtrl, key: "KC_ESC")
        keymap[0, 4, 3] = .layerTap(layer: 1, key: "KC_SPC")
        keymap[0, 4, 6] = .layer(.momentary, 1)
        var keyboard = try Keyboard(definition: definition, keymap: keymap, layoutOptions: 0, keycodeVersion: .v0_0_7)
        keyboard.encoderMap = [[KnobTurns(counterClockwise: .named("KC_VOLD"), clockwise: .named("KC_VOLU"))]]
        let info = HIDDeviceInfo(id: 1, manufacturer: "Fixture", product: "Fixture 60", serialNumber: "", vendorId: 0xFEED,
                                 productId: 0x60, usagePage: 0xFF60, usage: 0x61, releaseNumber: 1)
        let session = BoardSession(info: info, keyboard: keyboard)
        session.selectedKey = 17
        for scheme in [ColorScheme.light, .dark] {
            let view = BoardCanvas(session: session, host: .us, interactive: false)
                .frame(width: 1000, height: 380)
                .background(Color(nsColor: .windowBackgroundColor))
                .environment(\.colorScheme, scheme)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.nsImage)
            let tiff = try #require(image.tiffRepresentation)
            let data = try #require(NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]))
            if let folder = ProcessInfo.processInfo.environment["VIADUCT_RENDER_DIR"] {
                try data.write(to: URL(fileURLWithPath: folder).appendingPathComponent("board-\(scheme == .light ? "light" : "dark").png"))
            }
            #expect(image.size.width == 1000)
        }
    }
}

@Suite struct ShippedBundleTests {
    @Test func shippedBundlesLoad() throws {
        let folder = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Viaduct/Resources")
        let official = try ViaDefinitionBundle(Array(try Data(contentsOf: folder.appendingPathComponent("via_definitions.tar.xz"))))
        #expect(official.manifest?.v3 == 2029)
    }
}

@MainActor
@Suite struct FeatureSessionTests {
    private func session(_ board: KeyboardSimulator, id: UInt64) async throws -> (BoardSession, VialProtocol) {
        let handle = VialProtocol(channel: board)
        let keyboard = try #require(try await BoardLoader.load(handle, identity: DeviceIdentity()).keyboard)
        let info = HIDDeviceInfo(id: id, manufacturer: "", product: "Fixture", serialNumber: "", vendorId: 0xFEED,
                                 productId: 1, usagePage: 0xFF60, usage: 0x61, releaseNumber: 1)
        let session = BoardSession(info: info, keyboard: keyboard)
        session.protocolHandle = handle
        return (session, handle)
    }

    private func simulatedVialBoard() throws -> KeyboardSimulator {
        let board = KeyboardSimulator()
        board.vialVersion = 6
        board.viaVersion = 9
        board.compressedDefinition = try fixture("vial.json.xz")
        board.keymap = Array(repeating: 0x0004, count: 12)
        board.encoders = [[0, 0], [0, 0]]
        return board
    }

    @Test func tapDanceWriteReadsBack() async throws {
        let board = try simulatedVialBoard()
        board.tapDances = [Vial.TapDanceEntry(tappingTerm: 200)]
        let (session, _) = try await session(board, id: 2)
        #expect(session.sections.map(\.0).contains(.tapDance))
        let dance = TapDance(actions: [.named("KC_A"), .named("KC_LCTL"), nil, nil], tappingTerm: 180)
        session.setTapDance(0, dance, undo: nil)
        for _ in 0..<50 where session.busy > 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(board.tapDances[0] == Vial.TapDanceEntry(onTap: 0x0004, onHold: 0x00E0, tappingTerm: 180))
        #expect(session.keyboard?.tapDances[0] == dance)
        #expect(session.features.message == nil)
    }

    @Test func macroWriteReadsBack() async throws {
        let board = try simulatedVialBoard()
        board.macroCount = 2
        let (session, _) = try await session(board, id: 3)
        session.loadMacros()
        for _ in 0..<50 where !session.features.macrosLoaded { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.features.macros == [[], []])
        let macro: Macro = [.text("hi"), .key(.modified(.leftCtrl, key: "KC_C")), .wait(50)]
        session.setMacro(1, macro, undo: nil)
        for _ in 0..<50 where session.busy > 0 { try await Task.sleep(for: .milliseconds(10)) }
        #expect(session.features.message == nil)
        let decoded = MacroCodec.decode(board.macroBuffer, count: 2, format: .vialExtended)
        #expect(MacroSteps.steps(of: decoded[1], session.macroContext!) == macro)
        #expect(board.macroBuffer.last == 0)
    }
}
