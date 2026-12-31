import Sparkle
import SwiftUI

@MainActor
final class Updates {
    private let controller: SPUStandardUpdaterController

    init() {
        let key = Bundle.main.object(forInfoDictionaryKey: "SUPublicEDKey") as? String ?? ""
        controller = SPUStandardUpdaterController(startingUpdater: !key.isEmpty, updaterDelegate: nil, userDriverDelegate: nil)
    }

    var updater: SPUUpdater { controller.updater }
}

@MainActor
@Observable
final class UpdateAvailability {
    var canCheck = false
    private var observation: NSKeyValueObservation?

    init(_ updater: SPUUpdater) {
        observation = updater.observe(\.canCheckForUpdates, options: [.initial, .new]) { [weak self] updater, _ in
            MainActor.assumeIsolated {
                self?.canCheck = updater.canCheckForUpdates
            }
        }
    }
}

struct UpdateCommands: Commands {
    let updater: SPUUpdater
    let availability: UpdateAvailability

    var body: some Commands {
        CommandGroup(after: .appInfo) {
            Button("Check for Updates…") { updater.checkForUpdates() }
                .disabled(!availability.canCheck)
        }
    }
}
