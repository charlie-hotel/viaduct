import AppKit
import SwiftUI
import ViaductCore

@MainActor
enum StudioLegend {
    static let version = Qmk.KeycodeVersion.v0_0_7

    static func parameter(_ value: UInt32, in options: [StudioParameter], layerIDs: [UInt32]) -> StudioParameter? {
        options.first { $0.accepts(value, layerIDs: layerIDs) } ?? options.first
    }

    static func keycode(forUsage value: UInt32) -> Keycode? {
        guard HIDUsage.page(value) == HIDUsage.keyboardPage else { return nil }
        let base = Qmk.decode(UInt16(truncatingIfNeeded: HIDUsage.id(value)), version: version)
        let mods = HIDUsage.mods(value)
        guard !mods.isEmpty, case .named(let name) = base else { return base }
        return .modified(mods, key: name)
    }

    static func usageLegend(_ value: UInt32, host: HostLayout) -> KeyLegend {
        if let keycode = keycode(forUsage: value) {
            return KeyLegend.of(keycode, host: host, definition: nil, version: version)
        }
        if HIDUsage.page(value) == HIDUsage.consumerPage {
            let id = HIDUsage.id(value)
            return KeyLegend(top: HIDUsage.consumerName(id) ?? String(format: "C %03X", id), tone: .special)
        }
        return KeyLegend(top: String(format: "%08X", value), tone: .faint)
    }

    static func text(_ value: UInt32, _ parameter: StudioParameter?, session: StudioSession, host: HostLayout) -> String {
        guard let parameter else { return value == 0 ? "" : String(value) }
        switch parameter.kind {
        case .none: return ""
        case .constant: return parameter.name
        case .range: return String(Int32(bitPattern: value))
        case .layer: return session.layerName(id: value)
        case .hidUsage:
            let legend = usageLegend(value, host: host)
            return [legend.caption, legend.top].filter { !$0.isEmpty }.joined(separator: " ")
        }
    }

    static func of(_ binding: StudioBinding, session: StudioSession, host: HostLayout) -> KeyLegend {
        guard let board = session.board, let behavior = board.behavior(binding.behavior) else {
            return KeyLegend(top: binding.behavior < 0 ? "" : "?", tone: .faint)
        }
        if let keycode = StudioKeycodes.keycode(for: binding, board: board) {
            return KeyLegend.of(keycode, host: host, definition: nil, version: version)
        }
        let ids = board.layerIDs
        let first = parameter(binding.param1, in: behavior.param1Options, layerIDs: ids)
        let second = parameter(binding.param2, in: behavior.param2Options(param1: binding.param1, layerIDs: ids), layerIDs: ids)
        let lower = behavior.name.lowercased()
        if !behavior.takesParameters {
            if lower == "transparent" { return KeyLegend.of(.transparent, host: host, definition: nil, version: version) }
            if lower == "none" { return KeyLegend(tone: .faint) }
            return KeyLegend(top: behavior.name, tone: .special)
        }
        if first?.kind.isUsage == true, second == nil || second?.kind == StudioParameter.Kind.none {
            var legend = usageLegend(binding.param1, host: host)
            if lower != "key press" {
                legend.caption = [legend.caption, behavior.name].filter { !$0.isEmpty }.joined(separator: " ")
                legend.tone = .special
            }
            return legend
        }
        let parts = [text(binding.param1, first, session: session, host: host), text(binding.param2, second, session: session, host: host)]
            .filter { !$0.isEmpty }
        if first?.kind == .layer, let usage = second, usage.kind.isUsage {
            let key = usageLegend(binding.param2, host: host)
            return KeyLegend(top: key.top, caption: "hold \(session.layerName(id: binding.param1))", tone: .special)
        }
        if let mods = first, mods.kind.isUsage, let key = second, key.kind.isUsage {
            let legend = usageLegend(binding.param2, host: host)
            let hold = usageLegend(binding.param1, host: host)
            return KeyLegend(top: legend.top, caption: "hold \(hold.top)", tone: .special)
        }
        return KeyLegend(top: parts.first ?? behavior.name, bottom: parts.count > 1 ? parts[1] : "",
                         caption: behavior.name, tone: .special)
    }

    static func title(_ options: [StudioParameter]) -> String {
        if options.count == 1, !options[0].name.isEmpty { return options[0].name }
        if options.contains(where: { $0.kind.isUsage }) { return "Key" }
        if options.contains(where: { $0.kind == .layer }) { return "Layer" }
        if options.contains(where: { if case .range = $0.kind { return true } else { return false } }) { return "Value" }
        return "Option"
    }

    static func describe(_ binding: StudioBinding, session: StudioSession, host: HostLayout) -> String {
        guard let board = session.board, let behavior = board.behavior(binding.behavior) else { return "Unknown behavior" }
        if let keycode = StudioKeycodes.keycode(for: binding, board: board) {
            return KeyLegend.describe(keycode, version: version)
        }
        let ids = board.layerIDs
        let first = parameter(binding.param1, in: behavior.param1Options, layerIDs: ids)
        let second = parameter(binding.param2, in: behavior.param2Options(param1: binding.param1, layerIDs: ids), layerIDs: ids)
        let parts = [text(binding.param1, first, session: session, host: host), text(binding.param2, second, session: session, host: host)]
            .filter { !$0.isEmpty }
        return parts.isEmpty ? behavior.name : behavior.name + ": " + parts.joined(separator: ", ")
    }
}

extension StudioParameter.Kind {
    var isUsage: Bool {
        if case .hidUsage = self { return true }
        return false
    }
}

struct StudioDetailView: View {
    @Environment(AppModel.self) private var app
    @Bindable var session: StudioSession
    @State private var inspectorVisible = true
    @State private var renaming = false
    @State private var newName = ""
    @State private var confirmingReset = false

    var body: some View {
        content
            .navigationTitle(session.title)
            .navigationSubtitle(session.subtitle)
            .toolbar { toolbar }
            .inspector(isPresented: inspectorShown) {
                StudioInspector(session: session, host: app.host)
                    .inspectorColumnWidth(min: 280, ideal: 320, max: 420)
            }
            .onChange(of: session.keySelections) { inspectorVisible = true }
            .alert("Rename Layer", isPresented: $renaming) {
                TextField("Name", text: $newName)
                Button("Rename") { session.renameLayer(newName) }
                Button("Cancel", role: .cancel) {}
            }
            .confirmationDialog("Restore the stock settings of \(session.title)?", isPresented: $confirmingReset) {
                Button("Restore Stock Settings", role: .destructive) { session.resetSettings() }
            } message: {
                Text("All changes made in ZMK Studio will be removed, and the keymap will return to the firmware default. This can’t be undone.")
            }
    }

    private var inspectorShown: Binding<Bool> {
        Binding(get: { session.state == .ready && inspectorVisible }, set: { inspectorVisible = $0 })
    }

    @ViewBuilder
    private var content: some View {
        switch session.state {
        case .connecting, .loading, .notStudio:
            ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .locked:
            ContentUnavailableView {
                Label("Keyboard Locked", systemImage: "lock")
            } description: {
                Text("Press the key assigned to Studio Unlock on the keyboard to allow changes.")
            }
        case .failed(let message):
            ContentUnavailableView {
                Label("Keyboard Not Loaded", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { session.start() }
            }
        case .ready:
            VStack(spacing: 0) {
                if let status = session.status {
                    StatusBanner(text: status) { session.status = nil }
                }
                StudioCanvas(session: session, host: app.host)
                    .padding()
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if session.state == .ready, let board = session.board {
            ToolbarItem(placement: .principal) {
                if board.keymap.layers.count <= 6 {
                    Picker("Layer", selection: $session.layerIndex) {
                        ForEach(board.keymap.layers.indices, id: \.self) { Text(session.layerName($0)).tag($0) }
                    }
                    .pickerStyle(.segmented)
                } else {
                    Picker("Layer", selection: $session.layerIndex) {
                        ForEach(board.keymap.layers.indices, id: \.self) { Text(session.layerName($0)).tag($0) }
                    }
                }
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if session.busy > 0 {
                    ProgressView().controlSize(.small)
                }
                Menu("Layers", systemImage: "square.3.layers.3d") {
                    Button("Add Layer") { session.addLayer() }
                        .disabled(!session.canAddLayer)
                    Button("Rename Layer…") {
                        newName = session.layer?.name ?? ""
                        renaming = true
                    }
                    Button("Move Layer Left") { session.moveLayer(by: -1) }
                        .disabled(session.layerIndex == 0)
                    Button("Move Layer Right") { session.moveLayer(by: 1) }
                        .disabled(session.layerIndex + 1 >= board.keymap.layers.count)
                    Divider()
                    Button("Remove Layer", role: .destructive) { session.removeLayer() }
                        .disabled(board.keymap.layers.count <= 1)
                }
                .help("Adds, renames, moves or removes layers")
                if board.layouts.count > 1 {
                    Menu("Layout", systemImage: "square.grid.3x2") {
                        Picker("Layout", selection: Binding(get: { board.activeLayout }, set: { session.setLayout($0) })) {
                            ForEach(board.layouts.indices, id: \.self) { Text(board.layouts[$0].name).tag($0) }
                        }
                        .pickerStyle(.inline)
                    }
                    .help("Chooses the keyboard’s physical layout")
                }
                Menu("More", systemImage: "ellipsis") {
                    Button("Lock Keyboard") { session.lock() }
                    Button("Reload") { session.start() }
                    Divider()
                    Button("Restore Stock Settings…", role: .destructive) { confirmingReset = true }
                }
                .help("More keyboard actions")
                Button("Discard Changes") { session.discard() }
                    .disabled(!board.unsavedChanges)
                    .help("Revert to last saved keymap")
                Button("Save") { session.save() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!board.unsavedChanges)
            }
        }
    }
}

struct StudioCanvas: View {
    @AppStorage(KeyLegend.layerStyleKey) private var layerStyle = "qmk"
    @Bindable var session: StudioSession
    let host: HostLayout
    @FocusState private var focused: Bool

    var body: some View {
        let _ = layerStyle
        let geometries = session.keys.map(KeyGeometry.init)
        let extent = KeyGeometry.extent(geometries)
        GeometryReader { proxy in
            let unit = max(24, min(72, min((proxy.size.width - 48) / max(extent.width, 1),
                                           (proxy.size.height - 48) / max(extent.height, 1))))
            ZStack(alignment: .topLeading) {
                ForEach(Array(geometries.enumerated()), id: \.offset) { index, geometry in
                    key(index: index, geometry: geometry, unit: unit)
                        .rotationEffect(.degrees(geometry.key.rotation), anchor: geometry.anchor)
                        .offset(x: (geometry.bounds.minX - extent.minX) * unit, y: (geometry.bounds.minY - extent.minY) * unit)
                }
            }
            .frame(width: extent.width * unit, height: extent.height * unit, alignment: .topLeading)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { move(dx: -1, dy: 0) }
        .onKeyPress(.rightArrow) { move(dx: 1, dy: 0) }
        .onKeyPress(.upArrow) { move(dx: 0, dy: -1) }
        .onKeyPress(.downArrow) { move(dx: 0, dy: 1) }
        .onKeyPress(.delete) {
            guard session.selectedKey != nil, let none = behavior(named: "none") else { return .ignored }
            session.assign(StudioBinding(behavior: Int32(none.id)))
            return .handled
        }
        .onKeyPress(.escape) {
            session.selectedKey = nil
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(session.layerName(session.layerIndex))
    }

    private func behavior(named name: String) -> StudioBehavior? {
        session.board?.behaviors.first { $0.name.lowercased() == name }
    }

    @ViewBuilder
    private func key(index: Int, geometry: KeyGeometry, unit: CGFloat) -> some View {
        let binding = session.binding(at: index)
        let legend = binding.map { StudioLegend.of($0, session: session, host: host) } ?? KeyLegend(tone: .faint)
        let selected = session.selectedKey == index
        KeycapView(geometry: geometry, unit: unit, legend: legend, isSelected: selected, isKnob: false, direction: nil)
            .onTapGesture {
                session.selectedKey = index
                session.keySelections += 1
                focused = true
            }
            .contextMenu {
                Button("Copy") {
                    if let binding, let board = session.board {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(StudioKeycodes.text(for: binding, board: board), forType: .string)
                    }
                }
                Button("Paste") {
                    if let text = NSPasteboard.general.string(forType: .string), let board = session.board,
                       let pasted = StudioKeycodes.parse(text, board: board) {
                        session.assign(pasted, at: index)
                    }
                }
                Divider()
                if let transparent = behavior(named: "transparent") {
                    Button("Set to Transparent") { session.assign(StudioBinding(behavior: Int32(transparent.id)), at: index) }
                }
                if let none = behavior(named: "none") {
                    Button("Set to None") { session.assign(StudioBinding(behavior: Int32(none.id)), at: index) }
                }
            }
            .dropDestination(for: String.self) { items, _ in
                guard let text = items.first, let board = session.board, let dropped = StudioKeycodes.parse(text, board: board) else {
                    return false
                }
                session.selectedKey = index
                session.assign(dropped, at: index)
                return true
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel("\(session.keyName(index)): " + (binding.map { StudioLegend.describe($0, session: session, host: host) } ?? "none"))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .help(binding.map { StudioLegend.describe($0, session: session, host: host) } ?? "")
    }

    private func move(dx: CGFloat, dy: CGFloat) -> KeyPress.Result {
        let all = session.keys.enumerated().map { ($0.offset, KeyGeometry($0.element).centre) }
        guard !all.isEmpty else { return .ignored }
        guard let current = session.selectedKey, let origin = all.first(where: { $0.0 == current })?.1 else {
            session.selectedKey = all.min { ($0.1.y, $0.1.x) < ($1.1.y, $1.1.x) }?.0
            return .handled
        }
        let candidates = all.filter { candidate in
            let vx = candidate.1.x - origin.x, vy = candidate.1.y - origin.y
            return vx * dx + vy * dy > 0.3
        }
        let best = candidates.min { a, b in
            func cost(_ p: CGPoint) -> CGFloat {
                let vx = p.x - origin.x, vy = p.y - origin.y
                return vx * dx + vy * dy + abs(vx * dy - vy * dx) * 3
            }
            return cost(a.1) < cost(b.1)
        }
        if let best { session.selectedKey = best.0 }
        return .handled
    }
}
