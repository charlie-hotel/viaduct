import Testing
@testable import Viaduct

@Suite struct LegendTests {
    @Test func swapLabelsReadable() {
        #expect(KeyLegend.displayLabel("Swap \\<->Bspc") == "Swap Backslash ⇄ Bspc")
        #expect(KeyLegend.displayLabel("Unswap `<->Esc") == "Unswap Grave ⇄ Esc")
        #expect(KeyLegend.displayLabel("Swap Alt<->GUI") == "Swap Alt ⇄ GUI")
        #expect(KeyLegend.displayLabel("\\") == "\\")
    }
}

extension LegendTests {
    @Test func keyTitles() {
        #expect(KeyLegend.title(.named("KC_BSPC"), version: .v0_0_7) == "Delete")
        #expect(KeyLegend.title(.named("KC_RGUI"), version: .v0_0_7) == "Right Command")
        #expect(KeyLegend.title(.named("KC_ESC"), version: .v0_0_7) == "Esc")
        #expect(KeyLegend.title(.named("KC_A"), version: .v0_0_7) == "A")
    }
}
