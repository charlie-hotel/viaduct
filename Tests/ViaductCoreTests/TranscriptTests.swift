import Foundation
import Testing
@testable import ViaductCore

final class TranscriptReplay: DeviceChannel, @unchecked Sendable {
    private let lock = NSLock()
    private var exchanges: [(out: [UInt8], in: [UInt8])]
    private(set) var mismatches = 0

    init(_ fixture: [UInt8]) throws {
        let document = try JSONTree.decode(fixture)
        func bytes(_ text: String) -> [UInt8] {
            stride(from: 0, to: text.count, by: 2).map { offset in
                let start = text.index(text.startIndex, offsetBy: offset)
                return UInt8(text[start..<text.index(start, offsetBy: 2)], radix: 16) ?? 0
            }
        }
        exchanges = (document["exchanges"]?.listValue ?? []).map { item in
            (bytes(item["out"]?.stringValue ?? ""), bytes(item["in"]?.stringValue ?? ""))
        }
    }

    var remaining: Int { lock.withLock { exchanges.count } }

    func request(_ payload: [UInt8], isReply: ReplyCheck?) async throws -> [UInt8] {
        try lock.withLock {
            guard !exchanges.isEmpty else { throw HIDTransportError("transcript ended") }
            let next = exchanges.removeFirst()
            if next.out != payload { mismatches += 1 }
            return next.in
        }
    }

    func send(_ payload: [UInt8]) async throws {
        throw HIDTransportError("transcript holds no sends")
    }
}

@Suite struct TranscriptTests {
    @Test func fc660cOverUSB() async throws {
        let replay = try TranscriptReplay(try fixture("fc660c-transcript.json"))
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Viaduct/Resources")
        let official = try ViaDefinitionBundle(Array(try Data(contentsOf: resources.appendingPathComponent("via_definitions.tar.xz"))))
        let identity = DeviceIdentity(vendorId: 0x4853, productId: 0x660C, product: "FC660C")
        let vial = VialProtocol(channel: replay)
        let load = try await BoardLoader.load(vial, identity: identity, sources: .init(official: official))
        let keyboard = try #require(load.keyboard)
        #expect(!load.isVial && load.candidates.map(\.ref) == [.official("v3/1213425164.json")])
        #expect(keyboard.report.viaProtocol == 13 && keyboard.keycodeVersion == .v0_0_8)
        #expect(keyboard.keymap.layers == 4 && keyboard.report.macroCount == 16)
        #expect(keyboard.keymap[0, 0, 0] == .named("KC_Q") && keyboard.keymap[0, 0, 3] == .named("KC_TAB"))
        #expect(keyboard.keymap[0, 2, 12] == .layer(.momentary, 1))
        #expect(keyboard.keymap[1, 4, 0] == .named("KC_VOLD") && keyboard.keymap[1, 0, 9] == .named("KC_PAUS"))
        let size = try await vial.macroBufferSize()
        let macros = try await vial.readMacros(count: keyboard.report.macroCount, bufferSize: size)
        let decoded = MacroCodec.decode(macros, count: 16, format: MacroFormat(report: keyboard.report))
        #expect(decoded.count == 16 && decoded.allSatisfy { $0.isEmpty })
        #expect(replay.remaining == 0 && replay.mismatches == 0)
    }

    @Test func vialPadOverUSB() async throws {
        let replay = try TranscriptReplay(try fixture("eepad23u-transcript.json"))
        let vial = VialProtocol(channel: replay)
        let load = try await BoardLoader.load(vial, identity: DeviceIdentity(vendorId: 0x5944, productId: 0x24C0))
        let keyboard = try #require(load.keyboard)
        #expect(load.isVial && keyboard.report.vialProtocol == 5 && keyboard.keycodeVersion == .legacy)
        #expect(keyboard.keymap.layers == 8 && keyboard.report.macroCount == 16)
        #expect(keyboard.keymap[0, 0, 3] == .macro(15) && keyboard.keymap[0, 1, 0] == .layer(.toggle, 1))
        #expect(keyboard.keymap[1, 3, 1] == .layer(.momentary, 2) && keyboard.keymap[0, 4, 1] == .named("KC_PENT"))
        #expect(keyboard.tapDances.count == 8 && keyboard.combos.count == 8 && keyboard.keyOverrides.count == 8)
        let size = try await vial.macroBufferSize()
        _ = try await vial.readMacros(count: keyboard.report.macroCount, bufferSize: size)
        #expect(replay.remaining == 0 && replay.mismatches == 0)
    }

    @Test func hhkbOverBluetooth() async throws {
        let replay = try TranscriptReplay(try fixture("hhkb-qmc-transcript.json"))
        let resources = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/Viaduct/Resources/Definitions")
        var extra: [String: [UInt8]] = [:]
        for name in ["hhkb_professional_2.json", "hhkb_professional_hybrid.json"] {
            extra[name] = Array(try Data(contentsOf: resources.appendingPathComponent(name)))
        }
        let vial = VialProtocol(channel: replay)
        let identity = DeviceIdentity(vendorId: 0x0853, productId: 0x0100, product: "HHKB 48587 1")
        let load = try await BoardLoader.load(vial, identity: identity, sources: .init(extra: extra))
        let keyboard = try #require(load.keyboard)
        #expect(!load.isVial && load.candidates[load.used ?? 0].ref == .community("viaduct/hhkb_professional_2.json"))
        #expect(keyboard.report.viaProtocol == 12 && keyboard.keycodeVersion == .v0_0_8 && keyboard.keymap.layers == 8)
        #expect(keyboard.keymap[0, 3, 3] == .named("KC_LCTL") && keyboard.keymap[0, 5, 4] == .layer(.momentary, 6))
        let size = try await vial.macroBufferSize()
        _ = try await vial.readMacros(count: keyboard.report.macroCount, bufferSize: size)
        #expect(replay.remaining == 0 && replay.mismatches == 0)
    }
}
