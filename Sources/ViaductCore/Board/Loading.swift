public enum KeymapCodec {
    public static func byteCount(layers: UInt8, rows: UInt8, columns: UInt8) -> Int {
        Int(layers) * Int(rows) * Int(columns) * 2
    }

    public static func decode(_ bytes: [UInt8], layers: UInt8, rows: UInt8, columns: UInt8,
                              version: Qmk.KeycodeVersion) throws -> Keymap {
        let expected = byteCount(layers: layers, rows: rows, columns: columns)
        guard bytes.count == expected else {
            throw InvalidArgumentError("The keyboard sent a keymap of \(bytes.count) bytes, but \(expected) were expected.")
        }
        var keymap = Keymap(layers: layers, rows: rows, columns: columns)
        var reader = ByteReader(bytes)
        for layer in 0..<layers {
            for row in 0..<rows {
                for column in 0..<columns {
                    keymap[layer, row, column] = Qmk.decode(reader.u16be(), version: version)
                }
            }
        }
        return keymap
    }

    static func raw(_ keycode: Keycode, _ version: Qmk.KeycodeVersion) throws -> UInt16 {
        guard let value = Qmk.encode(keycode, version: version) else {
            throw InvalidArgumentError("\(keycode.name) can’t be stored by this keyboard’s firmware.")
        }
        return value
    }

    public static func write(_ keycode: Keycode, layer: UInt8, row: UInt8, column: UInt8,
                             version: Qmk.KeycodeVersion, on via: ViaProtocol) async throws -> Keycode {
        try await via.setKeycode(layer: layer, row: row, column: column, raw(keycode, version))
        return Qmk.decode(try await via.keycode(layer: layer, row: row, column: column), version: version)
    }
}

extension Via {
    private static let assumedVersions: [(UInt16, Qmk.KeycodeVersion)] = [(12, .v0_0_8), (11, .v0_0_1), (10, .legacyVia10)]

    public static func keycodeVersion(forViaProtocol viaProtocol: UInt16) -> Qmk.KeycodeVersion {
        assumedVersions.first { viaProtocol >= $0.0 }?.1 ?? .legacy
    }

    static func reportedKeycodeVersion(_ via: ViaProtocol, viaProtocol: UInt16, fallback: Qmk.KeycodeVersion) async throws -> Qmk.KeycodeVersion {
        guard viaProtocol >= 13 else { return fallback }
        guard let version = Qmk.KeycodeVersion(bcd: try await via.keyboardValue(.keycodesVersion)) else {
            throw ProtocolError("The keyboard reports an invalid keycode version.")
        }
        return version
    }

    static func readKeymap(_ via: ViaProtocol, _ definition: KeyboardDefinition, version: Qmk.KeycodeVersion) async throws -> Keymap {
        let layers = try await via.layerCount()
        guard layers > 0 else { throw ProtocolError("The keyboard reports no layers.") }
        let size = KeymapCodec.byteCount(layers: layers, rows: definition.matrixRows, columns: definition.matrixColumns)
        let bytes = try await via.keymapBuffer(offset: 0, length: UInt16(clamping: size))
        return try KeymapCodec.decode(bytes, layers: layers, rows: definition.matrixRows, columns: definition.matrixColumns, version: version)
    }

    static func assemble(_ via: ViaProtocol, _ definition: KeyboardDefinition, report: BoardReport,
                         version: Qmk.KeycodeVersion) async throws -> Keyboard {
        let keymap = try await readKeymap(via, definition, version: version)
        let options = definition.layoutLabels.isEmpty ? 0 : ((try? await via.keyboardValue(.layoutOptions)) ?? 0)
        var keyboard = try Keyboard(definition: definition, keymap: keymap, layoutOptions: options, keycodeVersion: version)
        keyboard.report = report
        return keyboard
    }

    public static func loadKeyboard(_ protocol: ViaProtocol, definition: KeyboardDefinition) async throws -> Keyboard {
        var report = BoardReport()
        report.viaProtocol = try await `protocol`.protocolVersion()
        let version = try await reportedKeycodeVersion(`protocol`, viaProtocol: report.viaProtocol,
                                                       fallback: keycodeVersion(forViaProtocol: report.viaProtocol))
        report.macroCount = (try? await `protocol`.macroCount()) ?? 0
        report.firmwareVersion = (try? await `protocol`.keyboardValue(.firmwareVersion)) ?? 0
        var keyboard = try await assemble(`protocol`, definition, report: report, version: version)
        if let vial = `protocol` as? VialProtocol {
            keyboard.encoderMap = try await EncoderMap.read(vial, isVial: false, viaProtocol: report.viaProtocol,
                                                            layers: keyboard.keymap.layers, knobs: Layout.knobCount(definition),
                                                            version: version)
        }
        return keyboard
    }
}

extension Vial {
    private static let definitionLimit = 8 << 20

    public static func keycodeVersion(forVialProtocol vialProtocol: UInt32) -> Qmk.KeycodeVersion {
        vialProtocol >= 6 ? .v0_0_7 : .legacy
    }

    public static func decompressDefinition(_ compressed: [UInt8]) throws -> [UInt8] {
        try XZ.decompress(compressed, maxSize: definitionLimit, what: "The keyboard’s definition")
    }

    public struct Loaded: Sendable {
        public var keyboard: Keyboard
        public var definitionJSON: [UInt8]
    }

    public static func loadKeyboard(_ protocol: VialProtocol) async throws -> Loaded {
        guard let identity = try await `protocol`.detect() else { throw ProtocolError("This keyboard doesn’t run Vial firmware.") }
        let json = try decompressDefinition(try await `protocol`.downloadDefinition())
        let definition = try KeyboardDefinition.parse(json)
        var report = try await readBoardReport(`protocol`)
        report.vialProtocol = identity.protocolVersion
        let version = try await Via.reportedKeycodeVersion(`protocol`, viaProtocol: report.viaProtocol,
                                                           fallback: keycodeVersion(forVialProtocol: identity.protocolVersion))
        var keyboard = try await Via.assemble(`protocol`, definition, report: report, version: version)
        keyboard.tapDances = try await readTapDances(`protocol`, count: report.tapDanceCount, version: version)
        keyboard.combos = try await readCombos(`protocol`, count: report.comboCount, version: version)
        keyboard.keyOverrides = try await readKeyOverrides(`protocol`, count: report.keyOverrideCount, version: version)
        keyboard.altRepeatKeys = try await readAltRepeatKeys(`protocol`, count: report.altRepeatKeyCount, version: version)
        keyboard.encoderMap = try await EncoderMap.read(`protocol`, isVial: true, viaProtocol: report.viaProtocol,
                                                        layers: keyboard.keymap.layers, knobs: Layout.knobCount(definition),
                                                        version: version)
        if report.hasQmkSettings, let term = try? await `protocol`.qmkSetting(QmkSetting.comboTerm, width: 2) {
            keyboard.comboTerm = UInt16(truncatingIfNeeded: term)
        }
        return Loaded(keyboard: keyboard, definitionJSON: json)
    }

    public static func readBoardReport(_ protocol: VialProtocol) async throws -> BoardReport {
        var report = BoardReport()
        report.isVial = true
        report.viaProtocol = try await `protocol`.protocolVersion()
        if let identity = try await `protocol`.detect() { report.vialProtocol = identity.protocolVersion }
        report.macroCount = (try? await `protocol`.macroCount()) ?? 0
        report.firmwareVersion = (try? await `protocol`.keyboardValue(.firmwareVersion)) ?? 0
        if report.vialProtocol >= 4 {
            let counts = try await `protocol`.entryCounts()
            report.tapDanceCount = counts.tapDance
            report.comboCount = counts.combo
            report.keyOverrideCount = report.vialProtocol >= 5 ? counts.keyOverride : 0
            report.altRepeatKeyCount = report.vialProtocol >= 5 ? counts.altRepeatKey : 0
            report.capsWord = counts.capsWord
            report.layerLock = counts.layerLock
            report.hasQmkSettings = !((try? await `protocol`.queryQmkSettings(after: 0)) ?? []).isEmpty
        }
        return report
    }

    private static func collect<Entry, Model>(_ count: UInt8, _ fetch: (UInt8) async throws -> Entry,
                                              _ convert: (Entry) -> Model) async throws -> [Model] {
        var models: [Model] = []
        for index in 0..<count { models.append(convert(try await fetch(index))) }
        return models
    }

    public static func readTapDances(_ protocol: VialProtocol, count: UInt8, version: Qmk.KeycodeVersion) async throws -> [TapDance] {
        try await collect(count, `protocol`.tapDance) { decode($0, version: version) }
    }

    public static func readCombos(_ protocol: VialProtocol, count: UInt8, version: Qmk.KeycodeVersion) async throws -> [Combo] {
        try await collect(count, `protocol`.combo) { decode($0, version: version) }
    }

    public static func readKeyOverrides(_ protocol: VialProtocol, count: UInt8, version: Qmk.KeycodeVersion) async throws -> [KeyOverride] {
        try await collect(count, `protocol`.keyOverride) { decode($0, version: version) }
    }

    public static func readAltRepeatKeys(_ protocol: VialProtocol, count: UInt8, version: Qmk.KeycodeVersion) async throws -> [AltRepeatKey] {
        try await collect(count, `protocol`.altRepeatKey) { decode($0, version: version) }
    }
}

public enum EncoderMap {
    public static func read(_ protocol: VialProtocol, isVial: Bool, viaProtocol: UInt16, layers: UInt8, knobs: UInt8,
                            version: Qmk.KeycodeVersion) async throws -> [[KnobTurns]] {
        guard knobs > 0 else { return [] }
        if !isVial {
            guard viaProtocol >= 10, try await `protocol`.supports(.dynamicKeymapGetEncoder, [0, 0, 0]) else { return [] }
        }
        var map: [[KnobTurns]] = []
        for layer in 0..<layers {
            var row: [KnobTurns] = []
            for knob in 0..<knobs {
                if isVial {
                    let pair = try await `protocol`.vialEncoder(layer: layer, index: knob)
                    row.append(KnobTurns(counterClockwise: Qmk.decode(pair.counterClockwise, version: version),
                                         clockwise: Qmk.decode(pair.clockwise, version: version)))
                } else {
                    let counter = try await `protocol`.encoder(layer: layer, index: knob, clockwise: false)
                    let clockwise = try await `protocol`.encoder(layer: layer, index: knob, clockwise: true)
                    row.append(KnobTurns(counterClockwise: Qmk.decode(counter, version: version),
                                         clockwise: Qmk.decode(clockwise, version: version)))
                }
            }
            map.append(row)
        }
        return map
    }

    public static func write(_ keycode: Keycode, layer: UInt8, knob: UInt8, clockwise: Bool, isVial: Bool,
                             version: Qmk.KeycodeVersion, on protocol: VialProtocol) async throws -> Keycode {
        let value = try KeymapCodec.raw(keycode, version)
        if isVial {
            try await `protocol`.setVialEncoder(layer: layer, index: knob, clockwise: clockwise, value)
            let pair = try await `protocol`.vialEncoder(layer: layer, index: knob)
            return Qmk.decode(clockwise ? pair.clockwise : pair.counterClockwise, version: version)
        }
        try await `protocol`.setEncoder(layer: layer, index: knob, clockwise: clockwise, value)
        return Qmk.decode(try await `protocol`.encoder(layer: layer, index: knob, clockwise: clockwise), version: version)
    }
}

public struct BoardLoad: Sendable {
    public var keyboard: Keyboard?
    public var isVial = false
    public var lock: Vial.UnlockStatus?
    public var candidates: [DefinitionCandidate] = []
    public var bundled: [DefinitionCandidate] = []
    public var used: Int?
    public var exportable: [UInt8] = []
}

public struct BoardLoadError: Error, CustomStringConvertible, Sendable {
    public enum Reason: Sendable {
        case unlockInProgress
    }

    public let reason: Reason

    public var description: String {
        switch reason {
        case .unlockInProgress:
            "This board is waiting for an unlock that never compled. Replug keyboard to continue."
        }
    }
}

public enum BoardLoader {
    public static func load(_ protocol: VialProtocol, identity: DeviceIdentity, sources: DefinitionSources = DefinitionSources(),
                            chosen: DefinitionRef? = nil) async throws -> BoardLoad {
        var load = BoardLoad()
        if try await `protocol`.detect() != nil {
            let status = try await `protocol`.unlockStatus()
            if status.inProgress && !status.unlocked { throw BoardLoadError(reason: .unlockInProgress) }
            let loaded = try await Vial.loadKeyboard(`protocol`)
            load.isVial = true
            load.lock = status
            load.keyboard = loaded.keyboard
            load.exportable = loaded.definitionJSON
            return load
        }
        let viaProtocol = try await `protocol`.protocolVersion()
        let found = viaCandidates(identity, viaProtocol: viaProtocol, sources: sources)
        load.candidates = found.candidates
        load.bundled = found.bundled
        var pick = DefinitionCandidate.resolve(found.candidates, chosen: chosen)
        if pick == nil, chosen == nil, found.bundled.count == 1 {
            pick = found.candidates.firstIndex { $0.ref == found.bundled[0].ref }
        }
        guard let pick else { return load }
        let candidate = found.candidates[pick]
        load.used = pick
        load.exportable = found.bytes[candidate.ref] ?? []
        var definition = candidate.definition
        if definition.vendorId == 0 && definition.productId == 0 {
            definition.vendorId = identity.vendorId
            definition.productId = identity.productId
        }
        load.keyboard = try await Via.loadKeyboard(`protocol`, definition: definition)
        return load
    }
}
