import SwiftUI
import ViaductCore

enum PickerCategory: String, CaseIterable, Identifiable {
    case basic = "Basic"
    case layers = "Layers"
    case quantum = "Quantum"
    case media = "Media"
    case mouse = "Mouse"
    case lighting = "Lighting"
    case macros = "Macros"
    case tapDance = "Tap Dance"
    case board = "Keyboard"
    case other = "Other"

    var id: String { rawValue }

    var groups: Set<String> {
        switch self {
        case .basic: ["basic", "modifiers", "internal"]
        case .quantum: ["quantum", "magic", "swap_hands", "connection"]
        case .media: ["media", "system", "audio"]
        case .mouse: ["mouse"]
        case .lighting: ["backlight", "rgb", "underglow", "rgb_matrix", "led_matrix"]
        case .board: ["kb", "user"]
        case .other: ["midi", "steno", "joystick", "programmable_button", "sequencer"]
        case .layers, .macros, .tapDance: []
        }
    }
}

struct PickerItem: Identifiable, Hashable {
    let keycode: Keycode
    let title: String
    let detail: String
    var id: String { keycode.name }
}

struct KeycodePicker: View {
    @AppStorage(KeyLegend.layerStyleKey) private var layerStyle = "qmk"
    let session: BoardSession
    let host: HostLayout
    @Environment(\.undoManager) private var undoManager
    @State private var category: PickerCategory = .basic
    @State private var search = ""
    @State private var expression = ""

    private var keyboard: Keyboard? { session.keyboard }

    private func items(_ category: PickerCategory) -> [PickerItem] {
        guard let keyboard else { return [] }
        let version = keyboard.keycodeVersion
        func item(_ keycode: Keycode) -> PickerItem {
            let legend = KeyLegend.of(keycode, host: host, definition: keyboard.definition, version: version)
            let title = [legend.top, legend.bottom].filter { !$0.isEmpty }.joined(separator: " ")
            return PickerItem(keycode: keycode, title: title.isEmpty ? KeyLegend.short(keycode.name) : title,
                              detail: KeyLegend.describe(keycode, version: version))
        }
        switch category {
        case .layers:
            let ops: [LayerOp] = [.momentary, .toggle, .to, .tapToggle, .oneShot, .default]
            return ops.flatMap { op in (0..<keyboard.keymap.layers).map { item(.layer(op, $0)) } }
        case .macros:
            return (0..<max(keyboard.report.macroCount, 0)).map { item(.macro($0)) }
        case .tapDance:
            return (0..<keyboard.report.tapDanceCount).map { item(.tapDance($0)) }
        default:
            let groups = category.groups
            var seen = Set<String>()
            var result: [PickerItem] = []
            for entry in Qmk.keycodes where groups.contains(entry.group) && entry.exists(in: version) && seen.insert(entry.name).inserted {
                if entry.group == "kb", let index = Int(entry.name.dropFirst(6)), index >= keyboard.definition.customKeycodes.count,
                   !keyboard.definition.customKeycodes.isEmpty { continue }
                result.append(item(.named(entry.name)))
            }
            return result
        }
    }

    private var visibleItems: [PickerItem] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return items(category) }
        return PickerCategory.allCases.flatMap(items).filter {
            $0.title.localizedCaseInsensitiveContains(query) || $0.detail.localizedCaseInsensitiveContains(query)
        }
    }

    private var availableCategories: [PickerCategory] {
        PickerCategory.allCases.filter { !items($0).isEmpty }
    }

    var body: some View {
        let _ = layerStyle
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Enter Keycode", text: $expression)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(applyExpression)
                Button("Set", action: applyExpression)
                    .disabled(parsedExpression == nil || !session.hasPickTarget)
            }
            HStack {
                Picker("Category", selection: $category) {
                    ForEach(availableCategories) { Text($0.rawValue).tag($0) }
                }
                .labelsHidden()
                .disabled(!search.isEmpty)
                TextField("Search Keycodes", text: $search)
                    .textFieldStyle(.roundedBorder)
            }
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 56, maximum: 80), spacing: 6)], spacing: 6) {
                    ForEach(visibleItems) { item in
                        Button {
                            session.pick(item.keycode, undo: undoManager)
                        } label: {
                            Text(item.title)
                                .font(.callout)
                                .lineLimit(2)
                                .minimumScaleFactor(0.6)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .disabled(!session.hasPickTarget)
                        .help(item.detail)
                        .draggable(item.keycode.name)
                        .accessibilityLabel(item.detail)
                    }
                }
            }
        }
    }

    private var parsedExpression: Keycode? {
        guard let keyboard else { return nil }
        return Qmk.parseExpression(expression, version: keyboard.keycodeVersion)
    }

    private func applyExpression() {
        guard let keycode = parsedExpression else { return }
        session.pick(keycode, undo: undoManager)
        expression = ""
    }
}

struct InspectorView: View {
    @Bindable var session: BoardSession
    let host: HostLayout

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            selectionSummary
            KeycodePicker(session: session, host: host)
        }
        .padding()
        .frame(minWidth: 280)
    }

    @ViewBuilder
    private var selectionSummary: some View {
        if session.features.editingField != nil {
            VStack(alignment: .leading, spacing: 4) {
                Text("Choosing a Keycode").font(.headline)
                Text("The keycode chosen below goes into the highlighted field.").foregroundStyle(.secondary)
            }
        } else if let index = session.selectedKey, index < session.placedKeys.count, let keyboard = session.keyboard {
            let key = session.placedKeys[index]
            VStack(alignment: .leading, spacing: 6) {
                if key.encoderIndex >= 0 && !key.encoderPush {
                    Text("Encoder \(key.encoderIndex)").font(.headline)
                    if key.encoderDirection < 0 {
                        Picker("Direction", selection: $session.knobClockwise) {
                            Text("Counterclockwise").tag(false)
                            Text("Clockwise").tag(true)
                        }
                        .pickerStyle(.segmented)
                        .labelsHidden()
                    } else {
                        Text(key.encoderDirection == 1 ? "Clockwise" : "Counterclockwise").foregroundStyle(.secondary)
                    }
                } else {
                    Text(session.keyName(row: key.row, column: key.column)).font(.headline)
                }
                if let target = session.target(of: key), let keycode = session.keycode(target) {
                    Text(KeyLegend.describe(keycode, version: keyboard.keycodeVersion))
                        .font(.body.monospaced())
                        .textSelection(.enabled)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("No Key Selected").font(.headline)
            }
        }
    }
}
