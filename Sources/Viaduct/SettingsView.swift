import SwiftUI
import ViaductCore

struct SettingsView: View {
    var body: some View {
        TabView {
            DisplayPane()
                .tabItem { Label("Display", systemImage: "keyboard") }
            DefinitionsPane()
                .tabItem { Label("Definitions", systemImage: "doc.text") }
        }
        .frame(width: 560, height: 380)
    }
}

struct DefinitionsPane: View {
    @Environment(AppModel.self) private var app
    @State private var selection: UInt32?
    @State private var importing = false
    @State private var message: String?

    private var entries: [LibraryEntry] {
        _ = app.libraryRevision
        return app.library?.entries ?? []
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = app.libraryError {
                Text(error).foregroundStyle(.secondary)
            }
            Table(entries, selection: $selection) {
                TableColumn("Name", value: \.name)
                TableColumn("ID") { entry in
                    Text(hex(entry.vendorId) + ":" + hex(entry.productId)).monospacedDigit()
                }
                .width(90)
                TableColumn("Imported") { entry in Text(String(entry.added.prefix(10))) }
                    .width(90)
            }
            HStack {
                Button("Import…") { importing = true }
                Button("Restore Previous Version") { act { try app.restoreDefinition($0) } }
                    .disabled(selectedEntry?.previousRevision ?? 0 == 0)
                Button("Remove") { act { try app.removeDefinition($0) } }
                    .disabled(selection == nil)
                Spacer()
            }
            Text(bundleSummary).font(.callout).foregroundStyle(.secondary)
            if let message { Text(message).font(.callout) }
        }
        .padding()
        .fileImporter(isPresented: $importing, allowedContentTypes: [.json], allowsMultipleSelection: true) { result in
            if case .success(let urls) = result { message = app.importDefinitions(urls).joined(separator: " ") }
        }
    }

    private var selectedEntry: LibraryEntry? {
        entries.first { $0.id == selection }
    }

    private var bundleSummary: String {
        guard app.bundlesLoaded else { return "Loading bundled definitions." }
        var parts: [String] = []
        if let manifest = app.sources.official?.manifest {
            parts.append("VIA definitions: \(manifest.v2 + manifest.v3), commit \(manifest.commit.prefix(7))")
        } else {
            parts.append("VIA definitions: Not installed")
        }
        if let manifest = app.sources.community?.manifest {
            parts.append("Community definitions: \(manifest.definitions), release \(manifest.release)")
        } else {
            parts.append("Community definitions: Not installed")
        }
        return parts.joined(separator: "; ") + "."
    }

    private func hex(_ value: UInt16) -> String {
        let digits = String(value, radix: 16, uppercase: true)
        return String(repeating: "0", count: max(0, 4 - digits.count)) + digits
    }

    private func act(_ action: (UInt32) throws -> Void) {
        guard let selection else { return }
        do {
            try action(selection)
            message = nil
        } catch {
            message = "\(error)"
        }
    }
}


struct DisplayPane: View {
    @AppStorage(KeyLegend.layerStyleKey) private var layerStyle = "qmk"

    var body: some View {
        Form {
            Picker("Layer Keys", selection: $layerStyle) {
                Text("QMK Keycode").tag("qmk")
                Text("Text").tag("text")
            }
            .pickerStyle(.radioGroup)
        }
        .padding()
    }
}
