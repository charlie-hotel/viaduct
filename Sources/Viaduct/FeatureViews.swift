import SwiftUI
import ViaductCore

extension BoardSection {
    var usesKeycodes: Bool {
        switch self {
        case .keymap, .macros, .tapDance, .combos, .keyOverrides, .altRepeatKeys: true
        default: false
        }
    }
}

struct FeatureView: View {
    let session: BoardSession
    let section: BoardSection
    let host: HostLayout

    var body: some View {
        switch section {
        case .keymap:
            BoardCanvas(session: session, host: host).padding()
        case .macros:
            MacrosEditor(session: session, host: host)
        case .tapDance:
            TapDanceEditor(session: session, host: host)
        case .combos:
            CombosEditor(session: session, host: host)
        case .keyOverrides:
            KeyOverridesEditor(session: session, host: host)
        case .altRepeatKeys:
            AltRepeatEditor(session: session, host: host)
        case .qmkSettings:
            QmkSettingsEditor(session: session)
        case .lighting:
            LightingEditor(session: session)
        case .audio:
            AudioEditor(session: session)
        case .menu(let index):
            CustomMenuEditor(session: session, index: index)
        }
    }
}

struct KeycodeField: View {
    let session: BoardSession
    let host: HostLayout
    let id: String
    let label: String
    let keycode: Keycode?
    let set: @MainActor (Keycode?) -> Void

    private var isActive: Bool { session.features.editingField?.id == id }

    var body: some View {
        LabeledContent(label) {
            HStack(spacing: 6) {
                Button {
                    session.features.editingField = isActive ? nil : EditingField(id: id, set: set)
                } label: {
                    Text(title)
                        .foregroundStyle(keycode == nil ? .secondary : .primary)
                        .frame(minWidth: 140, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .tint(isActive ? .accentColor : nil)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: isActive ? 2 : 0))
                .help("Chooses this field as the target of the keycode picker")
                .accessibilityValue(title)
                .accessibilityAddTraits(isActive ? .isSelected : [])
                if keycode != nil {
                    Button("Clear", systemImage: "xmark.circle.fill") { set(nil) }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Empties this field")
                }
            }
        }
    }

    private var title: String {
        guard let keycode, let keyboard = session.keyboard else { return "None" }
        return KeyLegend.describe(keycode, version: keyboard.keycodeVersion)
    }
}

struct SlotList<Detail: View>: View {
    let count: Int
    let title: (Int) -> String
    let isEmpty: (Int) -> Bool
    @Binding var selection: Int?
    @ViewBuilder let detail: (Int) -> Detail

    var body: some View {
        HSplitView {
            List(0..<count, id: \.self, selection: $selection) { index in
                HStack {
                    Text(title(index))
                    Spacer()
                    if isEmpty(index) { Text("Empty").foregroundStyle(.tertiary) }
                }
            }
            .frame(minWidth: 180, idealWidth: 220, maxWidth: 320)
            Group {
                if let selection, selection < count {
                    ScrollView { detail(selection).padding() }
                } else {
                    ContentUnavailableView("No Entry Selected", systemImage: "list.bullet",
                                           description: Text("Select an entry in the list to edit it."))
                }
            }
            .frame(minWidth: 320, maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

struct TapDanceEditor: View {
    let session: BoardSession
    let host: HostLayout
    @Environment(\.undoManager) private var undo
    @State private var selection: Int? = 0

    var body: some View {
        let dances = session.keyboard?.tapDances ?? []
        SlotList(count: dances.count, title: { "TD(\($0))" }, isEmpty: { dances[$0].isEmpty }, selection: $selection) { index in
            let dance = dances[index]
            Form {
                Section {
                    ForEach(TapDance.Action.allCases, id: \.self) { action in
                        KeycodeField(session: session, host: host, id: "td\(index).\(action.rawValue)", label: name(action),
                                     keycode: dance[action]) { keycode in
                            var changed = dance
                            changed[action] = keycode
                            session.setTapDance(index, changed, undo: undo)
                        }
                    }
                }
                Section {
                    TextField("Tapping Term", value: Binding(get: { Int(dance.tappingTerm) }, set: { value in
                        var changed = dance
                        changed.tappingTerm = UInt16(clamping: value)
                        session.setTapDance(index, changed, undo: undo)
                    }), format: .number)
                    .help("Time in milliseconds within which presses count as one dance")
                }
            }
            .formStyle(.grouped)
        }
    }

    private func name(_ action: TapDance.Action) -> String {
        switch action {
        case .tap: "Tap"
        case .hold: "Hold"
        case .doubleTap: "Double Tap"
        case .tapHold: "Tap Then Hold"
        }
    }
}

struct CombosEditor: View {
    let session: BoardSession
    let host: HostLayout
    @Environment(\.undoManager) private var undo
    @State private var selection: Int? = 0

    var body: some View {
        let combos = session.keyboard?.combos ?? []
        SlotList(count: combos.count, title: { "Combo \($0)" }, isEmpty: { combos[$0].isEmpty }, selection: $selection) { index in
            let combo = combos[index]
            Form {
                Section("Keys Pressed Together") {
                    ForEach(0..<4, id: \.self) { input in
                        KeycodeField(session: session, host: host, id: "combo\(index).\(input)", label: "Key \(input + 1)",
                                     keycode: combo.inputs[input]) { keycode in
                            var changed = combo
                            changed.inputs[input] = keycode
                            changed.closeGaps()
                            session.setCombo(index, changed, undo: undo)
                        }
                    }
                }
                Section("Output") {
                    KeycodeField(session: session, host: host, id: "combo\(index).out", label: "Output Key", keycode: combo.output) { keycode in
                        var changed = combo
                        changed.output = keycode
                        session.setCombo(index, changed, undo: undo)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }
}

struct ModsPicker: View {
    let title: String
    let mods: Mods
    let set: (Mods) -> Void

    private static let all: [(Mods, String)] = [
        (.leftCtrl, "Left Control"), (.leftShift, "Left Shift"), (.leftAlt, "Left Option"), (.leftGui, "Left Command"),
        (.rightCtrl, "Right Control"), (.rightShift, "Right Shift"), (.rightAlt, "Right Option"), (.rightGui, "Right Command"),
    ]

    var body: some View {
        LabeledContent(title) {
            Grid(alignment: .leading) {
                GridRow {
                    ForEach(0..<4, id: \.self) { toggle(Self.all[$0]) }
                }
                GridRow {
                    ForEach(4..<8, id: \.self) { toggle(Self.all[$0]) }
                }
            }
        }
    }

    private func toggle(_ item: (Mods, String)) -> some View {
        Toggle(item.1, isOn: Binding(get: { mods.contains(item.0) }, set: { on in
            set(on ? mods.union(item.0) : mods.subtracting(item.0))
        }))
        .toggleStyle(.checkbox)
    }
}

struct KeyOverridesEditor: View {
    let session: BoardSession
    let host: HostLayout
    @Environment(\.undoManager) private var undo
    @State private var selection: Int? = 0

    var body: some View {
        let rules = session.keyboard?.keyOverrides ?? []
        let layers = Int(session.layerCount)
        SlotList(count: rules.count, title: { "Override \($0)" }, isEmpty: { rules[$0].isEmpty }, selection: $selection) { index in
            let rule = rules[index]
            let update: (KeyOverride) -> Void = { session.setKeyOverride(index, $0, undo: undo) }
            Form {
                Section {
                    Toggle("Enabled", isOn: Binding(get: { rule.isOn }, set: { on in
                        var changed = rule
                        changed.options = on ? rule.options.union(.enabled) : rule.options.subtracting(.enabled)
                        update(changed)
                    }))
                }
                Section {
                    KeycodeField(session: session, host: host, id: "ko\(index).trigger", label: "Trigger", keycode: rule.trigger) {
                        var changed = rule
                        changed.trigger = $0
                        update(changed)
                    }
                    ModsPicker(title: "With Modifiers", mods: rule.held) {
                        var changed = rule
                        changed.held = $0
                        update(changed)
                    }
                    ModsPicker(title: "Not With", mods: rule.notHeld) {
                        var changed = rule
                        changed.notHeld = $0
                        update(changed)
                    }
                }
                Section {
                    KeycodeField(session: session, host: host, id: "ko\(index).replacement", label: "Replacement",
                                 keycode: rule.replacement) {
                        var changed = rule
                        changed.replacement = $0
                        update(changed)
                    }
                    ModsPicker(title: "Hidden Modifiers", mods: rule.hidden) {
                        var changed = rule
                        changed.hidden = $0
                        update(changed)
                    }
                }
                Section("Layers") {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 4)) {
                        ForEach(0..<min(layers, 16), id: \.self) { layer in
                            Toggle("Layer \(layer)", isOn: Binding(get: { rule.layers & (1 << layer) != 0 }, set: { on in
                                var changed = rule
                                changed.layers = on ? rule.layers | (1 << layer) : rule.layers & ~(1 << layer)
                                update(changed)
                            }))
                            .toggleStyle(.checkbox)
                        }
                    }
                }
                Section("Options") {
                    option(rule, .oneMod, "Any one modifier is enough", update)
                    option(rule, .noReregister, "Don’t resend the trigger key afterward", update)
                    option(rule, .noUnregisterOnOtherKey, "Keep active when another key is pressed", update)
                }
            }
            .formStyle(.grouped)
        }
    }

    private func option(_ rule: KeyOverride, _ flag: KeyOverride.Options, _ title: String,
                        _ update: @escaping (KeyOverride) -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { rule.options.contains(flag) }, set: { on in
            var changed = rule
            changed.options = on ? rule.options.union(flag) : rule.options.subtracting(flag)
            update(changed)
        }))
    }
}

struct AltRepeatEditor: View {
    let session: BoardSession
    let host: HostLayout
    @Environment(\.undoManager) private var undo
    @State private var selection: Int? = 0

    var body: some View {
        let rules = session.keyboard?.altRepeatKeys ?? []
        SlotList(count: rules.count, title: { "Alt Repeat \($0)" }, isEmpty: { rules[$0].isEmpty }, selection: $selection) { index in
            let rule = rules[index]
            let update: (AltRepeatKey) -> Void = { session.setAltRepeatKey(index, $0, undo: undo) }
            Form {
                Section {
                    Toggle("Enabled", isOn: Binding(get: { rule.isOn }, set: { on in
                        var changed = rule
                        changed.options = on ? rule.options.union(.enabled) : rule.options.subtracting(.enabled)
                        update(changed)
                    }))
                }
                Section {
                    KeycodeField(session: session, host: host, id: "ar\(index).last", label: "Last Key", keycode: rule.lastKey) {
                        var changed = rule
                        changed.lastKey = $0
                        update(changed)
                    }
                    KeycodeField(session: session, host: host, id: "ar\(index).alt", label: "Alternate Key", keycode: rule.altKey) {
                        var changed = rule
                        changed.altKey = $0
                        update(changed)
                    }
                    ModsPicker(title: "Allowed Modifiers", mods: rule.allowed) {
                        var changed = rule
                        changed.allowed = $0
                        update(changed)
                    }
                }
                Section("Options") {
                    flag(rule, .defaultToThis, "Use when no other entry matches", update)
                    flag(rule, .bidirectional, "Work in both directions", update)
                    flag(rule, .ignoreHandedness, "Treat left and right modifiers alike", update)
                }
            }
            .formStyle(.grouped)
        }
    }

    private func flag(_ rule: AltRepeatKey, _ option: AltRepeatKey.Options, _ title: String,
                      _ update: @escaping (AltRepeatKey) -> Void) -> some View {
        Toggle(title, isOn: Binding(get: { rule.options.contains(option) }, set: { on in
            var changed = rule
            changed.options = on ? rule.options.union(option) : rule.options.subtracting(option)
            update(changed)
        }))
    }
}

struct MacrosEditor: View {
    let session: BoardSession
    let host: HostLayout
    @Environment(\.undoManager) private var undo
    @State private var selection: Int? = 0

    var body: some View {
        let features = session.features
        Group {
            if !features.macrosLoaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                VStack(spacing: 0) {
                    if session.isLocked {
                        LockedNotice(session: session, text: "This keyboard is locked. Unlock it to save macro changes.")
                    }
                    SlotList(count: features.macros.count, title: { "M\($0)" }, isEmpty: { features.macros[$0].isEmpty },
                             selection: $selection) { index in
                        MacroDetail(session: session, host: host, index: index, macro: features.macros[index]) {
                            session.setMacro(index, $0, undo: undo)
                        }
                    }
                    if let used = session.macroBytesUsed(features.macros) {
                        Text("\(used) of \(features.macroBufferSize) bytes used")
                            .font(.callout)
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.horizontal)
                            .padding(.vertical, 6)
                    }
                }
            }
        }
        .onAppear { session.loadMacros() }
    }
}

struct LockedNotice: View {
    let session: BoardSession
    let text: String

    var body: some View {
        HStack {
            Image(systemName: "lock")
            Text(text).frame(maxWidth: .infinity, alignment: .leading)
            Button("Unlock…") { session.unlock() }
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .padding([.horizontal, .top])
    }
}

struct MacroDetail: View {
    let session: BoardSession
    let host: HostLayout
    let index: Int
    let macro: Macro
    let update: (Macro) -> Void
    @State private var text: [Int: String] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            if macro.isEmpty {
                Text("This macro is empty. Add a step to start.").foregroundStyle(.secondary)
            }
            ForEach(Array(macro.enumerated()), id: \.offset) { position, step in
                HStack(alignment: .firstTextBaseline) {
                    Text(kindName(step.kind)).frame(width: 64, alignment: .leading).foregroundStyle(.secondary)
                    stepEditor(position, step)
                    Spacer()
                    Button("Move Up", systemImage: "arrow.up") { move(position, by: -1) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(position == 0)
                        .help("Moves this step earlier")
                    Button("Move Down", systemImage: "arrow.down") { move(position, by: 1) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless).disabled(position == macro.count - 1)
                        .help("Moves this step later")
                    Button("Remove", systemImage: "minus.circle") { remove(position) }
                        .labelStyle(.iconOnly).buttonStyle(.borderless)
                        .help("Removes this step")
                }
            }
            Menu("Add Step") {
                Button("Text") { append(.text("")) }
                Button("Key") { append(.key(.no)) }
                Button("Press Key") { append(.press(.no)) }
                Button("Release Key") { append(.release(.no)) }
                if session.macroContext?.format.hasWaits == true {
                    Button("Wait") { append(.wait(100)) }
                }
            }
            .fixedSize()
            ForEach(session.macroProblems(macro), id: \.step) { problem in
                Label("Step \(problem.step + 1): \(problem.what)", systemImage: "exclamationmark.triangle")
                    .foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder
    private func stepEditor(_ position: Int, _ step: MacroStep) -> some View {
        switch step.kind {
        case .text:
            TextField("Text to type", text: Binding(get: { text[position] ?? step.text }, set: { text[position] = $0 }))
                .textFieldStyle(.roundedBorder)
                .onSubmit { commitText(position) }
                .onDisappear { commitText(position) }
        case .key, .press, .release:
            KeycodeField(session: session, host: host, id: "macro\(index).\(position)", label: "", keycode: step.key) { keycode in
                var changed = macro
                changed[position].key = keycode ?? .no
                update(changed)
            }
        case .wait:
            TextField("Milliseconds", value: Binding(get: { Int(step.milliseconds) }, set: { value in
                var changed = macro
                changed[position].milliseconds = UInt32(clamping: max(0, value))
                update(changed)
            }), format: .number)
            .frame(width: 100)
            Text("ms").foregroundStyle(.secondary)
        }
    }

    private func kindName(_ kind: MacroStep.Kind) -> String {
        switch kind {
        case .text: "Text"
        case .key: "Key"
        case .press: "Press"
        case .release: "Release"
        case .wait: "Wait"
        }
    }

    private func commitText(_ position: Int) {
        guard let value = text[position], position < macro.count, macro[position].text != value else { return }
        var changed = macro
        changed[position].text = value
        text[position] = nil
        update(changed)
    }

    private func append(_ step: MacroStep) {
        update(macro + [step])
    }

    private func remove(_ position: Int) {
        var changed = macro
        changed.remove(at: position)
        text = [:]
        update(changed)
    }

    private func move(_ position: Int, by delta: Int) {
        let target = position + delta
        guard macro.indices.contains(target) else { return }
        var changed = macro
        changed.swapAt(position, target)
        text = [:]
        update(changed)
    }
}

struct QmkSettingsEditor: View {
    let session: BoardSession
    @Environment(\.undoManager) private var undo
    @State private var confirmReset = false

    private var settings: [UInt16: UInt32] { session.features.qmkSettings }

    var body: some View {
        Group {
            if !session.features.qmkSettingsLoaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form { sections }
                    .formStyle(.grouped)
            }
        }
        .onAppear { session.loadQmkSettings() }
        .confirmationDialog("Reset all QMK settings?", isPresented: $confirmReset) {
            Button("Reset Settings", role: .destructive) { session.resetQmkSettings() }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Every setting on this page returns to the value built into the firmware. This can’t be undone.")
        }
    }

    @ViewBuilder
    private var sections: some View {
        if has(QmkSetting.magic) {
            Section("Magic") {
                bit(QmkSetting.magic, QmkSetting.MagicBit.swapControlCapsLock, "Swap Caps Lock and Left Control")
                bit(QmkSetting.magic, QmkSetting.MagicBit.capsLockToControl, "Treat Caps Lock as Control")
                bit(QmkSetting.magic, QmkSetting.MagicBit.swapLeftAltGui, "Swap Left Option and Command")
                bit(QmkSetting.magic, QmkSetting.MagicBit.swapRightAltGui, "Swap Right Option and Command")
                bit(QmkSetting.magic, QmkSetting.MagicBit.noGui, "Disable Command Keys")
                bit(QmkSetting.magic, QmkSetting.MagicBit.swapGraveEscape, "Swap Grave and Escape")
                bit(QmkSetting.magic, QmkSetting.MagicBit.swapBackslashBksp, "Swap Backslash and Delete")
                bit(QmkSetting.magic, QmkSetting.MagicBit.nkro, "N-Key Rollover")
                bit(QmkSetting.magic, QmkSetting.MagicBit.swapLeftControlGui, "Swap Left Control and Command")
                bit(QmkSetting.magic, QmkSetting.MagicBit.swapRightControlGui, "Swap Right Control and Command")
            }
        }
        if has(QmkSetting.graveEscape) {
            Section("Grave Escape") {
                bit(QmkSetting.graveEscape, 0, "Send Escape with Option")
                bit(QmkSetting.graveEscape, 1, "Send Escape with Control")
                bit(QmkSetting.graveEscape, 2, "Send Escape with Command")
                bit(QmkSetting.graveEscape, 3, "Send Escape with Shift")
            }
        }
        if has(QmkSetting.tappingTerm) || has(QmkSetting.tapping) || has(QmkSetting.permissiveHold) {
            Section("Tap-Hold") {
                number(QmkSetting.tappingTerm, "Tapping Term", unit: "ms", range: 0...10000)
                bit(QmkSetting.tapping, QmkSetting.TappingBit.permissiveHold, "Permissive Hold")
                bit(QmkSetting.tapping, QmkSetting.TappingBit.notHoldOnOtherKey, "Ignore Mod-Tap Interrupt")
                bit(QmkSetting.tapping, QmkSetting.TappingBit.noQuickTap, "Tapping Force Hold")
                bit(QmkSetting.tapping, QmkSetting.TappingBit.retroTapping, "Retro Tapping")
                bit(QmkSetting.permissiveHold, 0, "Permissive Hold")
                bit(QmkSetting.holdOnOtherKey, 0, "Hold on Other Key Press")
                bit(QmkSetting.retroTapping, 0, "Retro Tapping")
                number(QmkSetting.quickTapTerm, "Quick Tap Term", unit: "ms", range: 0...10000)
                number(QmkSetting.tapCodeDelay, "Tap Code Delay", unit: "ms", range: 0...1000)
                number(QmkSetting.tapHoldCapsDelay, "Tap Hold Caps Delay", unit: "ms", range: 0...1000)
                number(QmkSetting.tappingToggle, "Tapping Toggle", unit: "taps", range: 0...100)
                bit(QmkSetting.chordalHold, 0, "Chordal Hold")
                number(QmkSetting.flowTap, "Flow Tap", unit: "ms", range: 0...10000)
            }
        }
        if has(QmkSetting.autoShift) {
            Section("Auto Shift") {
                bit(QmkSetting.autoShift, QmkSetting.AutoShiftBit.enable, "Enable")
                bit(QmkSetting.autoShift, QmkSetting.AutoShiftBit.modifiers, "Apply with Modifiers Held")
                number(QmkSetting.autoShiftTimeout, "Timeout", unit: "ms", range: 0...1000)
                bit(QmkSetting.autoShift, QmkSetting.AutoShiftBit.noSpecial, "Skip Symbols")
                bit(QmkSetting.autoShift, QmkSetting.AutoShiftBit.noNumeric, "Skip Numbers")
                bit(QmkSetting.autoShift, QmkSetting.AutoShiftBit.noAlpha, "Skip Letters")
                bit(QmkSetting.autoShift, QmkSetting.AutoShiftBit.repeat, "Key Repeat")
                bit(QmkSetting.autoShift, QmkSetting.AutoShiftBit.noAutoRepeat, "No Key Repeat After Timeout")
            }
        }
        if has(QmkSetting.comboTerm) {
            Section("Combos") {
                number(QmkSetting.comboTerm, "Combo Term", unit: "ms", range: 0...10000)
            }
        }
        if has(QmkSetting.oneShotTimeout) || has(QmkSetting.oneShotTapToggle) {
            Section("One Shot Keys") {
                number(QmkSetting.oneShotTapToggle, "Tap Toggle", unit: "taps", range: 0...50)
                number(QmkSetting.oneShotTimeout, "Timeout", unit: "ms", range: 0...60000)
            }
        }
        if has(QmkSetting.mouseDelay) {
            Section("Mouse Keys") {
                number(QmkSetting.mouseDelay, "Cursor Delay", unit: "ms", range: 0...65535)
                number(QmkSetting.mouseInterval, "Cursor Interval", unit: "ms", range: 0...65535)
                number(QmkSetting.mouseMoveDelta, "Cursor Move Delta", unit: "px", range: 0...65535)
                number(QmkSetting.mouseMaxSpeed, "Cursor Max Speed", unit: "steps", range: 0...65535)
                number(QmkSetting.mouseTimeToMax, "Cursor Time to Max", unit: "moves", range: 0...65535)
                number(QmkSetting.wheelDelay, "Wheel Delay", unit: "ms", range: 0...65535)
                number(QmkSetting.wheelInterval, "Wheel Interval", unit: "ms", range: 0...65535)
                number(QmkSetting.wheelMaxSpeed, "Wheel Max Speed", unit: "steps", range: 0...65535)
                number(QmkSetting.wheelTimeToMax, "Wheel Time to Max", unit: "moves", range: 0...65535)
            }
        }
        Section {
            Button("Reset All Settings…") { confirmReset = true }
        }
    }

    private func has(_ qsid: UInt16) -> Bool { settings[qsid] != nil }

    @ViewBuilder
    private func number(_ qsid: UInt16, _ title: String, unit: String, range: ClosedRange<Int>) -> some View {
        if let value = settings[qsid] {
            LabeledContent(title) {
                HStack {
                    TextField(title, value: Binding(get: { Int(value) }, set: { newValue in
                        session.setQmkSettings([qsid: UInt32(min(max(newValue, range.lowerBound), range.upperBound))], undo: undo)
                    }), format: .number)
                    .labelsHidden()
                    .multilineTextAlignment(.trailing)
                    .frame(width: 80)
                    Text(unit).foregroundStyle(.secondary).frame(width: 44, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder
    private func bit(_ qsid: UInt16, _ bit: Int, _ title: String) -> some View {
        if let value = settings[qsid] {
            Toggle(title, isOn: Binding(get: { (value >> UInt32(bit)) & 1 != 0 }, set: { on in
                session.setQmkSettings([qsid: QmkSetting.with(value, bit: bit, on: on)], undo: undo)
            }))
        }
    }
}

struct LightingEditor: View {
    let session: BoardSession

    var body: some View {
        let features = session.features
        Group {
            if !features.lightingLoaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                Form {
                    ForEach(Array(session.lightingTargets.enumerated()), id: \.offset) { index, target in
                        if index < features.lighting.count {
                            LightingSection(session: session, index: index, target: target, values: features.lighting[index])
                        }
                    }
                }
                .formStyle(.grouped)
            }
        }
        .onAppear { session.loadLighting() }
    }
}

struct LightingSection: View {
    let session: BoardSession
    let index: Int
    let target: Lighting.Target
    let values: Lighting.Values

    var body: some View {
        Section(target.kind.name) {
            if let on = values.on {
                Toggle("On", isOn: Binding(get: { on }, set: { value in
                    var changed = values
                    changed.on = value
                    session.setLighting(index, changed, line: .on)
                }))
            }
            if target.kind == .backlight {
                Toggle("Breathing", isOn: Binding(get: { values.effect != 0 }, set: { value in
                    var changed = values
                    changed.effect = value ? 1 : 0
                    session.setLighting(index, changed, line: .effect)
                }))
            } else {
                effectPicker
            }
            slider("Brightness", value: values.brightness, line: .brightness) { $0.brightness = $1 }
            if target.kind != .backlight {
                slider("Speed", value: values.speed, line: .speed) { $0.speed = $1 }
                ColorPicker("Color", selection: colour, supportsOpacity: false)
            }
        }
    }

    @ViewBuilder
    private var effectPicker: some View {
        let effects: [(UInt16, String)] = {
            switch target.kind {
            case .backlight: return []
            case .underglow:
                return [(0, "Off")] + Lighting.underglowEffects.flatMap { effect in
                    (0..<effect.count).map { offset in
                        (UInt16(effect.first) + UInt16(offset), effect.count == 1 ? effect.name : "\(effect.name) \(offset + 1)")
                    }
                }
            case .rgbMatrix:
                let all = Lighting.rgbMatrixEffects(target.wire)
                let supported = session.features.vialRgbEffects
                let list = target.wire == .vialRgb ? all.filter { supported.contains($0.value) } : all
                return [(0, "Off")] + list.map { ($0.value, $0.name) }
            }
        }()
        Picker("Effect", selection: Binding(get: { values.effect }, set: { value in
            var changed = values
            changed.effect = value
            session.setLighting(index, changed, line: .effect)
        })) {
            ForEach(effects, id: \.0) { Text($0.1).tag($0.0) }
        }
    }

    private func slider(_ title: String, value: UInt8, line: Lighting.Line,
                        apply: @escaping (inout Lighting.Values, UInt8) -> Void) -> some View {
        LabeledContent(title) {
            Slider(value: Binding(get: { Double(value) }, set: { newValue in
                var changed = values
                apply(&changed, UInt8(newValue.rounded()))
                session.setLighting(index, changed, line: line, save: false)
            }), in: 0...255) { editing in
                if !editing { session.setLighting(index, values, line: line, save: true) }
            }
            .frame(minWidth: 200)
        }
    }

    private var colour: Binding<Color> {
        Binding(get: {
            Color(hue: Double(values.hue) / 255, saturation: Double(values.saturation) / 255, brightness: 1)
        }, set: { newColour in
            let resolved = NSColor(newColour).usingColorSpace(.deviceRGB) ?? .white
            var changed = values
            changed.hue = UInt8((resolved.hueComponent * 255).rounded())
            changed.saturation = UInt8((resolved.saturationComponent * 255).rounded())
            session.setLighting(index, changed, line: .colour)
        })
    }
}

struct AudioEditor: View {
    let session: BoardSession

    var body: some View {
        Group {
            if let audio = session.features.audio {
                Form {
                    Section {
                        Toggle("Audio", isOn: Binding(get: { audio.on }, set: { session.setAudio(.on, $0) }))
                        Toggle("Clicky Sound", isOn: Binding(get: { audio.clicky }, set: { session.setAudio(.clicky, $0) }))
                            .disabled(!audio.on)
                    }
                    Section {
                        Button("Play Identification Sound") { session.playIndication() }
                    }
                }
                .formStyle(.grouped)
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { session.loadAudio() }
    }
}

struct CustomMenuEditor: View {
    let session: BoardSession
    let index: Int

    var body: some View {
        Group {
            if !session.features.customLoaded {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if let menu = session.keyboard?.definition.customMenus[safe: index] {
                Form {
                    ForEach(Array(menu.submenus.enumerated()), id: \.offset) { _, submenu in
                        if holds(menu.conditions + submenu.conditions) {
                            Section(submenu.label) {
                                ForEach(Array(submenu.controls.enumerated()), id: \.offset) { _, control in
                                    if holds(control.conditions) {
                                        CustomControlView(session: session, control: control,
                                                          ranges: submenu.controls.filter { $0.kind == .range })
                                    }
                                }
                            }
                        }
                    }
                }
                .formStyle(.grouped)
            }
        }
        .onAppear { session.loadCustomValues() }
    }

    private func holds(_ conditions: [String]) -> Bool {
        CustomMenuValues.allHold(conditions, session.features.customValues,
                                 firmwareVersion: session.keyboard?.report.firmwareVersion ?? 0)
    }
}

struct CustomControlView: View {
    let session: BoardSession
    let control: CustomControl
    let ranges: [CustomControl]

    private var value: [UInt8] { session.features.customValues[control.name] ?? [] }

    var body: some View {
        switch control.kind {
        case .range:
            let bounds = CustomMenuValues.rangeBounds(control, ranges, session.features.customValues)
            LabeledContent(control.label) {
                HStack {
                    Slider(value: Binding(get: { Double(CustomMenuValues.rangeValue(control, value)) }, set: { newValue in
                        apply(Int(newValue.rounded()), save: false)
                    }), in: Double(bounds.0)...Double(max(bounds.1, bounds.0 + 1))) { editing in
                        if !editing { apply(CustomMenuValues.rangeValue(control, value), save: true) }
                    }
                    .frame(minWidth: 180)
                    Text("\(CustomMenuValues.rangeValue(control, value))\(control.unit.isEmpty ? "" : " " + control.unit)")
                        .monospacedDigit()
                        .frame(minWidth: 56, alignment: .trailing)
                }
            }
        case .dropdown:
            Picker(control.label, selection: Binding(get: { value.first ?? 0 }, set: {
                session.setCustomValue(control, [$0])
            })) {
                ForEach(Array(control.options.enumerated()), id: \.offset) { _, option in
                    Text(option.name).tag(option.value)
                }
            }
        case .toggle:
            Toggle(control.label, isOn: Binding(get: { CustomMenuValues.isToggledOn(control, value) }, set: {
                session.setCustomValue(control, $0 ? control.on : control.off)
            }))
        case .button:
            LabeledContent(control.label) {
                Button(control.label) { session.setCustomValue(control, control.on) }
            }
        case .colour:
            ColorPicker(control.label, selection: Binding(get: {
                Color(hue: Double(value.first ?? 0) / 255, saturation: Double(value.dropFirst().first ?? 0) / 255, brightness: 1)
            }, set: { newColour in
                let resolved = NSColor(newColour).usingColorSpace(.deviceRGB) ?? .white
                session.setCustomValue(control, [UInt8((resolved.hueComponent * 255).rounded()),
                                                 UInt8((resolved.saturationComponent * 255).rounded())])
            }), supportsOpacity: false)
        case .keycode:
            KeycodeField(session: session, host: session.app?.host ?? .us, id: "menu.\(control.name)", label: control.label,
                         keycode: keycode) { newValue in
                guard let keyboard = session.keyboard,
                      let raw = Qmk.encode(newValue ?? .no, version: keyboard.keycodeVersion) else { return }
                session.setCustomValue(control, [UInt8(raw >> 8), UInt8(raw & 0xFF)])
            }
        case .label:
            LabeledContent(control.label) {
                Text(control.isBound ? CustomMenuValues.text(of: value) : control.text).foregroundStyle(.secondary)
            }
        }
    }

    private var keycode: Keycode? {
        guard value.count >= 2, let keyboard = session.keyboard else { return nil }
        return Qmk.decode(UInt16(value[0]) << 8 | UInt16(value[1]), version: keyboard.keycodeVersion)
    }

    private func apply(_ requested: Int, save: Bool) {
        let changed = CustomMenuValues.resolveRange(ranges, session.features.customValues, name: control.name, requested: requested)
        for range in ranges {
            guard let number = changed[range.name] else { continue }
            session.setCustomValue(range, CustomMenuValues.rangeBytes(range, number), save: save)
        }
        if changed.isEmpty && save { session.setCustomValue(control, value, save: true) }
    }
}
