extension Vial {
    public static let unlockPollInterval: Duration = .milliseconds(150)

    public enum UnlockOutcome: Sendable, Equatable {
        case unlocked
        case restartedLocked
    }

    public static func unlock(_ protocol: VialProtocol,
                              progress: @Sendable (UInt8) -> Void = { _ in }) async throws -> UnlockOutcome {
        try await `protocol`.startUnlock()
        while true {
            try await Task.sleep(for: unlockPollInterval)
            let state = try await `protocol`.pollUnlock()
            if state.unlocked { return .unlocked }
            guard state.inProgress else { return .restartedLocked }
            progress(state.countdown)
        }
    }
}
