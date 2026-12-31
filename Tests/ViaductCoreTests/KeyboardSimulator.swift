import Foundation
@testable import ViaductCore

final class KeyboardSimulator: DeviceChannel, @unchecked Sendable {
    private let guardLock = NSLock()
    var viaVersion: UInt16 = 12
    var vialVersion: UInt32?
    var uid: UInt64 = 0x0102_0304_0506_0708
    var compressedDefinition: [UInt8] = []
    var layers: UInt8 = 2
    var rows: UInt8 = 2
    var columns: UInt8 = 3
    var keymap: [UInt16] = []
    var layoutOptions: UInt32 = 0
    var keycodesVersion: UInt32?
    var macroCount: UInt8 = 0
    var macroBuffer = [UInt8](repeating: 0, count: 96)
    var tapDances: [Vial.TapDanceEntry] = []
    var combos: [Vial.ComboEntry] = []
    var encoders: [[UInt16]] = []
    var settings: [UInt16: [UInt8]] = [:]
    var unlocked = true
    var strayReport: [UInt8]?
    private(set) var sent: [[UInt8]] = []

    func request(_ payload: [UInt8], isReply: ReplyCheck?) async throws -> [UInt8] {
        let reply = guardLock.withLock { () -> [UInt8] in
            sent.append(payload)
            return respond(payload)
        }
        if let stray = strayReport, let isReply, isReply(stray) { return stray }
        if let isReply, !isReply(reply) { throw HIDTransportError("unexpected report") }
        return reply
    }

    func send(_ payload: [UInt8]) async throws {
        guardLock.withLock { sent.append(payload) }
    }

    private func keymapIndex(_ layer: UInt8, _ row: UInt8, _ column: UInt8) -> Int {
        (Int(layer) * Int(rows) + Int(row)) * Int(columns) + Int(column)
    }

    private func bigEndian(_ value: UInt32, into frame: inout [UInt8], at start: Int) {
        for index in 0..<4 { frame[start + index] = UInt8(truncatingIfNeeded: value >> (24 - 8 * UInt32(index))) }
    }

    private func respond(_ request: [UInt8]) -> [UInt8] {
        var frame = request
        let offset = Int(request[1]) << 8 | Int(request[2])
        let length = Int(request[3])
        switch request[0] {
        case 0x01:
            frame[1] = UInt8(viaVersion >> 8)
            frame[2] = UInt8(viaVersion & 0xFF)
        case 0x02:
            switch request[1] {
            case 0x02: bigEndian(layoutOptions, into: &frame, at: 2)
            case 0x06 where keycodesVersion != nil: bigEndian(keycodesVersion ?? 0, into: &frame, at: 2)
            default: frame[0] = 0xFF
            }
        case 0x03 where request[1] == 0x02:
            layoutOptions = UInt32(request[2]) << 24 | UInt32(request[3]) << 16 | UInt32(request[4]) << 8 | UInt32(request[5])
        case 0x04:
            let value = keymap[keymapIndex(request[1], request[2], request[3])]
            frame[4] = UInt8(value >> 8)
            frame[5] = UInt8(value & 0xFF)
        case 0x05:
            keymap[keymapIndex(request[1], request[2], request[3])] = UInt16(request[4]) << 8 | UInt16(request[5])
        case 0x0C:
            frame[1] = macroCount
        case 0x0D:
            frame[1] = UInt8(macroBuffer.count >> 8)
            frame[2] = UInt8(macroBuffer.count & 0xFF)
        case 0x0E:
            for index in 0..<length where offset + index < macroBuffer.count { frame[4 + index] = macroBuffer[offset + index] }
        case 0x0F:
            for index in 0..<length where offset + index < macroBuffer.count { macroBuffer[offset + index] = request[4 + index] }
        case 0x11:
            frame[1] = layers
        case 0x12:
            let flat = keymap.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] }
            for index in 0..<length where offset + index < flat.count { frame[4 + index] = flat[offset + index] }
        case 0x14 where vialVersion == nil && !encoders.isEmpty:
            let value = encoders[Int(request[1]) * (encoders.count / Int(layers)) + Int(request[2])][request[3] == 0 ? 0 : 1]
            frame[4] = UInt8(value >> 8)
            frame[5] = UInt8(value & 0xFF)
        case 0xFE where vialVersion != nil:
            return vial(request)
        default:
            frame[0] = 0xFF
        }
        return frame
    }

    private func little(_ value: UInt16, into frame: inout [UInt8], at start: Int) {
        frame[start] = UInt8(value & 0xFF)
        frame[start + 1] = UInt8(value >> 8)
    }

    private func vial(_ request: [UInt8]) -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: 32)
        switch request[1] {
        case 0x00:
            for index in 0..<4 { frame[index] = UInt8(truncatingIfNeeded: (vialVersion ?? 0) >> (8 * UInt32(index))) }
            for index in 0..<8 { frame[4 + index] = UInt8(truncatingIfNeeded: uid >> (8 * UInt64(index))) }
        case 0x01:
            for index in 0..<4 { frame[index] = UInt8(truncatingIfNeeded: UInt32(compressedDefinition.count) >> (8 * UInt32(index))) }
        case 0x02:
            let page = Int(request[2]) | Int(request[3]) << 8
            for index in 0..<32 where page * 32 + index < compressedDefinition.count { frame[index] = compressedDefinition[page * 32 + index] }
        case 0x03:
            let pair = encoders[Int(request[2]) * (encoders.count / Int(layers)) + Int(request[3])]
            frame[0] = UInt8(pair[0] >> 8)
            frame[1] = UInt8(pair[0] & 0xFF)
            frame[2] = UInt8(pair[1] >> 8)
            frame[3] = UInt8(pair[1] & 0xFF)
        case 0x04:
            encoders[Int(request[2]) * (encoders.count / Int(layers)) + Int(request[3])][request[4] == 0 ? 0 : 1] =
                UInt16(request[5]) << 8 | UInt16(request[6])
        case 0x05:
            frame = [UInt8](repeating: 0xFF, count: 32)
            frame[0] = unlocked ? 1 : 0
            frame[1] = 0
        case 0x09:
            frame = [UInt8](repeating: 0xFF, count: 32)
            let after = UInt16(request[2]) | UInt16(request[3]) << 8
            for (slot, qsid) in settings.keys.sorted().filter({ $0 > after }).prefix(16).enumerated() { little(qsid, into: &frame, at: slot * 2) }
        case 0x0A:
            let qsid = UInt16(request[2]) | UInt16(request[3]) << 8
            guard let stored = settings[qsid] else { frame[0] = 1; break }
            for (index, byte) in stored.enumerated() { frame[1 + index] = byte }
        case 0x0B:
            let qsid = UInt16(request[2]) | UInt16(request[3]) << 8
            guard let stored = settings[qsid] else { frame[0] = 1; break }
            settings[qsid] = Array(request[4..<(4 + stored.count)])
        case 0x0D:
            return dynamic(request)
        default:
            break
        }
        return frame
    }

    private func dynamic(_ request: [UInt8]) -> [UInt8] {
        var frame = [UInt8](repeating: 0, count: 32)
        let index = Int(request[3])
        func words(_ count: Int) -> [UInt16] { (0..<count).map { UInt16(request[4 + 2 * $0]) | UInt16(request[5 + 2 * $0]) << 8 } }
        switch request[2] {
        case 0x00:
            frame[0] = UInt8(tapDances.count)
            frame[1] = UInt8(combos.count)
        case 0x01:
            guard index < tapDances.count else { frame[0] = 1; break }
            let entry = tapDances[index]
            for (slot, word) in [entry.onTap, entry.onHold, entry.onDoubleTap, entry.onTapHold, entry.tappingTerm].enumerated() {
                little(word, into: &frame, at: 1 + slot * 2)
            }
        case 0x02:
            guard index < tapDances.count else { frame[0] = 1; break }
            let values = words(5)
            tapDances[index] = Vial.TapDanceEntry(onTap: values[0], onHold: values[1], onDoubleTap: values[2], onTapHold: values[3],
                                                  tappingTerm: values[4])
        case 0x03:
            guard index < combos.count else { frame[0] = 1; break }
            for (slot, word) in (combos[index].inputs + [combos[index].output]).enumerated() { little(word, into: &frame, at: 1 + slot * 2) }
        case 0x04:
            guard index < combos.count else { frame[0] = 1; break }
            let values = words(5)
            combos[index] = Vial.ComboEntry(inputs: Array(values.prefix(4)), output: values[4])
        default:
            frame[0] = 1
        }
        return frame
    }
}

func fixture(_ name: String) throws -> [UInt8] {
    let url = try #require(Bundle.module.url(forResource: name, withExtension: nil, subdirectory: "Fixtures"))
    return Array(try Data(contentsOf: url))
}

import Testing
