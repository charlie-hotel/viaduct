import Testing
@testable import ViaductCore

@Suite struct KeycodeValueTests {
    @Test func everyCatalogEntryRoundTrips() {
        for version in Qmk.KeycodeVersion.allCases where version != .never {
            for entry in Qmk.keycodes where entry.exists(in: version) {
                let keycode = Qmk.decode(entry.value, version: version)
                #expect(Qmk.encode(keycode, version: version) == entry.value, "\(entry.name) \(version.name)")
            }
        }
    }

    @Test func modernComposites() {
        let version = Qmk.KeycodeVersion.v0_0_9
        #expect(Qmk.decode(0x4F28, version: version) == .layerTap(layer: 15, key: "KC_ENT"))
        #expect(Qmk.decode(0x3229, version: version) == .modTap(.rightShift, key: "KC_ESC"))
        #expect(Qmk.decode(0x0A2C, version: version) == .modified([.leftShift, .leftGui], key: "KC_SPC"))
        #expect(Qmk.decode(0x5263, version: version) == .layer(.toggle, 3))
        #expect(Qmk.decode(0x52E2, version: version) == .layer(.persistentDefault, 2))
        #expect(Qmk.decode(0x50A2, version: version) == .layerMod(layer: 5, .leftShift))
        #expect(Qmk.decode(0x52B1, version: version) == .oneShotMod(.rightCtrl))
        #expect(Qmk.decode(0x5604, version: version) == .swapHandsTap(key: "KC_A"))
        #expect(Qmk.decode(0x5710, version: version) == .tapDance(16))
        #expect(Qmk.decode(0x770A, version: version) == .macro(10))
        #expect(Qmk.decode(0x7C00, version: version) == .named("QK_BOOT"))
        #expect(Qmk.decode(0x00AF, version: version).name == "KC_MSEL")
    }

    @Test func versionSpecificEncodings() {
        #expect(Qmk.encode(.layer(.to, 4), version: .legacy) == 0x5014)
        #expect(Qmk.encode(.layer(.to, 4), version: .legacyVia10) == 0x5004)
        #expect(Qmk.decode(0x5014, version: .legacy) == .layer(.to, 4))
        #expect(Qmk.encode(.modTap(.leftAlt, key: "KC_B"), version: .legacy) == 0x6405)
        #expect(Qmk.encode(.layerMod(layer: 2, .leftCtrl), version: .legacy) == 0x5921)
        #expect(Qmk.encode(.layer(.persistentDefault, 0), version: .v0_0_5) == nil)
        #expect(Qmk.encode(.modified([.leftCtrl, .rightAlt], key: "KC_A"), version: .v0_0_9) == nil)
        #expect(Qmk.encode(.layerTap(layer: 16, key: "KC_A"), version: .v0_0_9) == nil)
    }

    @Test func spelledNames() {
        #expect(Keycode.modified([.leftShift, .leftAlt], key: "KC_X").name == "LSFT(LALT(KC_X))")
        #expect(Keycode.layerMod(layer: 1, [.rightCtrl, .rightGui]).name == "LM(1,MOD_RCTL|MOD_RGUI)")
        #expect(Keycode.unknown(0x7FFF).name == "0x7FFF")
        #expect(Keycode.macro(2).name == "MC_2")
    }

    @Test func keycodeVersionsFromBCD() {
        #expect(Qmk.KeycodeVersion(bcd: 0x0000_0009) == .v0_0_9)
        #expect(Qmk.KeycodeVersion(bcd: 0x0000_0001) == .v0_0_1)
        #expect(Qmk.KeycodeVersion(bcd: 0x0000_0000) == nil)
        #expect(Qmk.KeycodeVersion(bcd: 0x0000_000B) == nil)
        #expect(Qmk.KeycodeVersion(bcd: 0x0001_0000) == nil)
    }
}

@Suite struct KeycodeExpressionTests {
    let version = Qmk.KeycodeVersion.v0_0_8

    @Test func acceptedForms() {
        #expect(Qmk.parseExpression("KC_ENTER", version: version) == .named("KC_ENT"))
        #expect(Qmk.parseExpression("kc_a", version: version) == .named("KC_A"))
        #expect(Qmk.parseExpression("LT(2, KC_BSPC)", version: version) == .layerTap(layer: 2, key: "KC_BSPC"))
        #expect(Qmk.parseExpression("LT3(KC_SPC)", version: version) == .layerTap(layer: 3, key: "KC_SPC"))
        #expect(Qmk.parseExpression("SFT_T(KC_Z)", version: version) == .modTap(.leftShift, key: "KC_Z"))
        #expect(Qmk.parseExpression("MT(MOD_RALT, KC_J)", version: version) == .modTap(.rightAlt, key: "KC_J"))
        #expect(Qmk.parseExpression("C(S(KC_T))", version: version) == .modified([.leftCtrl, .leftShift], key: "KC_T"))
        #expect(Qmk.parseExpression("OSM(MOD_LSFT|MOD_LGUI)", version: version) == .oneShotMod([.leftShift, .leftGui]))
        #expect(Qmk.parseExpression("TG(4)", version: version) == .layer(.toggle, 4))
        #expect(Qmk.parseExpression("0x5701", version: version) == .tapDance(1))
        #expect(Qmk.parseExpression("MC_7", version: version) == .macro(7))
    }

    @Test func rejectedForms() {
        #expect(Qmk.parseExpression("LT(1, KC_A", version: version) == nil)
        #expect(Qmk.parseExpression("NOT_A_KEY", version: version) == nil)
        #expect(Qmk.parseExpression("MO(40)", version: version) == nil)
        #expect(Qmk.parseExpression("LCTL(MO(1))", version: version) == nil)
    }
}

@Suite struct SaveFileNameTests {
    @Test func viaNames() {
        #expect(Via.readKeycodeName("KC_EXLM", table: .v12) == 0x021E)
        #expect(Via.readKeycodeName("MO(3)", table: .v12) == 0x5223)
        #expect(Via.readKeycodeName("LT(1,KC_SPC)", table: .v12) == 0x412C)
        #expect(Via.readKeycodeName("MT(MOD_LCTL|MOD_LSFT,KC_A)", table: .v12) == 0x2304)
        #expect(Via.readKeycodeName("LCTL(KC_C)", table: .v10) == 0x0106)
        #expect(Via.readKeycodeName("MO(1)", table: .v10) == 0x5101)
        #expect(Via.readKeycodeName("BOGUS", table: .v12) == nil)
    }

    @Test func vialNames() {
        #expect(Vial.spellKeycode(0x0004, table: .v6) == "KC_A")
        #expect(Vial.spellKeycode(0x0104, table: .v6) == "LCTL(KC_A)")
        #expect(Vial.spellKeycode(0x5221, table: .v6) == "MO(1)")
        #expect(Vial.spellKeycode(0x7EEE, table: .v6) == "0x7eee")
        #expect(Vial.readKeycodeName("LCTL_T(KC_A)", table: .v6) == 0x2104)
        #expect(Vial.readKeycodeName("KC_ENT", table: .v6) == 0x0028)
        #expect(Vial.readKeycodeName("0x5203", table: .v6) == 0x5203)
        #expect(Vial.readKeycodeName("MO(1)", table: .v5) == 0x5101)
        for value: UInt16 in [0x0004, 0x0229, 0x412C, 0x52A3, 0x5703, 0x7C00] {
            #expect(Vial.readKeycodeName(Vial.spellKeycode(value, table: .v6), table: .v6) == value)
        }
    }
}
