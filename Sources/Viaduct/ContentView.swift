import SwiftUI
import UniformTypeIdentifiers
import ViaductCore

struct ContentView: View {
    @Environment(AppModel.self) private var app

    var body: some View {
        @Bindable var app = app
        NavigationSplitView {
            List(selection: $app.selection) {
                ForEach(app.devices) { device in
                    if let session = app.sessions[device.id] {
                        Section {
                            if session.sections.isEmpty {
                                Label("Keymap", systemImage: "keyboard")
                                    .tag(SidebarItem(device: device.id, section: .keymap))
                            }
                            ForEach(session.sections, id: \.0) { section, title, symbol in
                                Label(title, systemImage: symbol)
                                    .tag(SidebarItem(device: device.id, section: section))
                            }
                        } header: {
                            ConnectionLabel.title(session.title, bluetooth: session.isBluetooth)
                        }
                    }
                }
                ForEach(app.visibleStudioSessions) { session in
                    Section {
                        Label("Keymap", systemImage: "keyboard")
                            .tag(SidebarItem(device: session.id, section: .keymap))
                    } header: {
                        ConnectionLabel.title(session.title, bluetooth: session.isBluetooth)
                    }
                }
            }
            .navigationSplitViewColumnWidth(min: 180, ideal: 220)
            .onChange(of: app.visibleStudioSessions.map(\.id)) { app.ensureSelection() }
        } detail: {
            if let session = app.selectedSession {
                BoardDetailView(session: session, section: app.selection?.section ?? .keymap)
                    .id(session.id)
            } else if let session = app.selectedStudioSession {
                StudioDetailView(session: session)
                    .id(session.id)
            } else {
                ContentUnavailableView {
                    Label("No Keyboard Connected", systemImage: "keyboard")
                } description: {
                    Text("Connect a keyboard that runs VIA, Vial or ZMK Studio firmware.")
                }
            }
        }
    }
}

enum ConnectionLabel {
    static var assets: Bundle {
        #if SWIFT_PACKAGE
        Bundle.module
        #else
        Bundle.main
        #endif
    }

    static func title(_ title: String, bluetooth: Bool) -> Text {
        guard bluetooth else { return Text(title) }
        let icon = Image("lucide.bluetooth-connected", bundle: assets, label: Text("Bluetooth"))
        return Text("\(title) \(icon)")
    }
}

struct DeviceRow: View {
    let session: BoardSession

    var body: some View {
        Label {
            VStack(alignment: .leading) {
                Text(session.title)
                Text(session.subtitle).font(.caption).foregroundStyle(.secondary)
            }
        } icon: {
            Image(systemName: "keyboard")
        }
    }
}

struct BoardDetailView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.undoManager) private var undoManager
    @Bindable var session: BoardSession
    let section: BoardSection
    @State private var showLayout = false
    @State private var importing = false
    @State private var inspectorVisible = true

    var body: some View {
        content
            .navigationTitle(session.title)
            .navigationSubtitle(sectionTitle)
            .toolbar { toolbar }
            .inspector(isPresented: inspectorShown) {
                if case .ready = session.state, usesKeycodes {
                    InspectorView(session: session, host: app.host)
                        .inspectorColumnWidth(min: 280, ideal: 320, max: 420)
                } else {
                    Color.clear.inspectorColumnWidth(min: 280, ideal: 320, max: 420)
                }
            }
            .onChange(of: session.selectedKey) { if session.selectedKey != nil { inspectorVisible = true } }
            .onChange(of: session.keySelections) { inspectorVisible = true }
            .focusedSceneValue(\.session, session)
            .focusedSceneValue(\.undoManagerValue, undoManager)
            .sheet(item: $session.pendingApply) { pending in
                ApplyLayoutSheet(session: session, pending: pending)
            }
            .sheet(isPresented: unlocking) {
                UnlockSheet(session: session)
            }
            .fileImporter(isPresented: $importing, allowedContentTypes: [.json], allowsMultipleSelection: true) { result in
                if case .success(let urls) = result { session.status = app.importDefinitions(urls).joined(separator: " ") }
            }
    }

    private var inspectorShown: Binding<Bool> {
        Binding(get: {
            guard usesKeycodes else { return false }
            return section == .keymap ? inspectorVisible : session.features.editingField != nil
        }, set: { visible in
            if section == .keymap {
                inspectorVisible = visible
            } else if !visible {
                session.features.editingField = nil
            }
        })
    }

    private var usesKeycodes: Bool {
        if section.usesKeycodes { return true }
        guard case .menu(let index) = section, let menu = session.keyboard?.definition.customMenus[safe: index] else { return false }
        return menu.submenus.contains { $0.controls.contains { $0.kind == .keycode } }
    }

    private var sectionTitle: String {
        guard section != .keymap, let title = session.sections.first(where: { $0.0 == section })?.1 else { return session.subtitle }
        return title
    }

    private var unlocking: Binding<Bool> {
        Binding(get: { session.unlockCountdown != nil }, set: { if !$0 { session.unlockCountdown = nil } })
    }

    @ViewBuilder
    private var content: some View {
        switch session.state {
        case .loading:
            ProgressView().controlSize(.large).frame(maxWidth: .infinity, maxHeight: .infinity)
        case .failed(let message):
            ContentUnavailableView {
                Label("Keyboard Not Loaded", systemImage: "exclamationmark.triangle")
            } description: {
                Text(message)
            } actions: {
                Button("Try Again") { session.start() }
            }
        case .needsDefinition:
            DefinitionChooser(session: session, importing: $importing)
        case .ready:
            VStack(spacing: 0) {
                if let status = session.status {
                    StatusBanner(text: status) { session.status = nil }
                }
                if let message = session.features.message {
                    StatusBanner(text: message) { session.features.message = nil }
                }
                FeatureView(session: session, section: section, host: app.host)
            }
            .onChange(of: section, initial: true) {
                session.features.editingField = nil
                if section != .keymap { session.selectedKey = nil }
            }
        }
    }

    @ToolbarContentBuilder
    private var toolbar: some ToolbarContent {
        if case .ready = session.state, section == .keymap {
            ToolbarItem(placement: .principal) {
                LayerPicker(session: session)
            }
            ToolbarItemGroup(placement: .primaryAction) {
                if session.busy > 0 {
                    ProgressView().controlSize(.small)
                }
                if session.isLocked {
                    Button("Unlock", systemImage: "lock") { session.unlock() }
                        .help("Unlocks the keyboard so it accepts protected keycodes and macros")
                }
                if !session.layoutGroups.isEmpty {
                    Button("Layout", systemImage: "square.grid.3x2") { showLayout.toggle() }
                        .help("Chooses the keyboard's physical layout options")
                        .popover(isPresented: $showLayout, arrowEdge: .bottom) {
                            LayoutOptionsView(session: session).padding().frame(minWidth: 260)
                        }
                }
            }
        }
    }
}

struct LayerPicker: View {
    @Bindable var session: BoardSession

    var body: some View {
        if session.layerCount <= 6 {
            Picker("Layer", selection: $session.layer) {
                ForEach(0..<session.layerCount, id: \.self) { Text("Layer \($0)").tag($0) }
            }
            .pickerStyle(.segmented)
        } else {
            Picker("Layer", selection: $session.layer) {
                ForEach(0..<session.layerCount, id: \.self) { Text("Layer \($0)").tag($0) }
            }
        }
    }
}

struct StatusBanner: View {
    let text: String
    let dismiss: () -> Void

    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Image(systemName: "info.circle")
            Text(text).frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
            Button("Dismiss", systemImage: "xmark", action: dismiss)
                .labelStyle(.iconOnly)
                .buttonStyle(.borderless)
                .help("Hides this message")
        }
        .padding(10)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
        .padding([.horizontal, .top])
    }
}

struct LayoutOptionsView: View {
    let session: BoardSession

    var body: some View {
        Form {
            ForEach(Array(session.layoutGroups.enumerated()), id: \.offset) { index, group in
                let selection = Binding<UInt8>(
                    get: { session.keyboard?.layoutSelection[safe: index] ?? 0 },
                    set: { session.setLayoutOption(group: index, choice: $0) }
                )
                if group.options.isEmpty {
                    Toggle(group.name, isOn: Binding(get: { selection.wrappedValue == 1 },
                                                     set: { selection.wrappedValue = $0 ? 1 : 0 }))
                } else {
                    Picker(group.name, selection: selection) {
                        ForEach(Array(group.options.enumerated()), id: \.offset) { choice, name in
                            Text(name).tag(UInt8(choice))
                        }
                    }
                }
            }
        }
    }
}

struct DefinitionChooser: View {
    @Environment(AppModel.self) private var app
    let session: BoardSession
    @Binding var importing: Bool

    var body: some View {
        let candidates = session.load?.candidates ?? []
        if candidates.isEmpty {
            ContentUnavailableView {
                Label("Keyboard Definition Needed", systemImage: "doc.questionmark")
            } description: {
                Text(app.bundlesLoaded
                     ? "This VIA keyboard needs a definition file from its manufacturer. Import the file to continue."
                     : "Looking for this keyboard in bundled definitions…")
            } actions: {
                Button("Import Definition…") { importing = true }
            }
        } else {
            VStack(alignment: .leading, spacing: 12) {
                Text("Choose a Definition").font(.title2)
                Text("More than one definition matches this keyboard. Choose the correct definition.")
                    .foregroundStyle(.secondary)
                List(Array(candidates.enumerated()), id: \.offset) { _, candidate in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(candidate.definition.name.isEmpty ? candidate.file : candidate.definition.name)
                            Text([candidate.origin, candidate.version, candidate.status].filter { !$0.isEmpty }.joined(separator: " · "))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("Use") { session.start(chosen: candidate.ref) }
                    }
                }
                HStack {
                    Spacer()
                    Button("Import Definition…") { importing = true }
                }
            }
            .padding()
        }
    }
}

struct UnlockSheet: View {
    let session: BoardSession

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Unlock Keyboard").font(.title2)
            Text("Hold down the keys below until the bar fills. Macros and protected keycodes can’t be changed while the keyboard is locked.")
            if let keys = session.load?.lock?.unlockKeys, !keys.isEmpty {
                Text(keys.map { session.keyName(row: $0.row, column: $0.column) }.joined(separator: ", "))
                    .foregroundStyle(.secondary)
            }
            let steps = Double(Vial.unlockSteps)
            ProgressView(value: steps - Double(session.unlockCountdown ?? Vial.unlockSteps), total: steps)
            HStack {
                Spacer()
                Button("Close", role: .cancel) { session.unlockCountdown = nil }
                    .keyboardShortcut(.cancelAction)
            }
        }
        .padding(20)
        .frame(width: 380)
    }
}

struct ApplyLayoutSheet: View {
    let session: BoardSession
    let pending: PendingApply
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let changes = pending.changes
        VStack(alignment: .leading, spacing: 12) {
            Text("Apply \(pending.fileName)").font(.title2)
            if changes.isEmpty {
                Text("The keyboard already matches this file.")
            } else {
                Text(summary(changes))
                if changes.needsUnlock(pending.file) && session.isLocked {
                    Text("Unlock the keyboard to apply all changes.")
                        .foregroundStyle(.secondary)
                }
            }
            if !changes.leftOut.isEmpty {
                Text("Not Applied").font(.headline)
                ForEach(changes.leftOut, id: \.self) { Text($0).foregroundStyle(.secondary) }
            }
            HStack {
                Spacer()
                Button("Cancel", role: .cancel) { session.pendingApply = nil }
                    .keyboardShortcut(.cancelAction)
                Button("Apply") { session.apply(pending) }
                    .keyboardShortcut(.defaultAction)
                    .disabled(changes.isEmpty)
            }
        }
        .padding(20)
        .frame(width: 440)
    }

    private func summary(_ changes: LayoutChanges) -> String {
        var parts: [String] = []
        func add(_ count: Int, _ one: String, _ many: String) { if count > 0 { parts.append("\(count) \(count == 1 ? one : many)") } }
        add(changes.keys.count, "key", "keys")
        add(changes.knobs.count, "encoder behavior", "encoder behaviors")
        if changes.layoutOptions != nil { parts.append("layout options") }
        if !changes.macros.isEmpty { add(changes.macros.count, "macro", "macros") }
        add(changes.tapDances.count, "tap dance", "tap dances")
        add(changes.combos.count, "combo", "combos")
        add(changes.keyOverrides.count, "key override", "key overrides")
        add(changes.altRepeatKeys.count, "alt repeat key", "alt repeat keys")
        add(changes.qmkSettings.count, "QMK setting", "QMK settings")
        return "Applying this file changes " + parts.joined(separator: ", ") + "."
    }
}

extension Array {
    subscript(safe index: Int) -> Element? {
        get { indices.contains(index) ? self[index] : nil }
        set {
            guard indices.contains(index), let newValue else { return }
            self[index] = newValue
        }
    }
}
