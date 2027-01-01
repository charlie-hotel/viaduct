import Foundation
import Testing
@testable import ViaductCore

@Suite struct DefinitionFileTests {
    @Test func layoutEditorFile() throws {
        let definition = try KeyboardDefinition.parse(try fixture("vial.json"))
        #expect(definition.name == "Fixture 2x3")
        #expect(definition.vendorId == 0xFEED && definition.productId == 0x0001)
        #expect(definition.matrixRows == 2 && definition.matrixColumns == 3)
        #expect(definition.keys.count == 8)
        #expect(definition.keys[1].width == 2 && definition.keys[1].layoutIndex == 0 && definition.keys[1].layoutOption == 0)
        #expect(definition.keys[2].x == definition.keys[1].x)
        let turned = definition.keys[4]
        #expect(turned.rotation == 15 && turned.rotationX == 1 && turned.rotationY == 2 && turned.row == 1)
        let stepped = definition.keys[5]
        #expect(stepped.hasSecondRectangle && stepped.secondX == -0.25 && stepped.secondWidth == 1.5)
        #expect(definition.keys[6].encoderIndex == 0 && definition.keys[6].encoderDirection == 0 && !definition.keys[6].isSwitch)
        #expect(definition.keys[7].encoderDirection == 1)
        #expect(Layout.knobCount(definition) == 1)
        #expect(LayoutOptionGroup.parse(definition.layoutLabels) == [
            LayoutOptionGroup(name: "Split Backspace", options: []),
            LayoutOptionGroup(name: "Bottom Row", options: ["6.25U", "7U"]),
        ])
        #expect(Layout.placeKeys(definition, selection: [1, 0]).count == 7)
    }

    @Test func processedFile() throws {
        let text = """
        {"name":{"options":["Dynamic","Other"],"content":["id_name",0,1]},"vendorProductId":305419896,"matrix":{"rows":1,"cols":3},
         "menus":["qmk_rgblight"],"keycodes":["qmk_lighting"],
         "layouts":{"keys":[{"row":0,"col":0,"x":0,"y":0},{"row":0,"col":2,"x":1,"y":0,"ei":0}],
                    "optionKeys":{"0":{"1":[{"row":0,"col":1,"x":2,"y":0}],"0":[{"row":0,"col":1,"x":3,"y":0}]}}}}
        """
        let definition = try KeyboardDefinition.parse(Array(text.utf8))
        #expect(definition.name == "Dynamic")
        #expect(definition.vendorId == 0x1234 && definition.productId == 0x5678)
        #expect(definition.menuIds == ["qmk_rgblight"] && definition.keycodeModules == ["qmk_lighting"])
        #expect(definition.keys.map(\.layoutOption) == [-1, -1, 0, 1])
        #expect(definition.keys[1].encoderIndex == 0 && definition.keys[1].encoderPush && definition.keys[1].isSwitch)
    }

    @Test func layoutOptionPacking() {
        let groups = [LayoutOptionGroup(name: "A", options: []), LayoutOptionGroup(name: "B", options: ["1", "2", "3"]),
                      LayoutOptionGroup(name: "C", options: [])]
        #expect(LayoutOptionGroup.encode([1, 2, 1], groups: groups) == 0b1101)
        #expect(LayoutOptionGroup.decode(0b1101, groups: groups) == [1, 2, 1])
    }

    @Test func malformedFiles() {
        #expect(throws: ProtocolError.self) { try KeyboardDefinition.parse(Array("[1,".utf8)) }
        #expect(throws: ProtocolError.self) { try KeyboardDefinition.parse(Array("[]".utf8)) }
        #expect(throws: ProtocolError.self) { try KeyboardDefinition.parse(Array(#"{"matrix":{"rows":2,"cols":0}}"#.utf8)) }
        #expect(throws: ProtocolError.self) { try KeyboardDefinition.parse(Array(#"{"matrix":{"rows":1,"cols":1},"layouts":{}}"#.utf8)) }
    }

    @Test func customMenus() throws {
        let text = """
        {"name":"M","vendorId":"0x1","productId":"0x2","matrix":{"rows":1,"cols":1},"layouts":{"keymap":[["0,0"]]},
         "menus":[{"label":"Tuning","content":[{"label":"Main","content":[
           {"label":"Level","type":"range","options":[0,1000],"content":["id_level",0,1]},
           {"showIf":"{id_level} > 3","content":[{"label":"Mode","type":"dropdown","options":[["Slow",4],["Fast",9]],"content":["id_mode",0,2]}]},
           {"label":"Low","type":"range","options":[0,255],"content":["id_low",0,3],"constraints":[{"operator":"<","reference":"id_high","offset":-2,"onViolation":"push"}]},
           {"label":"High","type":"range","options":[0,255],"content":["id_high",0,4]},
           {"label":"Lamp","type":"toggle","options":[[0,0],[1,7]],"content":["id_lamp",0,5]}]}]}]}
        """
        let definition = try KeyboardDefinition.parse(Array(text.utf8))
        let controls = try #require(definition.customMenus.first?.submenus.first?.controls)
        #expect(controls.map(\.name) == ["id_level", "id_mode", "id_low", "id_high", "id_lamp"])
        #expect(controls[1].conditions == ["{id_level} > 3"] && controls[1].options.map(\.value) == [4, 9])
        #expect(CustomMenuValues.width(controls[0]) == 2 && CustomMenuValues.rangeValue(controls[0], [0x03, 0xE8]) == 1000)
        #expect(CustomMenuValues.isToggledOn(controls[4], [1, 7]) && !CustomMenuValues.isToggledOn(controls[4], [0, 0]))
        let values: CustomValues = ["id_level": [0, 9], "id_low": [10], "id_high": [20]]
        #expect(!CustomMenuValues.holds("{id_level} > 3", values, firmwareVersion: 0))
        #expect(CustomMenuValues.holds("{id_level.1} > 3 && !({id_low} == 11)", values, firmwareVersion: 0))
        #expect(CustomMenuValues.holds("{id_firmware_version} >= 2", [:], firmwareVersion: 5))
        #expect(!CustomMenuValues.isReadable("{id_level"))
        #expect(CustomMenuValues.names(in: "{a} || {b.2} != {a}") == ["a", "b"])
        let ranges = controls.filter { $0.kind == .range }
        #expect(CustomMenuValues.rangeBounds(controls[2], ranges, values) == (0, 17))
        #expect(CustomMenuValues.resolveRange(ranges, values, name: "id_low", requested: 30) == ["id_low": 30, "id_high": 33])
    }
}

@Suite struct DefinitionSourceTests {
    @Test func bundlesAndCandidates() throws {
        let official = try ViaDefinitionBundle(try fixture("via-bundle.tar.xz"))
        let community = try CommunityDefinitionBundle(try fixture("community-bundle.tar.xz"))
        #expect(official.manifest?.commit == "abcdef0123456")
        #expect(community.find(vendorId: 0xFEED, productId: 0x0001).map(\.publisher) == ["Fixture"])
        #expect(ViaDefinitionBundle.path(vendorId: 0xFEED, productId: 0x0001, viaProtocol: 9) == "v2/4276944897.json")
        let identity = DeviceIdentity(vendorId: 0xFEED, productId: 0x0001, product: "Fixture 2x3")
        let sources = BoardLoader.DefinitionSources(official: official, community: community, extra: ["mine.json": try fixture("vial.json")])
        let found = BoardLoader.viaCandidates(identity, viaProtocol: 12, sources: sources)
        #expect(found.candidates.map(\.ref) == [.community("boards/x/fixture.json"), .official("v3/4276944897.json"),
                                                .community("viaduct/mine.json")])
        #expect(found.candidates[1].version == "VIA keyboards abcdef0")
        #expect(found.bundled.map(\.origin) == ["Viaduct"])
    }

    @Test func references() {
        for ref in [DefinitionRef.user(12), .official("v3/1.json"), .community("a/b.json")] {
            #expect(DefinitionRef(parsing: ref.formatted) == ref)
        }
        #expect(DefinitionRef(parsing: "user:x") == nil)
        #expect(DefinitionLibrary.exportFileName("My Board v2!") == "my_board_v2.json")
    }

    @Test func libraryKeepsRevisionsAndChoices() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("viaduct-library-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let library = try DefinitionLibrary(folder: folder)
        let bytes = try fixture("vial.json")
        let entry = try library.importDefinition(bytes, origin: "/tmp/a.json", added: "2026-12-31T00:00:00Z")
        let replaced = try library.replace(entry.id, with: bytes, origin: "/tmp/b.json")
        #expect(replaced.revision == 2 && replaced.previousRevision == 1)
        let device = DeviceIdentity(vendorId: 0xFEED, productId: 0x0001, manufacturer: "M", product: "P")
        try library.choose(device, .user(entry.id))
        let reopened = try DefinitionLibrary(folder: folder)
        #expect(reopened.entries == library.entries)
        #expect(reopened.findChoice(device)?.definition == .user(entry.id))
        #expect(try reopened.candidates(vendorId: 0xFEED, productId: 0x0001).first?.version == "Imported 2026-12-31")
        #expect(try reopened.restorePrevious(entry.id).revision == 1)
        #expect(throws: LibraryError.self) { try reopened.restorePrevious(entry.id) }
        #expect(throws: LibraryError.self) {
            try reopened.importDefinition(Array(#"{"matrix":{"rows":1,"cols":1},"layouts":{"keymap":[["0,0"]]}}"#.utf8), origin: "", added: "")
        }
    }

    @Test func compressedArchives() throws {
        #expect(try XZ.decompress(try fixture("vial.json.xz"), maxSize: 1 << 20, what: "Fixture") == (try fixture("vial.json")))
        #expect(throws: ProtocolError.self) { try XZ.decompress(try fixture("vial.json.xz"), maxSize: 16, what: "Fixture") }
        #expect(throws: ProtocolError.self) { try XZ.decompress([1, 2, 3], maxSize: 16, what: "Fixture") }
        let plain = try fixture("vial.json")
        #expect(try XZ.decompress(try fixture("vial.json.xz"), maxSize: plain.count, what: "Fixture") == plain)
        let bomb = Array(try (Data(count: 64 << 20) as NSData).compressed(using: .lzma) as Data)
        #expect(throws: ProtocolError("Fixture is too large to open.")) { try XZ.decompress(bomb, maxSize: 1 << 20, what: "Fixture") }
    }
}
