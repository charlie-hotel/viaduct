import Foundation
import Observation
import ViaductCore

enum BoardSection: Hashable {
    case keymap
    case macros
    case tapDance
    case combos
    case keyOverrides
    case altRepeatKeys
    case qmkSettings
    case lighting
    case audio
    case menu(Int)
}

struct EditingField {
    let id: String
    let set: @MainActor (Keycode?) -> Void
}

@MainActor
@Observable
final class FeatureState {
    var editingField: EditingField?
    var macros: [Macro] = []
    var macroBytes: [UInt8] = []
    var macroBufferSize: UInt16 = 0
    var macrosLoaded = false
    var qmkSettings: [UInt16: UInt32] = [:]
    var qmkSettingsLoaded = false
    var lighting: [Lighting.Values] = []
    var vialRgb: Lighting.VialRgbInfo?
    var vialRgbEffects: [UInt16] = []
    var lightingLoaded = false
    var audio: Audio.Values?
    var customValues: CustomValues = [:]
    var customLoaded = false
    var message: String?
}

extension BoardSession {
    var sections: [(BoardSection, String, String)] {
        guard let keyboard else { return [] }
        let report = keyboard.report
        var result: [(BoardSection, String, String)] = [(.keymap, "Keymap", "keyboard")]
        if report.macroCount > 0 { result.append((.macros, "Macros", "text.append")) }
        if report.tapDanceCount > 0 { result.append((.tapDance, "Tap Dance", "hand.tap")) }
        if report.comboCount > 0 { result.append((.combos, "Combos", "square.on.square")) }
        if report.keyOverrideCount > 0 { result.append((.keyOverrides, "Key Overrides", "arrow.triangle.swap")) }
        if report.altRepeatKeyCount > 0 { result.append((.altRepeatKeys, "Alt Repeat Keys", "repeat")) }
        if report.hasQmkSettings { result.append((.qmkSettings, "QMK Settings", "slider.horizontal.3")) }
        if !Lighting.targets(of: keyboard).isEmpty { result.append((.lighting, "Lighting", "lightbulb")) }
        if !report.isVial && report.viaProtocol >= 11 && keyboard.definition.menuIds.contains("qmk_audio") {
            result.append((.audio, "Audio", "speaker.wave.2"))
        }
        for (index, menu) in keyboard.definition.customMenus.enumerated() where menuApplies(menu) {
            result.append((.menu(index), menu.label.isEmpty ? "Menu \(index + 1)" : menu.label, "list.bullet.rectangle"))
        }
        return result
    }

    var macroContext: MacroContext? {
        guard let keyboard else { return nil }
        return MacroContext(format: MacroFormat(report: keyboard.report), version: keyboard.keycodeVersion,
                            host: app?.host ?? .us)
    }

    func pick(_ keycode: Keycode, undo: UndoManager?) {
        if let field = features.editingField {
            field.set(keycode)
        } else if selectedTarget != nil, canStore(keycode) {
            assign(keycode, undo: undo)
            selectNextKey()
        } else {
            assign(keycode, undo: undo)
        }
    }

    func selectNextKey() {
        guard let current = selectedKey else { return }
        let keys = placedKeys.enumerated().filter { !$0.element.decal }
            .map { (index: $0.offset, centre: KeyGeometry($0.element).centre) }
            .sorted { ($0.centre.y, $0.centre.x) < ($1.centre.y, $1.centre.x) }
        var rows: [[(index: Int, centre: CGPoint)]] = []
        for key in keys {
            if let last = rows.last?.last, key.centre.y - last.centre.y < 0.5 {
                rows[rows.count - 1].append(key)
            } else {
                rows.append([key])
            }
        }
        let ordered = rows.flatMap { $0.sorted { $0.centre.x < $1.centre.x } }
        guard let position = ordered.firstIndex(where: { $0.index == current }) else { return }
        selectedKey = ordered[(position + 1) % ordered.count].index
    }

    var hasPickTarget: Bool { features.editingField != nil || selectedTarget != nil }

    private func run(_ body: @escaping @MainActor (VialProtocol) async throws -> Void) {
        guard let handle = protocolHandle else { return }
        busy += 1
        Task {
            defer { busy -= 1 }
            do {
                try await body(handle)
            } catch {
                features.message = "\(error)"
            }
        }
    }

    private func registerUndo(_ undo: UndoManager?, _ name: String, _ action: @escaping @MainActor (BoardSession) -> Void) {
        undo?.registerUndo(withTarget: self) { session in MainActor.assumeIsolated { action(session) } }
        undo?.setActionName(name)
    }

    func setTapDance(_ index: Int, _ dance: TapDance, undo: UndoManager?) {
        guard let keyboard, index < keyboard.tapDances.count, keyboard.tapDances[index] != dance else { return }
        guard let entry = Vial.encode(dance, version: keyboard.keycodeVersion) else {
            features.message = "This keyboard’s firmware can’t store one of these keycodes."
            return
        }
        let previous = keyboard.tapDances[index]
        self.keyboard?.tapDances[index] = dance
        run { handle in
            try await handle.setTapDance(UInt8(index), entry)
            let stored = Vial.decode(try await handle.tapDance(UInt8(index)), version: keyboard.keycodeVersion)
            self.keyboard?.tapDances[index] = stored
            self.features.message = stored == dance ? nil : EntryDifferences.tapDance(index, requested: dance, saved: stored)
            self.registerUndo(undo, "Change Tap Dance") { $0.setTapDance(index, previous, undo: undo) }
        }
    }

    func setCombo(_ index: Int, _ combo: Combo, undo: UndoManager?) {
        guard let keyboard, index < keyboard.combos.count, keyboard.combos[index] != combo else { return }
        guard let entry = Vial.encode(combo, version: keyboard.keycodeVersion) else {
            features.message = "This keyboard’s firmware can’t store one of these keycodes."
            return
        }
        let previous = keyboard.combos[index]
        self.keyboard?.combos[index] = combo
        run { handle in
            try await handle.setCombo(UInt8(index), entry)
            let stored = Vial.decode(try await handle.combo(UInt8(index)), version: keyboard.keycodeVersion)
            self.keyboard?.combos[index] = stored
            self.features.message = stored == combo ? nil : EntryDifferences.combo(index, requested: combo, saved: stored)
            self.registerUndo(undo, "Change Combo") { $0.setCombo(index, previous, undo: undo) }
        }
    }

    func setKeyOverride(_ index: Int, _ rule: KeyOverride, undo: UndoManager?) {
        guard let keyboard, index < keyboard.keyOverrides.count, keyboard.keyOverrides[index] != rule else { return }
        guard let entry = Vial.encode(rule, version: keyboard.keycodeVersion) else {
            features.message = "This keyboard’s firmware can’t store one of these keycodes."
            return
        }
        let previous = keyboard.keyOverrides[index]
        self.keyboard?.keyOverrides[index] = rule
        run { handle in
            try await handle.setKeyOverride(UInt8(index), entry)
            let stored = Vial.decode(try await handle.keyOverride(UInt8(index)), version: keyboard.keycodeVersion)
            self.keyboard?.keyOverrides[index] = stored
            self.features.message = stored == rule ? nil : EntryDifferences.keyOverride(index, requested: rule, saved: stored)
            self.registerUndo(undo, "Change Key Override") { $0.setKeyOverride(index, previous, undo: undo) }
        }
    }

    func setAltRepeatKey(_ index: Int, _ rule: AltRepeatKey, undo: UndoManager?) {
        guard let keyboard, index < keyboard.altRepeatKeys.count, keyboard.altRepeatKeys[index] != rule else { return }
        guard let entry = Vial.encode(rule, version: keyboard.keycodeVersion) else {
            features.message = "This keyboard’s firmware can’t store one of these keycodes."
            return
        }
        let previous = keyboard.altRepeatKeys[index]
        self.keyboard?.altRepeatKeys[index] = rule
        run { handle in
            try await handle.setAltRepeatKey(UInt8(index), entry)
            let stored = Vial.decode(try await handle.altRepeatKey(UInt8(index)), version: keyboard.keycodeVersion)
            self.keyboard?.altRepeatKeys[index] = stored
            self.features.message = stored == rule ? nil : EntryDifferences.altRepeatKey(index, requested: rule, saved: stored)
            self.registerUndo(undo, "Change Alt Repeat Key") { $0.setAltRepeatKey(index, previous, undo: undo) }
        }
    }

    func loadMacros() {
        guard let keyboard, !features.macrosLoaded, let context = macroContext else { return }
        run { handle in
            let size = try await handle.macroBufferSize()
            let bytes = try await handle.readMacros(count: keyboard.report.macroCount, bufferSize: size)
            let actions = MacroCodec.decode(bytes, count: Int(keyboard.report.macroCount), format: context.format)
            self.features.macroBufferSize = size
            self.features.macroBytes = bytes
            self.features.macros = actions.map { MacroSteps.steps(of: $0, context) }
            self.features.macrosLoaded = true
        }
    }

    func macroBytesUsed(_ macros: [Macro]) -> Int? {
        guard let context = macroContext else { return nil }
        let actions = macros.map { MacroSteps.actions(of: $0, context).actions }
        return (try? MacroCodec.encode(actions, format: context.format))?.count
    }

    func macroProblems(_ macro: Macro) -> [MacroProblem] {
        guard let context = macroContext else { return [] }
        return MacroSteps.actions(of: macro, context).problems
    }

    func setMacro(_ index: Int, _ macro: Macro, undo: UndoManager?) {
        guard let keyboard, let context = macroContext, index < features.macros.count, features.macros[index] != macro else {
            return
        }
        var all = features.macros
        let previous = all[index]
        all[index] = macro
        features.macros = all
        let writings = all.map { MacroSteps.actions(of: $0, context) }
        if let problem = writings[index].problems.first {
            features.message = problem.what
            return
        }
        let bytes: [UInt8]
        do {
            bytes = try MacroCodec.encode(writings.map(\.actions), format: context.format)
        } catch {
            features.message = "\(error)"
            return
        }
        guard bytes.count <= Int(features.macroBufferSize) else {
            features.message = "The macros need \(bytes.count) bytes, but this keyboard has room for \(features.macroBufferSize)."
            return
        }
        let stored = features.macroBytes
        let size = features.macroBufferSize
        run { handle in
            try await handle.writeMacros(stored: stored, bytes, bufferSize: size)
            let readBack = try await handle.readMacros(count: keyboard.report.macroCount, bufferSize: size)
            self.features.macroBytes = readBack
            let decoded = MacroCodec.decode(readBack, count: Int(keyboard.report.macroCount), format: context.format)
            self.features.message = decoded == writings.map(\.actions) ? nil
                : EntryDifferences.macros(requested: writings.map(\.actions), saved: decoded)
            self.registerUndo(undo, "Change Macro") { $0.setMacro(index, previous, undo: undo) }
        }
    }

    func loadQmkSettings() {
        guard !features.qmkSettingsLoaded else { return }
        run { handle in
            self.features.qmkSettings = try await handle.readQmkSettings()
            self.features.qmkSettingsLoaded = true
        }
    }

    func setQmkSettings(_ writes: [UInt16: UInt32], undo: UndoManager?) {
        let previous = writes.keys.reduce(into: [UInt16: UInt32]()) { $0[$1] = features.qmkSettings[$1] }
        guard writes.contains(where: { previous[$0.key] != $0.value }) else { return }
        for (qsid, value) in writes { features.qmkSettings[qsid] = value }
        run { handle in
            for (qsid, value) in writes.sorted(by: { $0.key < $1.key }) {
                try await handle.setQmkSetting(qsid, value)
                let stored = try await handle.qmkSetting(qsid, width: QmkSetting.width(qsid))
                self.features.qmkSettings[qsid] = stored
                if stored != value { self.features.message = "The keyboard saved \(stored) instead of \(value) for this setting." }
                if qsid == QmkSetting.comboTerm { self.keyboard?.comboTerm = UInt16(truncatingIfNeeded: stored) }
            }
            self.registerUndo(undo, "Change QMK Setting") { $0.setQmkSettings(previous, undo: undo) }
        }
    }

    func resetQmkSettings() {
        run { handle in
            try await handle.resetQmkSettings()
            self.features.qmkSettings = try await handle.readQmkSettings()
        }
    }

    var lightingTargets: [Lighting.Target] {
        keyboard.map { Lighting.targets(of: $0) } ?? []
    }

    func loadLighting() {
        guard !features.lightingLoaded else { return }
        let targets = lightingTargets
        run { handle in
            var info: Lighting.VialRgbInfo?
            var effects: [UInt16] = []
            if targets.contains(where: { $0.wire == .vialRgb }) {
                info = try await Lighting.readVialRgbInfo(handle)
                effects = try await Lighting.readVialRgbEffects(handle)
            }
            var values: [Lighting.Values] = []
            for target in targets {
                values.append(try await Lighting.read(handle, target, maxBrightness: info?.maxBrightness ?? 255))
            }
            self.features.vialRgb = info
            self.features.vialRgbEffects = effects
            self.features.lighting = values
            self.features.lightingLoaded = true
        }
    }

    func setLighting(_ index: Int, _ values: Lighting.Values, line: Lighting.Line, save: Bool = true) {
        let targets = lightingTargets
        guard index < targets.count, index < features.lighting.count else { return }
        features.lighting[index] = values
        let maxBrightness = features.vialRgb?.maxBrightness ?? 255
        run { handle in
            try await Lighting.write(handle, targets[index], line: line, values, maxBrightness: maxBrightness)
            if save { try await Lighting.save(handle, targets[index]) }
        }
    }

    func loadAudio() {
        guard features.audio == nil else { return }
        run { handle in self.features.audio = try await Audio.read(handle) }
    }

    func setAudio(_ setting: Audio.Setting, _ value: Bool) {
        run { handle in
            try await Audio.write(handle, setting, value)
            self.features.audio = try await Audio.read(handle)
        }
    }

    func playIndication() {
        run { handle in try await Audio.playIndication(handle) }
    }

    func menuApplies(_ menu: CustomMenu) -> Bool {
        CustomMenuValues.allHold(menu.conditions, features.customValues,
                                 firmwareVersion: keyboard?.report.firmwareVersion ?? 0)
    }

    func loadCustomValues() {
        guard let keyboard, !features.customLoaded else { return }
        let firmwareNeeded = !keyboard.report.isVial && keyboard.report.firmwareVersion == 0
        run { handle in
            if firmwareNeeded, let version = try? await handle.keyboardValue(.firmwareVersion) {
                self.keyboard?.report.firmwareVersion = version
            }
            let menus = (self.keyboard?.definition.customMenus ?? []).filter { self.menuApplies($0) }
            let controls = menus.flatMap { $0.submenus.flatMap(\.controls) }.filter(\.isBound)
            var values: CustomValues = [:]
            for control in controls where values[control.name] == nil {
                do {
                    values[control.name] = try await CustomMenuValues.read(handle, control)
                } catch is ProtocolError {
                    continue
                }
            }
            self.features.customValues = values
            self.features.customLoaded = true
        }
    }

    func setCustomValue(_ control: CustomControl, _ value: [UInt8], save: Bool = true) {
        features.customValues[control.name] = value
        run { handle in
            try await CustomMenuValues.write(handle, control, value)
            if save { try await handle.saveCustomValues(channel: control.channel) }
        }
    }

}
