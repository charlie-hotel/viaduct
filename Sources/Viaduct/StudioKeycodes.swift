import SwiftUI
import ViaductCore

@MainActor
enum StudioKeycodes {
    static let version = StudioLegend.version
    static let tokenPrefix = "zmk:"

    static let consumer: [String: UInt32] = [
        "KC_MUTE": 0xE2, "KC_VOLU": 0xE9, "KC_VOLD": 0xEA, "KC_MNXT": 0xB5, "KC_MPRV": 0xB6, "KC_MSTP": 0xB7,
        "KC_MPLY": 0xCD, "KC_MSEL": 0x183, "KC_EJCT": 0xB8, "KC_MAIL": 0x18A, "KC_CALC": 0x192, "KC_MYCM": 0x194,
        "KC_WSCH": 0x221, "KC_WHOM": 0x223, "KC_WBAK": 0x224, "KC_WFWD": 0x225, "KC_WSTP": 0x226, "KC_WREF": 0x227,
        "KC_WFAV": 0x22A, "KC_MFFD": 0xB3, "KC_MRWD": 0xB4, "KC_BRIU": 0x6F, "KC_BRID": 0x70, "KC_PWR": 0x30,
        "KC_SLEP": 0x32,
    ]

    static let mapped: Set<String> = ["key press", "transparent", "none", "momentary layer", "toggle layer", "to layer",
                                      "sticky layer", "layer-tap", "mod-tap", "sticky key"]

    static func behavior(_ board: StudioBoard, _ name: String) -> StudioBehavior? {
        board.behaviors.first { $0.name.lowercased() == name }
    }

    static func usage(_ name: String) -> UInt32? {
        if let id = consumer[name] { return HIDUsage.make(page: HIDUsage.consumerPage, id: id) }
        guard let entry = Qmk.find(name: name, version: version), (0x04...0xE7).contains(entry.value) else { return nil }
        return HIDUsage.make(page: HIDUsage.keyboardPage, id: UInt32(entry.value))
    }

    static func keyName(_ value: UInt32) -> String? {
        let id = HIDUsage.id(value)
        if HIDUsage.page(value) == HIDUsage.consumerPage { return consumer.first { $0.value == id }?.key }
        guard HIDUsage.page(value) == HIDUsage.keyboardPage, case .named(let name) = Qmk.decode(UInt16(truncatingIfNeeded: id), version: version) else {
            return nil
        }
        return name
    }

    static func modUsage(_ mods: Mods) -> UInt32? {
        guard let bit = (0..<8).first(where: { mods.rawValue & (1 << $0) != 0 }) else { return nil }
        let rest = Mods(rawValue: mods.rawValue & ~(1 << bit))
        return HIDUsage.make(page: HIDUsage.keyboardPage, id: 0xE0 + UInt32(bit), mods: rest)
    }

    static func mods(_ value: UInt32) -> Mods? {
        let id = HIDUsage.id(value)
        guard HIDUsage.page(value) == HIDUsage.keyboardPage, (0xE0...0xE7).contains(id) else { return nil }
        return Mods(rawValue: UInt8(1 << (id - 0xE0)) | HIDUsage.mods(value).rawValue)
    }

    static func binding(for keycode: Keycode, board: StudioBoard) -> StudioBinding? {
        func make(_ name: String, _ param1: UInt32 = 0, _ param2: UInt32 = 0) -> StudioBinding? {
            behavior(board, name).map { StudioBinding(behavior: Int32($0.id), param1: param1, param2: param2) }
        }
        func layer(_ index: UInt8) -> UInt32? { board.keymap.layers[safe: Int(index)]?.id }
        switch keycode {
        case .named("KC_TRNS"): return make("transparent")
        case .named("KC_NO"): return make("none")
        case .named("QK_BOOT"): return make("bootloader")
        case .named("QK_RBT"): return make("reset")
        case .named(let name):
            return usage(name).flatMap { make("key press", $0) }
        case .modified(let mods, let key):
            guard let value = usage(key), HIDUsage.page(value) == HIDUsage.keyboardPage else { return nil }
            return make("key press", value | UInt32(mods.rawValue) << 24)
        case .layer(let op, let index):
            guard let id = layer(index) else { return nil }
            switch op {
            case .momentary: return make("momentary layer", id)
            case .toggle: return make("toggle layer", id)
            case .to: return make("to layer", id)
            case .oneShot: return make("sticky layer", id)
            default: return nil
            }
        case .layerTap(let index, let key):
            guard let id = layer(index), let value = usage(key) else { return nil }
            return make("layer-tap", id, value)
        case .modTap(let mods, let key):
            guard let hold = modUsage(mods), let value = usage(key) else { return nil }
            return make("mod-tap", hold, value)
        case .oneShotMod(let mods):
            return modUsage(mods).flatMap { make("sticky key", $0) }
        default:
            return nil
        }
    }

    static func keycode(for binding: StudioBinding, board: StudioBoard) -> Keycode? {
        guard let behavior = board.behavior(binding.behavior) else { return nil }
        func index(_ id: UInt32) -> UInt8? { board.keymap.layers.firstIndex { $0.id == id }.map { UInt8(truncatingIfNeeded: $0) } }
        switch behavior.name.lowercased() {
        case "transparent": return .transparent
        case "none": return .no
        case "bootloader": return .named("QK_BOOT")
        case "reset": return .named("QK_RBT")
        case "key press":
            guard let name = keyName(binding.param1) else { return nil }
            let mods = HIDUsage.mods(binding.param1)
            return mods.isEmpty ? .named(name) : .modified(mods, key: name)
        case "momentary layer": return index(binding.param1).map { .layer(.momentary, $0) }
        case "toggle layer": return index(binding.param1).map { .layer(.toggle, $0) }
        case "to layer": return index(binding.param1).map { .layer(.to, $0) }
        case "sticky layer": return index(binding.param1).map { .layer(.oneShot, $0) }
        case "layer-tap":
            guard let layer = index(binding.param1), let key = keyName(binding.param2) else { return nil }
            return .layerTap(layer: layer, key: key)
        case "mod-tap":
            guard let mods = mods(binding.param1), let key = keyName(binding.param2) else { return nil }
            return .modTap(mods, key: key)
        case "sticky key":
            return mods(binding.param1).map { .oneShotMod($0) }
        default:
            return nil
        }
    }

    static func text(for binding: StudioBinding, board: StudioBoard) -> String {
        keycode(for: binding, board: board)?.name ?? "\(tokenPrefix)\(binding.behavior):\(binding.param1):\(binding.param2)"
    }

    static func parse(_ text: String, board: StudioBoard) -> StudioBinding? {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.hasPrefix(tokenPrefix) {
            let parts = trimmed.dropFirst(tokenPrefix.count).split(separator: ":")
            guard parts.count == 3, let behavior = Int32(parts[0]), let param1 = UInt32(parts[1]), let param2 = UInt32(parts[2]),
                  board.behavior(behavior) != nil else { return nil }
            return StudioBinding(behavior: behavior, param1: param1, param2: param2)
        }
        return Qmk.parseExpression(trimmed, version: version).flatMap { binding(for: $0, board: board) }
    }
}

enum StudioPickerCategory: String, CaseIterable, Identifiable {
    case basic = "Basic"
    case layers = "Layers"
    case media = "Media"
    case board = "Keyboard"

    var id: String { rawValue }
}

struct StudioPickerItem: Identifiable, Hashable {
    let binding: StudioBinding
    let title: String
    let detail: String
    let text: String
    var id: String { text }
}

struct StudioKeycodePicker: View {
    @AppStorage(KeyLegend.layerStyleKey) private var layerStyle = "qmk"
    let session: StudioSession
    let host: HostLayout
    @State private var category: StudioPickerCategory = .basic
    @State private var search = ""
    @State private var expression = ""

    private func item(_ binding: StudioBinding, _ board: StudioBoard) -> StudioPickerItem {
        let legend = StudioLegend.of(binding, session: session, host: host)
        let title = [legend.top, legend.bottom].filter { !$0.isEmpty }.joined(separator: " ")
        return StudioPickerItem(binding: binding, title: title.isEmpty ? (board.behavior(binding.behavior)?.name ?? "") : title,
                                detail: StudioLegend.describe(binding, session: session, host: host),
                                text: StudioKeycodes.text(for: binding, board: board))
    }

    private func items(_ category: StudioPickerCategory) -> [StudioPickerItem] {
        guard let board = session.board else { return [] }
        var seen = Set<StudioBinding>()
        func collect(_ bindings: [StudioBinding?]) -> [StudioPickerItem] {
            bindings.compactMap { $0 }.filter { seen.insert($0).inserted }.map { item($0, board) }
        }
        switch category {
        case .basic:
            let groups: Set<String> = ["internal", "basic", "modifiers"]
            return collect(Qmk.keycodes.filter { groups.contains($0.group) && $0.exists(in: StudioKeycodes.version) }
                .map { StudioKeycodes.binding(for: .named($0.name), board: board) })
        case .layers:
            let ops: [LayerOp] = [.momentary, .toggle, .to, .oneShot]
            return collect(ops.flatMap { op in board.keymap.layers.indices.map {
                StudioKeycodes.binding(for: .layer(op, UInt8(truncatingIfNeeded: $0)), board: board)
            } })
        case .media:
            let groups: Set<String> = ["media", "system", "audio"]
            return collect(Qmk.keycodes.filter { groups.contains($0.group) && $0.exists(in: StudioKeycodes.version) }
                .map { StudioKeycodes.binding(for: .named($0.name), board: board) })
        case .board:
            return collect(board.behaviors.flatMap { behavior -> [StudioBinding?] in
                StudioKeycodes.mapped.contains(behavior.name.lowercased()) ? [] : enumerate(behavior, board)
            })
        }
    }

    private func values(_ options: [StudioParameter], _ board: StudioBoard) -> [UInt32]? {
        var result: [UInt32] = []
        for option in options {
            switch option.kind {
            case .none: result.append(0)
            case .constant(let value): result.append(value)
            case .layer: result += board.layerIDs
            case .range(let low, let high):
                guard Int(high) - Int(low) < 32 else { return nil }
                result += (low...high).map { UInt32(bitPattern: $0) }
            case .hidUsage: return nil
            }
        }
        return result.isEmpty ? [0] : result
    }

    private func enumerate(_ behavior: StudioBehavior, _ board: StudioBoard) -> [StudioBinding?] {
        let id = Int32(behavior.id)
        guard let firsts = values(behavior.param1Options, board) else {
            return [StudioBinding(behavior: id, param1: StudioSession.defaultValue(behavior.param1Options, board),
                                  param2: StudioSession.defaultValue(behavior.param2Options(param1: 0, layerIDs: board.layerIDs), board))]
        }
        var result: [StudioBinding?] = []
        for first in firsts {
            let options = behavior.param2Options(param1: first, layerIDs: board.layerIDs)
            guard let seconds = values(options, board) else {
                result.append(StudioBinding(behavior: id, param1: first, param2: StudioSession.defaultValue(options, board)))
                continue
            }
            result += seconds.map { StudioBinding(behavior: id, param1: first, param2: $0) }
        }
        return Array(result.prefix(64))
    }

    private var visibleItems: [StudioPickerItem] {
        let query = search.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { return items(category) }
        var seen = Set<String>()
        return StudioPickerCategory.allCases.flatMap(items).filter {
            ($0.title.localizedCaseInsensitiveContains(query) || $0.detail.localizedCaseInsensitiveContains(query)) && seen.insert($0.id).inserted
        }
    }

    private var availableCategories: [StudioPickerCategory] {
        StudioPickerCategory.allCases.filter { !items($0).isEmpty }
    }

    var body: some View {
        let _ = layerStyle
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                TextField("Enter Keycode", text: $expression)
                    .textFieldStyle(.roundedBorder)
                    .onSubmit(applyExpression)
                Button("Set", action: applyExpression)
                    .disabled(parsedExpression == nil || session.selectedKey == nil)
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
                            session.pick(item.binding)
                        } label: {
                            Text(item.title)
                                .font(.callout)
                                .lineLimit(2)
                                .minimumScaleFactor(0.6)
                                .frame(maxWidth: .infinity, minHeight: 44)
                        }
                        .buttonStyle(.bordered)
                        .disabled(session.selectedKey == nil)
                        .help(item.detail)
                        .draggable(item.text)
                        .accessibilityLabel(item.detail)
                    }
                }
            }
        }
    }

    private var parsedExpression: StudioBinding? {
        guard let board = session.board else { return nil }
        return StudioKeycodes.parse(expression, board: board)
    }

    private func applyExpression() {
        guard let binding = parsedExpression else { return }
        session.pick(binding)
        expression = ""
    }
}

struct StudioInspector: View {
    @Bindable var session: StudioSession
    let host: HostLayout

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            selectionSummary
            StudioKeycodePicker(session: session, host: host)
        }
        .padding()
        .frame(minWidth: 280)
    }

    @ViewBuilder
    private var selectionSummary: some View {
        if let position = session.selectedKey, let binding = session.binding(at: position), let board = session.board {
            VStack(alignment: .leading, spacing: 6) {
                Text(session.keyName(position)).font(.headline)
                Text(description(binding, board))
                    .font(.body.monospaced())
                    .textSelection(.enabled)
                if let behavior = board.behavior(binding.behavior), StudioKeycodes.keycode(for: binding, board: board) == nil, behavior.takesParameters {
                    StudioParameterFields(session: session, host: host, board: board, behavior: behavior, binding: binding, position: position)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 4) {
                Text("No Key Selected").font(.headline)
            }
        }
    }

    private func description(_ binding: StudioBinding, _ board: StudioBoard) -> String {
        StudioLegend.describe(binding, session: session, host: host)
    }
}

struct StudioParameterFields: View {
    let session: StudioSession
    let host: HostLayout
    let board: StudioBoard
    let behavior: StudioBehavior
    let binding: StudioBinding
    let position: Int

    var body: some View {
        let first = behavior.param1Options
        let second = behavior.param2Options(param1: binding.param1, layerIDs: board.layerIDs)
        Form {
            if first.contains(where: { $0.kind != .none }) {
                field(1, first, binding.param1)
            }
            if second.contains(where: { $0.kind != .none }) {
                field(2, second, binding.param2)
            }
        }
        .formStyle(.columns)
    }

    @ViewBuilder
    private func field(_ number: Int, _ options: [StudioParameter], _ value: UInt32) -> some View {
        let title = StudioLegend.title(options)
        if options.contains(where: { $0.kind.isUsage }) {
            let isActive = session.editingParameter == number
            let legend = StudioLegend.usageLegend(value, host: host)
            LabeledContent(title) {
                Button {
                    session.editingParameter = isActive ? nil : number
                } label: {
                    Text([legend.caption, legend.top].filter { !$0.isEmpty }.joined(separator: " "))
                        .frame(minWidth: 140, alignment: .leading)
                }
                .buttonStyle(.bordered)
                .tint(isActive ? .accentColor : nil)
                .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color.accentColor, lineWidth: isActive ? 2 : 0))
                .help("Chooses this field as the target of the keycode picker")
                .accessibilityAddTraits(isActive ? .isSelected : [])
            }
        } else if options.contains(where: { $0.kind == .layer }) {
            Picker(title, selection: Binding(get: { value }, set: { set(number, $0) })) {
                if !board.layerIDs.contains(value) { Text("Unknown").tag(value) }
                ForEach(board.keymap.layers.indices, id: \.self) { index in
                    Text(session.layerName(index)).tag(board.keymap.layers[index].id)
                }
            }
        } else if let range = options.first(where: { if case .range = $0.kind { return true } else { return false } }),
                  case .range(let low, let high) = range.kind {
            let signed = Binding<Int>(get: { Int(Int32(bitPattern: value)) }, set: { set(number, UInt32(bitPattern: Int32(clamping: $0))) })
            Stepper(value: signed, in: Int(low)...Int(high)) {
                LabeledContent(title, value: "\(signed.wrappedValue)")
            }
        } else {
            let constants = options.compactMap { option -> (String, UInt32)? in
                if case .constant(let constant) = option.kind { return (option.name.isEmpty ? String(constant) : option.name, constant) }
                return nil
            }
            Picker(title, selection: Binding(get: { value }, set: { set(number, $0) })) {
                if !constants.contains(where: { $0.1 == value }) { Text("Unknown").tag(value) }
                ForEach(constants, id: \.1) { Text($0.0).tag($0.1) }
            }
        }
    }

    private func set(_ number: Int, _ value: UInt32) {
        session.setParameter(number, value, at: position)
    }
}
