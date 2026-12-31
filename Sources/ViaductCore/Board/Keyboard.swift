public struct Keymap: Sendable, Equatable {
    public private(set) var layers: UInt8 = 0
    public private(set) var rows: UInt8 = 0
    public private(set) var columns: UInt8 = 0
    private var cells: [Keycode] = []

    public init() {}

    public init(layers: UInt8, rows: UInt8, columns: UInt8) {
        self.layers = layers
        self.rows = rows
        self.columns = columns
        cells = Array(repeating: .no, count: Int(layers) * Int(rows) * Int(columns))
    }

    public var isEmpty: Bool { cells.isEmpty }

    public func contains(layer: UInt8, row: UInt8, column: UInt8) -> Bool {
        layer < layers && row < rows && column < columns
    }

    private func slot(_ layer: UInt8, _ row: UInt8, _ column: UInt8) -> Int {
        (Int(layer) * Int(rows) + Int(row)) * Int(columns) + Int(column)
    }

    public subscript(layer: UInt8, row: UInt8, column: UInt8) -> Keycode {
        get { contains(layer: layer, row: row, column: column) ? cells[slot(layer, row, column)] : .no }
        set {
            guard contains(layer: layer, row: row, column: column) else { return }
            cells[slot(layer, row, column)] = newValue
        }
    }
}

public struct LayoutOptionGroup: Sendable, Equatable {
    public var name: String
    public var options: [String]

    public init(name: String, options: [String]) {
        self.name = name
        self.options = options
    }

    public var count: Int { options.isEmpty ? 2 : options.count }

    var bits: Int {
        var width = 1
        while (1 << width) < count && width < 5 { width += 1 }
        return width
    }

    public static func parse(_ labels: [String]) -> [LayoutOptionGroup] {
        labels.map { label in
            let parts = label.split(separator: KeyboardDefinition.labelSeparator, omittingEmptySubsequences: false).map(String.init)
            return LayoutOptionGroup(name: parts.first ?? "", options: Array(parts.dropFirst()))
        }
    }

    public static func decode(_ raw: UInt32, groups: [LayoutOptionGroup]) -> [UInt8] {
        var remaining = raw
        var choices: [UInt8] = []
        for group in groups.reversed() {
            choices.insert(UInt8(remaining & ((1 << UInt32(group.bits)) - 1)), at: 0)
            remaining >>= UInt32(group.bits)
        }
        return choices
    }

    public static func encode(_ selection: [UInt8], groups: [LayoutOptionGroup]) -> UInt32 {
        zip(groups, selection + [UInt8](repeating: 0, count: max(0, groups.count - selection.count))).reduce(UInt32(0)) { packed, item in
            packed << UInt32(item.0.bits) | (UInt32(item.1) & ((1 << UInt32(item.0.bits)) - 1))
        }
    }
}

public struct BoardReport: Sendable, Equatable {
    public var viaProtocol: UInt16 = 0
    public var isVial = false
    public var vialProtocol: UInt32 = 0
    public var macroCount: UInt8 = 0
    public var tapDanceCount: UInt8 = 0
    public var comboCount: UInt8 = 0
    public var keyOverrideCount: UInt8 = 0
    public var altRepeatKeyCount: UInt8 = 0
    public var capsWord = false
    public var layerLock = false
    public var hasQmkSettings = false
    public var firmwareVersion: UInt32 = 0

    public init() {}
}

public struct KnobTurns: Sendable, Equatable {
    public var counterClockwise: Keycode = .no
    public var clockwise: Keycode = .no

    public init(counterClockwise: Keycode = .no, clockwise: Keycode = .no) {
        self.counterClockwise = counterClockwise
        self.clockwise = clockwise
    }
}

public struct Keyboard: Sendable, Equatable {
    public var definition: KeyboardDefinition
    public var keymap: Keymap
    public var report = BoardReport()
    public var layoutOptions: UInt32
    public var layoutSelection: [UInt8]
    public var keycodeVersion: Qmk.KeycodeVersion
    public var tapDances: [TapDance] = []
    public var combos: [Combo] = []
    public var keyOverrides: [KeyOverride] = []
    public var altRepeatKeys: [AltRepeatKey] = []
    public var encoderMap: [[KnobTurns]] = []
    public var comboTerm: UInt16?

    public var name: String { definition.name }

    public init(definition: KeyboardDefinition, keymap: Keymap, layoutOptions: UInt32, keycodeVersion: Qmk.KeycodeVersion) throws {
        guard definition.matrixRows > 0, definition.matrixColumns > 0 else {
            throw InvalidArgumentError("The definition’s matrix has no rows or columns.")
        }
        guard keymap.rows == definition.matrixRows, keymap.columns == definition.matrixColumns else {
            throw InvalidArgumentError("The keyboard’s keymap has \(keymap.rows) rows and \(keymap.columns) columns, but the definition "
                                       + "has \(definition.matrixRows) rows and \(definition.matrixColumns) columns.")
        }
        self.definition = definition
        self.keymap = keymap
        self.layoutOptions = layoutOptions
        self.keycodeVersion = keycodeVersion
        layoutSelection = LayoutOptionGroup.decode(layoutOptions, groups: LayoutOptionGroup.parse(definition.layoutLabels))
    }

    public func isVisible(_ key: DefinitionKey) -> Bool {
        key.layoutIndex < 0 || (key.layoutIndex < layoutSelection.count && Int(layoutSelection[key.layoutIndex]) == key.layoutOption)
    }

    public func keycode(for key: DefinitionKey, layer: UInt8) -> Keycode {
        keymap[layer, key.row, key.column]
    }

    public func turn(knob: Int, clockwise: Bool, layer: UInt8) -> Keycode? {
        guard Int(layer) < encoderMap.count, knob >= 0, knob < encoderMap[Int(layer)].count else { return nil }
        let turns = encoderMap[Int(layer)][knob]
        return clockwise ? turns.clockwise : turns.counterClockwise
    }
}

public enum Layout {
    public static func placeKeys(_ definition: KeyboardDefinition, selection: [UInt8]) -> [DefinitionKey] {
        let offsets = KeyLayoutReader.optionShifts(definition.keys)
        return definition.keys.filter { key in
            key.layoutIndex < 0 || Int(key.layoutIndex < selection.count ? selection[key.layoutIndex] : 0) == key.layoutOption
        }.map { original in
            guard let shift = offsets["\(original.layoutIndex),\(original.layoutOption)"] else { return original }
            var key = original
            key.x -= shift.0
            key.y -= shift.1
            return key
        }
    }

    public static func optionKeys(_ definition: KeyboardDefinition, group: Int, choice: UInt8) -> [DefinitionKey] {
        definition.keys.filter { $0.layoutIndex == group && $0.layoutOption == Int(choice) }
    }

    public static func knobCount(_ definition: KeyboardDefinition) -> UInt8 {
        UInt8(clamping: (definition.keys.map(\.encoderIndex).max() ?? -1) + 1)
    }
}
