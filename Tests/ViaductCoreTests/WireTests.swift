import Foundation
import Testing
@testable import ViaductCore

private func vialBoard() throws -> KeyboardSimulator {
    let board = KeyboardSimulator()
    board.vialVersion = 6
    board.viaVersion = 9
    board.compressedDefinition = try fixture("vial.json.xz")
    board.keymap = [0x0029, 0x412C, 0x2104, 0x5221, 0x7705, 0x0001,
                    0x0004, 0x0005, 0x0006, 0x0007, 0x0008, 0x0009]
    board.layoutOptions = 0b10
    board.tapDances = [Vial.TapDanceEntry(onTap: 0x0004, onHold: 0x00E1, tappingTerm: 175)]
    board.combos = [Vial.ComboEntry(inputs: [0x0004, 0x0005, 0, 0], output: 0x0029)]
    board.encoders = [[0x00AA, 0x00A9], [0x0050, 0x004F]]
    board.settings = [QmkSetting.comboTerm: [50, 0], QmkSetting.tapping: [0x02]]
    board.macroCount = 2
    return board
}

@Suite struct WireProtocolTests {
    @Test func replyMatching() async throws {
        let board = KeyboardSimulator()
        board.keymap = Array(repeating: 0x0004, count: 12)
        var stray = [UInt8](repeating: 0, count: 32)
        stray[0] = 0xA3
        board.strayReport = stray
        let via = ViaProtocol(channel: board)
        #expect(try await via.keycode(layer: 1, row: 1, column: 2) == 0x0004)
        #expect(try await via.protocolVersion() == 12)
    }

    @Test func refusedCommands() async throws {
        let board = KeyboardSimulator()
        let via = ViaProtocol(channel: board)
        await #expect(throws: ProtocolError.self) { try await via.encoder(layer: 0, index: 0, clockwise: false) }
        #expect(try await via.supports(.dynamicKeymapGetEncoder, [0, 0, 0]) == false)
        #expect(try await VialProtocol(channel: board).detect() == nil)
    }

    @Test func vialIdentityAndSettings() async throws {
        let board = try vialBoard()
        let vial = VialProtocol(channel: board)
        let identity = try #require(try await vial.detect())
        #expect(identity.protocolVersion == 6 && identity.keyboardUid == 0x0102_0304_0506_0708)
        #expect(try await vial.listQmkSettings() == [QmkSetting.comboTerm, QmkSetting.tapping])
        try await vial.setQmkSetting(QmkSetting.comboTerm, 0x0123)
        #expect(board.settings[QmkSetting.comboTerm] == [0x23, 0x01])
        #expect(try await vial.readQmkSettings() == [QmkSetting.comboTerm: 0x0123, QmkSetting.tapping: 2])
        await #expect(throws: ProtocolError.self) { try await vial.tapDance(4) }
    }

    @Test func descriptorReportID() {
        let hex = "05 01 09 06 A1 01 85 01 05 07 19 E0 29 E7 15 00 25 01 75 01 95 08 81 02 C0 06 43 FF 0A 02 02 A1 01 85 11 75 08 95 13 15 00 26 FF 00 09 02 81 00 09 02 91 00 C0 06 60 FF 09 61 A1 01 85 21 15 00 26 FF 00 75 08 95 20 09 62 81 02 09 63 91 02 C0 06 60 FF 09 71 A1 01 85 22 15 00 26 FF 00 75 08 95 14 09 72 81 02 95 14 09 73 91 02 C0"
        let bytes = hex.split(separator: " ").compactMap { UInt8($0, radix: 16) }
        #expect(RawHID.reportID(descriptor: bytes) == 0x21)
        let plain: [UInt8] = [0x06, 0x60, 0xFF, 0x09, 0x61, 0xA1, 0x01, 0x09, 0x62, 0x15, 0x00, 0x26, 0xFF, 0x00, 0x95, 0x20,
                              0x75, 0x08, 0x81, 0x02, 0xC0]
        #expect(RawHID.reportID(descriptor: plain) == 0)
    }

    @Test func matrixState() {
        let state = Via.SwitchMatrixState(rows: 2, columns: 10, bytes: [0b10, 0b1000_0001, 0, 0])
        #expect(state.isPressed(row: 0, column: 9) && state.isPressed(row: 0, column: 0) && state.isPressed(row: 0, column: 7))
        #expect(!state.isPressed(row: 0, column: 8) && !state.isPressed(row: 1, column: 0))
    }
}

@Suite struct BoardLoadingTests {
    @Test func vialBoardLoads() async throws {
        let board = try vialBoard()
        let load = try await BoardLoader.load(VialProtocol(channel: board), identity: DeviceIdentity())
        let keyboard = try #require(load.keyboard)
        #expect(load.isVial && load.lock?.unlocked == true)
        #expect(load.exportable == (try fixture("vial.json")))
        #expect(keyboard.keycodeVersion == .v0_0_7)
        #expect(keyboard.keymap[0, 0, 1] == .layerTap(layer: 1, key: "KC_SPC"))
        #expect(keyboard.keymap[0, 1, 1] == .macro(5))
        #expect(keyboard.layoutSelection == [1, 0])
        #expect(keyboard.tapDances == [TapDance(actions: [.named("KC_A"), .named("KC_LSFT"), nil, nil], tappingTerm: 175)])
        #expect(keyboard.combos == [Combo(inputs: [.named("KC_A"), .named("KC_B"), nil, nil], output: .named("KC_ESC"))])
        #expect(keyboard.turn(knob: 0, clockwise: true, layer: 1) == .named("KC_RGHT"))
        #expect(keyboard.report.hasQmkSettings && keyboard.comboTerm == 50)
    }

    @Test func viaBoardNeedsChoice() async throws {
        let board = KeyboardSimulator()
        board.keymap = Array(repeating: 0x0004, count: 12)
        let identity = DeviceIdentity(vendorId: 0xFEED, productId: 0x0001, product: "Fixture 2x3")
        let nothing = try await BoardLoader.load(VialProtocol(channel: board), identity: identity)
        #expect(nothing.keyboard == nil && nothing.candidates.isEmpty)
        let sources = BoardLoader.DefinitionSources(official: try ViaDefinitionBundle(try fixture("via-bundle.tar.xz")),
                                                    community: try CommunityDefinitionBundle(try fixture("community-bundle.tar.xz")))
        let choice = try await BoardLoader.load(VialProtocol(channel: board), identity: identity, sources: sources)
        #expect(choice.keyboard == nil && choice.candidates.count == 2)
        let picked = try await BoardLoader.load(VialProtocol(channel: board), identity: identity, sources: sources,
                                                chosen: .official("v3/4276944897.json"))
        let keyboard = try #require(picked.keyboard)
        #expect(!picked.isVial && keyboard.keycodeVersion == .v0_0_8 && picked.used == 1)
        let stored = try await KeymapCodec.write(.modTap(.leftAlt, key: "KC_F"), layer: 0, row: 1, column: 2,
                                                 version: keyboard.keycodeVersion, on: VialProtocol(channel: board))
        #expect(stored == .modTap(.leftAlt, key: "KC_F") && board.keymap[5] == 0x2409)
    }

    @Test func reportedKeycodeVersion() async throws {
        let board = KeyboardSimulator()
        board.viaVersion = 13
        board.keycodesVersion = 0x0000_0009
        board.keymap = Array(repeating: 0, count: 12)
        let keyboard = try await Via.loadKeyboard(ViaProtocol(channel: board), definition: try KeyboardDefinition.parse(try fixture("vial.json")))
        #expect(keyboard.keycodeVersion == .v0_0_9)
    }
}

@Suite struct MacroStorageTests {
    let samples: [[MacroAction]] = [
        [MacroAction(.character, 0x68), MacroAction(.character, 0x69), MacroAction(.tap, 0x28)],
        [MacroAction(.press, 0xE0), MacroAction(.tap, 0x06), MacroAction(.release, 0xE0), MacroAction(.wait, 1234)],
    ]

    @Test func formatsRoundTrip() throws {
        for format in [MacroFormat.via, .vialBasic, .vialExtended] {
            let bytes = try MacroCodec.encode(samples, format: format)
            #expect(MacroCodec.decode(bytes, count: 2, format: format) == samples)
            #expect(MacroCodec.macrosEnd(bytes, count: 2) == bytes.count)
        }
        #expect(try MacroCodec.encode([samples[1]], format: .via) == [1, 2, 0xE0, 1, 1, 0x06, 1, 3, 0xE0, 1, 4, 0x31, 0x32, 0x33, 0x34, 0x7C, 0])
        #expect(try MacroCodec.encode([[MacroAction(.wait, 300)]], format: .vialBasic) == [1, 4, 46, 2, 0])
        #expect(throws: InvalidArgumentError.self) { try MacroCodec.encode([[MacroAction(.wait, 5)]], format: .unprefixed) }
        #expect(throws: InvalidArgumentError.self) { try MacroCodec.encode([[MacroAction(.tap, 0x0204)]], format: .vialBasic) }
        let wide = try MacroCodec.encode([[MacroAction(.tap, 0x0204), MacroAction(.tap, 0x0500)]], format: .vialExtended)
        #expect(wide == [1, 5, 0x04, 0x02, 1, 5, 0x05, 0xFF, 0])
        #expect(MacroCodec.decode(wide, count: 1, format: .vialExtended) == [[MacroAction(.tap, 0x0204), MacroAction(.tap, 0x0500)]])
    }

    @Test func stepsForUSLayout() {
        let context = MacroContext(format: .vialBasic, version: .v0_0_7, host: .us)
        let macro: Macro = [.text("Hi!"), .key(.modified(.leftCtrl, key: "KC_C")), .wait(20), .press(.named("KC_LSFT"))]
        let writing = MacroSteps.actions(of: macro, context)
        #expect(writing.problems.isEmpty)
        #expect(MacroSteps.steps(of: writing.actions, context) == macro)
        let rejected = MacroSteps.actions(of: [.text("é"), .key(.layer(.momentary, 1))], context)
        #expect(rejected.problems.map(\.step) == [0, 1])
        let unprefixed = MacroSteps.actions(of: [.wait(10)], MacroContext(format: .unprefixed, version: .v0_0_7, host: .us))
        #expect(unprefixed.problems.first?.what == "This keyboard’s firmware doesn’t support waits in macros.")
    }

    @Test func stepsForOtherLayout() {
        var legends = HostLayout.us.legends
        legends["KC_Y"] = HostLegend("z", "Z")
        legends["KC_Z"] = HostLegend("y", "Y")
        legends["KC_2"] = HostLegend("2", "\"", "@")
        let host = HostLayout(id: "test", name: "Test", legends: legends)
        let context = MacroContext(format: .vialExtended, version: .v0_0_7, host: host)
        let writing = MacroSteps.actions(of: [.text("zY@")], context)
        #expect(writing.actions == [MacroAction(.tap, 0x1C), MacroAction(.tap, 0x021D), MacroAction(.tap, 0x141F)])
        #expect(MacroSteps.steps(of: writing.actions, context) == [.text("zY@")])
    }
}

@Suite struct SavedLayoutTests {
    @Test func vialFileRoundTrip() throws {
        var layout = SavedLayout()
        layout.uid = 0xAABB
        layout.vialProtocol = 6
        layout.viaProtocol = 9
        layout.keycodeVersion = .v0_0_7
        layout.keymap = [[[.named("KC_A"), .layerTap(layer: 2, key: "KC_SPC"), nil], [.modified(.leftShift, key: "KC_1"), .layer(.to, 3), .tapDance(1)]]]
        layout.knobs = [[SavedLayout.Knob(clockwise: .named("KC_VOLU"), counterClockwise: .named("KC_VOLD"))]]
        layout.layoutOptions = 3
        layout.macros = [[MacroAction(.character, 0x61), MacroAction(.tap, 0x2C), MacroAction(.wait, 40)]]
        layout.tapDances = [TapDance(actions: [.named("KC_A"), nil, nil, .named("KC_B")], tappingTerm: 190)]
        layout.combos = [Combo(inputs: [.named("KC_J"), .named("KC_K"), nil, nil], output: .named("KC_ESC"))]
        layout.keyOverrides = [KeyOverride(trigger: .named("KC_BSPC"), replacement: .named("KC_DEL"), layers: 0xFFFF, held: .leftShift,
                                           options: [.activations, .enabled])]
        layout.altRepeatKeys = [AltRepeatKey(lastKey: .named("KC_LEFT"), altKey: .named("KC_RGHT"), options: [.enabled])]
        layout.qmkSettings = [QmkSetting.tappingTerm: 200]
        let read = try Vial.readSavedLayout(Array(Vial.writeSavedLayout(layout).utf8), boardVersion: .v0_0_7)
        #expect(read.unreadableKeys.isEmpty)
        #expect(read.keymap == layout.keymap && read.knobs == layout.knobs && read.macros == layout.macros)
        #expect(read.tapDances == layout.tapDances && read.combos == layout.combos)
        #expect(read.keyOverrides == layout.keyOverrides && read.altRepeatKeys == layout.altRepeatKeys)
        #expect(read.qmkSettings == layout.qmkSettings && read.uid == 0xAABB && read.layoutOptions == 3)
    }

    @Test func viaFile() throws {
        let text = """
        {"name":"Fixture","vendorProductId":4276944897,"macros":["{KC_LCTL,KC_C}x\\\\{y{250}"],
         "layers":[["KC_A","LT(1,KC_SPC)","","KC_EXLM","MO(2)","WHAT"]],"encoders":[[["KC_VOLD","KC_VOLU"]]]}
        """
        let bytes = Array(text.utf8)
        #expect(Via.isSavedLayout(bytes))
        let layout = try Via.readSavedLayout(bytes, table: .v12, boardVersion: .v0_0_8, rows: 2, columns: 3)
        #expect(layout.vendorId == 0xFEED && layout.productId == 0x0001)
        #expect(layout.keymap[0][0] == [.named("KC_A"), .layerTap(layer: 1, key: "KC_SPC"), nil])
        #expect(layout.keymap[0][1][0] == .modified(.leftShift, key: "KC_1"))
        #expect(layout.unreadableKeys.map(\.text) == ["WHAT"])
        #expect(layout.knobs == [[SavedLayout.Knob(clockwise: .named("KC_VOLU"), counterClockwise: .named("KC_VOLD"))]])
        #expect(layout.macros == [[MacroAction(.press, 0xE0), MacroAction(.press, 0x06), MacroAction(.release, 0x06), MacroAction(.release, 0xE0),
                                   MacroAction(.character, 0x78), MacroAction(.character, 0x7B),
                                   MacroAction(.character, 0x79), MacroAction(.wait, 250)]])
        #expect(try Via.readSavedLayout(bytes, table: .v12, boardVersion: .v0_0_8, rows: 3, columns: 3).keymap.isEmpty)
    }

    @Test func compareAndWrite() async throws {
        let board = try vialBoard()
        let vial = VialProtocol(channel: board)
        let keyboard = try #require(try await BoardLoader.load(vial, identity: DeviceIdentity()).keyboard)
        let contents = try await SavedLayoutTransfer.readBoard(vial, keyboard, vendorId: 0xFEED, productId: 0x0001)
        var file = contents.layout
        file.keymap[1][0][0] = .named("KC_Q")
        file.knobs[0][0].clockwise = .named("KC_MUTE")
        file.tapDances[0]?.tappingTerm = 250
        file.tapDances.append(TapDance(actions: [.named("KC_X"), nil, nil, nil]))
        file.macros[1] = [MacroAction(.character, 0x7A)]
        file.qmkSettings[QmkSetting.comboTerm] = 60
        let changes = SavedLayoutTransfer.compare(contents, file, keyboard)
        #expect(changes.keys.count == 1 && changes.knobs.count == 1 && changes.tapDances == [0] && changes.macros == [1])
        #expect(changes.qmkSettings == [QmkSetting.comboTerm])
        #expect(changes.leftOut == ["1 tap dance in the file won’t be applied because this keyboard has room for only 1."])
        #expect(changes.needsUnlock(file))
        let progress = try await SavedLayoutTransfer.write(vial, keyboard, contents, file, changes)
        #expect(progress.notKept.isEmpty && progress.done == changes.count)
        #expect(board.keymap[6] == 0x0014)
        #expect(board.encoders[0][1] == 0x00A8)
        #expect(board.tapDances[0].tappingTerm == 250)
        #expect(board.settings[QmkSetting.comboTerm] == [60, 0])
        let reread = try await SavedLayoutTransfer.readBoard(vial, keyboard, vendorId: 0xFEED, productId: 0x0001)
        #expect(SavedLayoutTransfer.compare(reread, file, keyboard).isEmpty)
    }

    @Test func unsuitableKeymapsAreLeftOut() async throws {
        let board = try vialBoard()
        let vial = VialProtocol(channel: board)
        let keyboard = try #require(try await BoardLoader.load(vial, identity: DeviceIdentity()).keyboard)
        let contents = try await SavedLayoutTransfer.readBoard(vial, keyboard, vendorId: 0xFEED, productId: 0x0001)
        var ragged = contents.layout
        ragged.keymap[1][0].append(.named("KC_Q"))
        let raggedChanges = SavedLayoutTransfer.compare(contents, ragged, keyboard)
        #expect(!raggedChanges.keymapFits && raggedChanges.keys.isEmpty)
        #expect(raggedChanges.leftOut == ["Keycodes won’t be changed because the file’s layers aren’t all the same size."])
        var other = contents.layout
        other.uid = 0x99
        other.keymap[1][0][0] = .named("KC_Q")
        other.knobs[0][0].clockwise = .named("KC_MUTE")
        let otherChanges = SavedLayoutTransfer.compare(contents, other, keyboard)
        #expect(otherChanges.keys.isEmpty && otherChanges.knobs.isEmpty && !otherChanges.keymapFits)
        #expect(otherChanges.leftOut.allSatisfy { $0.contains("different keyboard") } && otherChanges.leftOut.count == 2)
    }

    @Test func fullMacroBufferKeepsItsLastByte() async throws {
        let board = try vialBoard()
        let vial = VialProtocol(channel: board)
        let bytes = [UInt8](repeating: 0x41, count: board.macroBuffer.count - 1) + [0]
        board.macroBuffer = bytes
        try await vial.writeMacros(stored: bytes, bytes, bufferSize: UInt16(bytes.count))
        #expect(board.macroBuffer == bytes)
    }

    @Test func emptyMacroKeysAreNotWritten() throws {
        let context = MacroContext(format: .vialExtended, version: .v0_0_7, host: .us)
        #expect(MacroSteps.actions(of: [.key(.no)], context).problems.map(\.step) == [0])
        #expect(throws: InvalidArgumentError.self) { try MacroCodec.encode([[MacroAction(.tap, 0)]], format: .vialExtended) }
    }
}
