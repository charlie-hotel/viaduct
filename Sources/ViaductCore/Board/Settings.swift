public enum QmkSetting {
    public static let graveEscape: UInt16 = 1
    public static let comboTerm: UInt16 = 2
    public static let autoShift: UInt16 = 3
    public static let autoShiftTimeout: UInt16 = 4
    public static let oneShotTapToggle: UInt16 = 5
    public static let oneShotTimeout: UInt16 = 6
    public static let tappingTerm: UInt16 = 7
    public static let tapping: UInt16 = 8
    public static let mouseDelay: UInt16 = 9
    public static let mouseInterval: UInt16 = 10
    public static let mouseMoveDelta: UInt16 = 11
    public static let mouseMaxSpeed: UInt16 = 12
    public static let mouseTimeToMax: UInt16 = 13
    public static let wheelDelay: UInt16 = 14
    public static let wheelInterval: UInt16 = 15
    public static let wheelMaxSpeed: UInt16 = 16
    public static let wheelTimeToMax: UInt16 = 17
    public static let tapCodeDelay: UInt16 = 18
    public static let tapHoldCapsDelay: UInt16 = 19
    public static let tappingToggle: UInt16 = 20
    public static let magic: UInt16 = 21
    public static let permissiveHold: UInt16 = 22
    public static let holdOnOtherKey: UInt16 = 23
    public static let retroTapping: UInt16 = 24
    public static let quickTapTerm: UInt16 = 25
    public static let chordalHold: UInt16 = 26
    public static let flowTap: UInt16 = 27

    public enum TappingBit {
        public static let permissiveHold = 0
        public static let notHoldOnOtherKey = 1
        public static let noQuickTap = 2
        public static let retroTapping = 3
    }

    public enum AutoShiftBit {
        public static let enable = 0
        public static let modifiers = 1
        public static let noSpecial = 2
        public static let noNumeric = 3
        public static let noAlpha = 4
        public static let `repeat` = 5
        public static let noAutoRepeat = 6
    }

    public enum MagicBit {
        public static let swapControlCapsLock = 0
        public static let capsLockToControl = 1
        public static let swapLeftAltGui = 2
        public static let swapRightAltGui = 3
        public static let noGui = 4
        public static let swapGraveEscape = 5
        public static let swapBackslashBksp = 6
        public static let nkro = 7
        public static let swapLeftControlGui = 8
        public static let swapRightControlGui = 9
    }

    private static let singleByte: Set<UInt16> = [graveEscape, autoShift, oneShotTapToggle, tapping, tappingToggle,
                                                  permissiveHold, holdOnOtherKey, retroTapping, chordalHold]

    public static func width(_ qsid: UInt16) -> Int {
        if qsid == magic { return 4 }
        return singleByte.contains(qsid) ? 1 : 2
    }

    public static func bit(_ settings: [UInt16: UInt32], _ qsid: UInt16, _ bit: Int) -> Bool {
        (settings[qsid] ?? 0) >> UInt32(bit) & 1 != 0
    }

    public static func with(_ value: UInt32, bit: Int, on: Bool) -> UInt32 {
        on ? value | (1 << UInt32(bit)) : value & ~(1 << UInt32(bit))
    }
}

extension VialProtocol {
    public func readQmkSettings() async throws -> [UInt16: UInt32] {
        var settings: [UInt16: UInt32] = [:]
        for qsid in try await listQmkSettings() {
            settings[qsid] = try await qmkSetting(qsid, width: QmkSetting.width(qsid))
        }
        return settings
    }
}
