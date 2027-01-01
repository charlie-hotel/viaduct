public struct BoardContents: Sendable, Equatable {
    public var layout = SavedLayout()
    public var macroBytes: [UInt8] = []
    public var macroBufferSize: UInt16 = 0
}

public struct LayoutChanges: Sendable, Equatable {
    public struct KeyChange: Sendable, Equatable {
        public var layer: UInt8
        public var row: UInt8
        public var column: UInt8
        public var now: Keycode
        public var then: Keycode
    }

    public struct KnobChange: Sendable, Equatable {
        public var layer: UInt8
        public var knob: UInt8
        public var clockwise: Bool
        public var now: Keycode
        public var then: Keycode
    }

    public var keymapFits = true
    public var keys: [KeyChange] = []
    public var knobs: [KnobChange] = []
    public var layoutOptions: UInt32?
    public var macros: [Int] = []
    public var tapDances: [Int] = []
    public var combos: [Int] = []
    public var keyOverrides: [Int] = []
    public var altRepeatKeys: [Int] = []
    public var qmkSettings: [UInt16] = []
    public var leftOut: [String] = []

    public var count: Int {
        keys.count + knobs.count + (layoutOptions == nil ? 0 : 1) + macros.count + tapDances.count + combos.count
            + keyOverrides.count + altRepeatKeys.count + qmkSettings.count
    }

    public var isEmpty: Bool { count == 0 }

    public func needsUnlock(_ file: SavedLayout) -> Bool {
        if !macros.isEmpty { return true }
        let boot = Keycode.named("QK_BOOT")
        if keys.contains(where: { $0.then == boot }) || knobs.contains(where: { $0.then == boot }) { return true }
        if combos.contains(where: { $0 < file.combos.count && file.combos[$0]?.output == boot }) { return true }
        return tapDances.contains { $0 < file.tapDances.count && file.tapDances[$0]?.actions.contains(boot) == true }
    }
}

public struct WriteProgress: Sendable, Equatable {
    public var done = 0
    public var total = 0
    public var notKept: [String] = []
    public var left = LayoutChanges()
}

public enum SavedLayoutTransfer {
    private static func counted(_ count: Int, _ one: String, _ many: String) -> String {
        "\(count) \(count == 1 ? one : many)"
    }

    public static func readFile(_ bytes: [UInt8], for keyboard: Keyboard) throws -> SavedLayout {
        if Via.isSavedLayout(bytes) {
            return try Via.readSavedLayout(bytes, table: Via.NameTable(keycodeVersion: keyboard.keycodeVersion),
                                           boardVersion: keyboard.keycodeVersion, rows: Int(keyboard.keymap.rows),
                                           columns: Int(keyboard.keymap.columns))
        }
        return try Vial.readSavedLayout(bytes, boardVersion: keyboard.keycodeVersion)
    }

    public static func readBoard(_ protocol: VialProtocol, _ keyboard: Keyboard, vendorId: UInt16,
                                 productId: UInt16) async throws -> BoardContents {
        var contents = BoardContents()
        let report = keyboard.report
        let version = keyboard.keycodeVersion
        var layout = SavedLayout()
        layout.format = .vil
        layout.vendorId = vendorId
        layout.productId = productId
        layout.keycodeVersion = version
        layout.viaProtocol = Int32(report.viaProtocol)
        if report.isVial {
            let identity = try await `protocol`.detect()
            layout.uid = identity?.keyboardUid
            layout.vialProtocol = Int32(clamping: identity?.protocolVersion ?? report.vialProtocol)
        }
        let keymap = try await Via.readKeymap(`protocol`, keyboard.definition, version: version)
        layout.keymap = (0..<keymap.layers).map { layer in
            (0..<keymap.rows).map { row in (0..<keymap.columns).map { column in Optional(keymap[layer, row, column]) } }
        }
        let knobs = try await EncoderMap.read(`protocol`, isVial: report.isVial, viaProtocol: report.viaProtocol,
                                              layers: keymap.layers, knobs: Layout.knobCount(keyboard.definition), version: version)
        layout.knobs = knobs.map { $0.map { SavedLayout.Knob(clockwise: $0.clockwise, counterClockwise: $0.counterClockwise) } }
        layout.layoutOptions = keyboard.definition.layoutLabels.isEmpty ? nil : try await `protocol`.keyboardValue(.layoutOptions)
        if report.macroCount > 0 {
            contents.macroBufferSize = try await `protocol`.macroBufferSize()
            contents.macroBytes = try await `protocol`.readMacros(count: report.macroCount, bufferSize: contents.macroBufferSize)
            layout.macros = MacroCodec.decode(contents.macroBytes, count: Int(report.macroCount), format: MacroFormat(report: report))
                .map { Optional($0) }
        }
        if report.isVial {
            layout.tapDances = try await Vial.readTapDances(`protocol`, count: report.tapDanceCount, version: version).map { Optional($0) }
            layout.combos = try await Vial.readCombos(`protocol`, count: report.comboCount, version: version).map { Optional($0) }
            layout.keyOverrides = try await Vial.readKeyOverrides(`protocol`, count: report.keyOverrideCount, version: version)
                .map { Optional($0) }
            layout.altRepeatKeys = try await Vial.readAltRepeatKeys(`protocol`, count: report.altRepeatKeyCount, version: version)
                .map { Optional($0) }
            if report.hasQmkSettings { layout.qmkSettings = try await `protocol`.readQmkSettings() }
        }
        contents.layout = layout
        return contents
    }

    private static func compareEntries<Entry: Equatable>(_ board: [Entry?], _ file: [Entry?], one: String, many: String,
                                                         into changes: inout [Int], leftOut: inout [String]) {
        guard !file.isEmpty else { return }
        if board.isEmpty {
            let lacked = file.compactMap { $0 }.count
            if lacked > 0 { leftOut.append("\(counted(lacked, one, many)) won’t be applied because this keyboard’s firmware doesn’t support them.") }
            return
        }
        for index in file.indices where index < board.count {
            if let wanted = file[index], wanted != board[index] { changes.append(index) }
        }
        let past = file.dropFirst(board.count).compactMap { $0 }.count
        if past > 0 {
            leftOut.append("\(counted(past, one, many)) in the file won’t be applied because this keyboard has room for only \(board.count).")
        }
    }

    public static func compare(_ board: BoardContents, _ file: SavedLayout, _ keyboard: Keyboard) -> LayoutChanges {
        var changes = LayoutChanges()
        let keymap = keyboard.keymap
        let current = board.layout
        let sameBoard = file.format == .via
            ? (file.vendorId == current.vendorId && file.productId == current.productId)
            : (file.uid != nil && file.uid == current.uid)
        if !file.keymap.isEmpty {
            if !sameBoard {
                changes.keymapFits = false
                changes.leftOut.append("Keycodes won’t be changed because the file is for a different keyboard.")
            } else if !file.isRectangular {
                changes.keymapFits = false
                changes.leftOut.append("Keycodes won’t be changed because the file’s layers aren’t all the same size.")
            } else if file.rows != Int(keymap.rows) || file.columns != Int(keymap.columns) {
                changes.keymapFits = false
                changes.leftOut.append("Keycodes won’t be changed because the file is for a keyboard with \(file.rows) rows and \(file.columns) "
                                       + "columns, and this keyboard has \(keymap.rows) rows and \(keymap.columns) columns.")
            } else {
                for (layer, grid) in file.keymap.enumerated() where layer < current.keymap.count {
                    for (row, line) in grid.enumerated() {
                        for (column, wanted) in line.enumerated() {
                            guard let wanted, let present = current.keymap[layer][row][column], wanted != present else { continue }
                            changes.keys.append(.init(layer: UInt8(layer), row: UInt8(row), column: UInt8(column), now: present, then: wanted))
                        }
                    }
                }
                if file.keymap.count > current.keymap.count {
                    changes.leftOut.append("\(counted(file.keymap.count - Int(keymap.layers), "layer", "layers")) in the file won’t be "
                                           + "applied because this keyboard has only \(keymap.layers).")
                }
            }
        }
        let hasFileKnobs = file.knobs.contains { $0.contains { $0.clockwise != nil || $0.counterClockwise != nil } }
        if hasFileKnobs && !sameBoard {
            changes.leftOut.append("Rotary encoder changes won’t be applied because the file is for a different keyboard.")
        } else if hasFileKnobs && current.knobs.isEmpty {
            changes.leftOut.append("Rotary encoder changes won’t be applied because this keyboard’s firmware doesn’t allow changing them.")
        } else {
            for (layer, knobs) in file.knobs.enumerated() where layer < current.knobs.count {
                for (index, knob) in knobs.enumerated() where index < current.knobs[layer].count {
                    let present = current.knobs[layer][index]
                    for (clockwise, wanted, now) in [(false, knob.counterClockwise, present.counterClockwise), (true, knob.clockwise, present.clockwise)] {
                        guard let wanted, let now, wanted != now else { continue }
                        changes.knobs.append(.init(layer: UInt8(layer), knob: UInt8(index), clockwise: clockwise, now: now, then: wanted))
                    }
                }
            }
        }
        if let options = file.layoutOptions, current.layoutOptions != nil, options != keyboard.layoutOptions {
            if sameBoard { changes.layoutOptions = options } else {
                changes.leftOut.append("Layout options won’t be applied because the file is for a different keyboard.")
            }
        }
        if !file.macros.isEmpty, keyboard.report.macroCount > 0 {
            var macros: [Int] = []
            var ignored: [String] = []
            compareEntries(current.macros, file.macros, one: "macro", many: "macros", into: &macros, leftOut: &ignored)
            if !macros.isEmpty {
                let merged = current.macros.indices.map { index in (index < file.macros.count ? file.macros[index] : nil) ?? current.macros[index] ?? [] }
                if let bytes = try? MacroCodec.encode(merged, format: MacroFormat(report: keyboard.report)) {
                    if bytes.count > Int(board.macroBufferSize) {
                        changes.leftOut.append("Macros won’t be applied because they need \(bytes.count) bytes and this keyboard has room "
                                               + "for \(board.macroBufferSize).")
                        macros = []
                    }
                } else {
                    changes.leftOut.append("Macros won’t be applied because they can’t be converted for this keyboard.")
                    macros = []
                }
            }
            changes.macros = macros
            changes.leftOut += ignored
        }
        compareEntries(current.tapDances, file.tapDances, one: "tap dance", many: "tap dances", into: &changes.tapDances, leftOut: &changes.leftOut)
        compareEntries(current.combos, file.combos, one: "combo", many: "combos", into: &changes.combos, leftOut: &changes.leftOut)
        compareEntries(current.keyOverrides, file.keyOverrides, one: "key override", many: "key overrides",
                       into: &changes.keyOverrides, leftOut: &changes.leftOut)
        compareEntries(current.altRepeatKeys, file.altRepeatKeys, one: "alt repeat key", many: "alt repeat keys",
                       into: &changes.altRepeatKeys, leftOut: &changes.leftOut)
        for qsid in file.qmkSettings.keys.sorted() {
            guard let present = current.qmkSettings[qsid], present != file.qmkSettings[qsid] else { continue }
            changes.qmkSettings.append(qsid)
        }
        return changes
    }

    public static func write(_ protocol: VialProtocol, _ keyboard: Keyboard, _ board: BoardContents, _ file: SavedLayout,
                             _ changes: LayoutChanges) async throws -> WriteProgress {
        var progress = WriteProgress()
        progress.total = changes.count
        let version = keyboard.keycodeVersion
        func record(_ kept: Bool, _ what: String) {
            progress.done += 1
            if !kept { progress.notKept.append(what) }
        }
        for key in changes.keys {
            let what = "layer \(key.layer), row \(key.row), column \(key.column)"
            let stored = try? await KeymapCodec.write(key.then, layer: key.layer, row: key.row, column: key.column, version: version, on: `protocol`)
            record(stored == key.then, what)
        }
        for knob in changes.knobs {
            let stored = try? await EncoderMap.write(knob.then, layer: knob.layer, knob: knob.knob, clockwise: knob.clockwise,
                                                     isVial: keyboard.report.isVial, version: version, on: `protocol`)
            record(stored == knob.then, "encoder \(knob.knob) on layer \(knob.layer)")
        }
        if let options = changes.layoutOptions {
            try await `protocol`.setKeyboardValue(.layoutOptions, options)
            record(try await `protocol`.keyboardValue(.layoutOptions) == options, "layout options")
        }
        if !changes.macros.isEmpty {
            let format = MacroFormat(report: keyboard.report)
            let merged = board.layout.macros.indices.map { index in
                (index < file.macros.count ? file.macros[index] : nil) ?? board.layout.macros[index] ?? []
            }
            let bytes = try MacroCodec.encode(merged, format: format)
            try await `protocol`.writeMacros(stored: board.macroBytes, bytes, bufferSize: board.macroBufferSize)
            let readBack = try await `protocol`.readMacros(count: keyboard.report.macroCount, bufferSize: board.macroBufferSize)
            let decoded = MacroCodec.decode(readBack, count: Int(keyboard.report.macroCount), format: format)
            for index in changes.macros { record(index < decoded.count && decoded[index] == merged[index], "macro \(index)") }
        }
        for index in changes.tapDances {
            guard let wanted = file.tapDances[index], let entry = Vial.encode(wanted, version: version) else { record(false, "tap dance \(index)"); continue }
            try await `protocol`.setTapDance(UInt8(index), entry)
            record(Vial.decode(try await `protocol`.tapDance(UInt8(index)), version: version) == wanted, "tap dance \(index)")
        }
        for index in changes.combos {
            guard let wanted = file.combos[index], let entry = Vial.encode(wanted, version: version) else { record(false, "combo \(index)"); continue }
            try await `protocol`.setCombo(UInt8(index), entry)
            record(Vial.decode(try await `protocol`.combo(UInt8(index)), version: version) == wanted, "combo \(index)")
        }
        for index in changes.keyOverrides {
            guard let wanted = file.keyOverrides[index], let entry = Vial.encode(wanted, version: version) else {
                record(false, "key override \(index)")
                continue
            }
            try await `protocol`.setKeyOverride(UInt8(index), entry)
            record(Vial.decode(try await `protocol`.keyOverride(UInt8(index)), version: version) == wanted, "key override \(index)")
        }
        for index in changes.altRepeatKeys {
            guard let wanted = file.altRepeatKeys[index], let entry = Vial.encode(wanted, version: version) else {
                record(false, "alt repeat key \(index)")
                continue
            }
            try await `protocol`.setAltRepeatKey(UInt8(index), entry)
            record(Vial.decode(try await `protocol`.altRepeatKey(UInt8(index)), version: version) == wanted, "alt repeat key \(index)")
        }
        for qsid in changes.qmkSettings {
            guard let wanted = file.qmkSettings[qsid] else { continue }
            let written = (try? await `protocol`.setQmkSetting(qsid, wanted)) != nil
            let stored = written ? try? await `protocol`.qmkSetting(qsid, width: QmkSetting.width(qsid)) : nil
            record(stored == wanted, "QMK setting \(qsid)")
        }
        return progress
    }
}
