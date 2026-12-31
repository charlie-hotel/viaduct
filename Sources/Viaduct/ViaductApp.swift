import AppKit
import SwiftUI
import UniformTypeIdentifiers
import ViaductCore

extension FocusedValues {
    @Entry var session: BoardSession?
}

extension UTType {
    static let vialLayout = UTType(filenameExtension: "vil", conformingTo: .json) ?? .json
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.regular)
        NSApplication.shared.activate()
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}

@main
struct ViaductApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    @State private var app = AppModel()
    private let updates: Updates
    @State private var availability: UpdateAvailability

    init() {
        let updates = Updates()
        self.updates = updates
        _availability = State(initialValue: UpdateAvailability(updates.updater))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environment(app)
                .frame(minWidth: 1040, minHeight: 560)
        }
        .defaultSize(width: 1360, height: 780)
        .windowResizability(.contentMinSize)
        .commands {
            UpdateCommands(updater: updates.updater, availability: availability)
            SidebarCommands()
            LayoutFileCommands()
            KeyboardCommands()
        }

        Settings {
            SettingsView()
                .environment(app)
        }
    }
}

struct LayoutFileCommands: Commands {
    @FocusedValue(\.session) private var session

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Open Layout…") { openLayout() }
                .keyboardShortcut("o")
                .disabled(session?.keyboard == nil)
            Button("Save Layout…") { saveLayout() }
                .keyboardShortcut("s")
                .disabled(session?.keyboard == nil)
        }
    }

    @MainActor
    private func openLayout() {
        guard let session else { return }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.vialLayout, .json]
        panel.prompt = "Review Changes"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        session.prepareApply(url)
    }

    @MainActor
    private func saveLayout() {
        guard let session else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.vialLayout]
        panel.nameFieldStringValue = DefinitionLibrary.exportFileName(session.title).replacingOccurrences(of: ".json", with: ".vil")
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task {
            do {
                try await session.savedLayout().write(to: url)
            } catch {
                session.status = "The layout could not be saved: \(error)"
            }
        }
    }
}

struct KeyboardCommands: Commands {
    @FocusedValue(\.session) private var session
    @FocusedValue(\.undoManagerValue) private var undoManager

    var body: some Commands {
        CommandMenu("Keyboard") {
            Button("Reload") { session?.start() }
                .keyboardShortcut("r")
                .disabled(session == nil)
            Divider()
            Button("Copy Keycode") { copyKeycode() }
                .disabled(selectedKeycode == nil)
            Button("Paste Keycode") { pasteKeycode() }
                .disabled(pasteboardKeycode == nil || session?.selectedTarget == nil)
            Button("Set Key to Transparent") { session?.assign(.transparent, undo: undoManager) }
                .disabled(session?.selectedTarget == nil)
            Button("Set Key to None") { session?.assign(.no, undo: undoManager) }
                .disabled(session?.selectedTarget == nil)
            Divider()
            Button("Previous Layer") { shiftLayer(-1) }
                .keyboardShortcut(.leftArrow, modifiers: [.option, .command])
                .disabled((session?.layer ?? 0) == 0)
            Button("Next Layer") { shiftLayer(1) }
                .keyboardShortcut(.rightArrow, modifiers: [.option, .command])
                .disabled(session.map { $0.layer + 1 >= $0.layerCount } ?? true)
            ForEach(0..<9, id: \.self) { layer in
                if let session, layer < Int(session.layerCount) {
                    Button("Layer \(layer)") { session.layer = UInt8(layer) }
                        .keyboardShortcut(KeyEquivalent(Character(String(layer + 1))))
                }
            }
            Divider()
            Button("Unlock…") { session?.unlock() }
                .disabled(!(session?.isLocked ?? false))
            Button("Lock") { session?.lock() }
                .disabled(session?.keyboard?.report.isVial != true || session?.isLocked == true)
            Divider()
            Button("Reset Keymap…") { confirmReset() }
                .disabled(session?.keyboard == nil)
        }
    }

    private var selectedKeycode: Keycode? {
        guard let session, let target = session.selectedTarget else { return nil }
        return session.keycode(target)
    }

    private var pasteboardKeycode: Keycode? {
        guard let text = NSPasteboard.general.string(forType: .string), let keyboard = session?.keyboard else { return nil }
        return Qmk.parseExpression(text, version: keyboard.keycodeVersion)
    }

    @MainActor
    private func copyKeycode() {
        guard let keycode = selectedKeycode else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(keycode.name, forType: .string)
    }

    @MainActor
    private func pasteKeycode() {
        guard let keycode = pasteboardKeycode else { return }
        session?.assign(keycode, undo: undoManager)
    }

    @MainActor
    private func shiftLayer(_ delta: Int) {
        guard let session else { return }
        let next = Int(session.layer) + delta
        if next >= 0 && next < Int(session.layerCount) { session.layer = UInt8(next) }
    }

    @MainActor
    private func confirmReset() {
        guard let session else { return }
        let alert = NSAlert()
        alert.messageText = "Reset the keymap of \(session.title)?"
        alert.informativeText = "Every layer reverts to default. This can’t be undone."
        alert.addButton(withTitle: "Reset Keymap")
        alert.addButton(withTitle: "Cancel")
        if alert.runModal() == .alertFirstButtonReturn { session.resetKeymap() }
    }
}

extension FocusedValues {
    @Entry var undoManagerValue: UndoManager?
}
