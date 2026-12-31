import ViaductCore

enum EntryDifferences {
    private struct Change {
        let field: String
        let requested: String
        let saved: String
    }

    private static func keycode(_ value: Keycode?) -> String { value?.name ?? "none" }

    private static let modNames: [(Mods, String)] = [
        (.leftCtrl, "Left Control"), (.leftShift, "Left Shift"), (.leftAlt, "Left Option"), (.leftGui, "Left Command"),
        (.rightCtrl, "Right Control"), (.rightShift, "Right Shift"), (.rightAlt, "Right Option"), (.rightGui, "Right Command"),
    ]

    private static func mods(_ value: Mods) -> String {
        let names = modNames.filter { value.contains($0.0) }.map(\.1)
        return names.isEmpty ? "none" : names.joined(separator: ", ")
    }

    private static func layers(_ value: UInt16) -> String {
        let list = (0..<16).filter { value & (1 << $0) != 0 }.map(String.init)
        return list.isEmpty ? "none" : list.joined(separator: ", ")
    }

    private static func onOff(_ value: Bool) -> String { value ? "on" : "off" }

    private static func message(_ subject: String, _ changes: [Change]) -> String {
        let details = changes.map { "\($0.field) is \($0.saved) instead of \($0.requested)" }
        let tail = details.isEmpty ? "" : ": " + details.joined(separator: "; ")
        return "The keyboard saved \(subject) differently than requested\(tail)."
    }

    private static func compare<T: Equatable>(_ field: String, _ requested: T, _ saved: T, _ text: (T) -> String,
                                              into changes: inout [Change]) {
        if requested != saved { changes.append(Change(field: field, requested: text(requested), saved: text(saved))) }
    }

    static func tapDance(_ index: Int, requested: TapDance, saved: TapDance) -> String {
        let names: [TapDance.Action: String] = [.tap: "Tap", .hold: "Hold", .doubleTap: "Double Tap", .tapHold: "Tap Then Hold"]
        var changes: [Change] = []
        for action in TapDance.Action.allCases {
            compare(names[action]!, requested[action], saved[action], keycode, into: &changes)
        }
        compare("Tapping Term", requested.tappingTerm, saved.tappingTerm, { "\($0) ms" }, into: &changes)
        return message("tap dance \(index)", changes)
    }

    static func combo(_ index: Int, requested: Combo, saved: Combo) -> String {
        var changes: [Change] = []
        for input in requested.inputs.indices {
            compare("Key \(input + 1)", requested.inputs[input], saved.inputs[safe: input] ?? nil, keycode, into: &changes)
        }
        compare("Output Key", requested.output, saved.output, keycode, into: &changes)
        return message("combo \(index)", changes)
    }

    static func keyOverride(_ index: Int, requested: KeyOverride, saved: KeyOverride) -> String {
        var changes: [Change] = []
        compare("Enabled", requested.isOn, saved.isOn, onOff, into: &changes)
        compare("Trigger", requested.trigger, saved.trigger, keycode, into: &changes)
        compare("With Modifiers", requested.held, saved.held, mods, into: &changes)
        compare("Not With", requested.notHeld, saved.notHeld, mods, into: &changes)
        compare("Replacement", requested.replacement, saved.replacement, keycode, into: &changes)
        compare("Hidden Modifiers", requested.hidden, saved.hidden, mods, into: &changes)
        compare("Layers", requested.layers, saved.layers, layers, into: &changes)
        let options: [(KeyOverride.Options, String)] = [
            (.oneMod, "Any one modifier is enough"), (.noReregister, "Don’t resend the trigger key afterward"),
            (.noUnregisterOnOtherKey, "Keep active when another key is pressed"),
        ]
        for (option, name) in options {
            compare(name, requested.options.contains(option), saved.options.contains(option), onOff, into: &changes)
        }
        return message("key override \(index)", changes)
    }

    static func altRepeatKey(_ index: Int, requested: AltRepeatKey, saved: AltRepeatKey) -> String {
        var changes: [Change] = []
        compare("Enabled", requested.isOn, saved.isOn, onOff, into: &changes)
        compare("Last Key", requested.lastKey, saved.lastKey, keycode, into: &changes)
        compare("Alternate Key", requested.altKey, saved.altKey, keycode, into: &changes)
        compare("Allowed Modifiers", requested.allowed, saved.allowed, mods, into: &changes)
        let options: [(AltRepeatKey.Options, String)] = [
            (.defaultToThis, "Use when no other entry matches"), (.bidirectional, "Work in both directions"),
            (.ignoreHandedness, "Treat left and right modifiers alike"),
        ]
        for (option, name) in options {
            compare(name, requested.options.contains(option), saved.options.contains(option), onOff, into: &changes)
        }
        return message("alt repeat key \(index)", changes)
    }

    static func macros<T: Equatable>(requested: [[T]], saved: [[T]]) -> String {
        var changes: [Change] = []
        for index in requested.indices {
            let wanted = requested[index]
            let got = saved[safe: index] ?? []
            if wanted != got {
                changes.append(Change(field: "macro \(index)", requested: steps(wanted.count), saved: steps(got.count)))
            }
        }
        let details = changes.map { change in
            change.requested == change.saved ? "\(change.field) has different steps"
                : "\(change.field) has \(change.saved) instead of \(change.requested)"
        }
        let tail = details.isEmpty ? "" : ": " + details.joined(separator: "; ")
        return "The keyboard saved the macros differently than requested\(tail). Unlock the keyboard and try again."
    }

    private static func steps(_ count: Int) -> String { "\(count) \(count == 1 ? "action" : "actions")" }
}
