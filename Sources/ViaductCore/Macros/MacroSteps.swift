import Foundation

public struct MacroStep: Sendable, Equatable {
    public enum Kind: Sendable {
        case text, key, press, release, wait
    }

    public var kind: Kind
    public var text = ""
    public var key: Keycode = .no
    public var milliseconds: UInt32 = 0

    public init(kind: Kind, text: String = "", key: Keycode = .no, milliseconds: UInt32 = 0) {
        self.kind = kind
        self.text = text
        self.key = key
        self.milliseconds = milliseconds
    }

    public static func text(_ text: String) -> MacroStep { MacroStep(kind: .text, text: text) }
    public static func key(_ key: Keycode) -> MacroStep { MacroStep(kind: .key, key: key) }
    public static func press(_ key: Keycode) -> MacroStep { MacroStep(kind: .press, key: key) }
    public static func release(_ key: Keycode) -> MacroStep { MacroStep(kind: .release, key: key) }
    public static func wait(_ milliseconds: UInt32) -> MacroStep { MacroStep(kind: .wait, milliseconds: milliseconds) }
}

public typealias Macro = [MacroStep]

public struct MacroContext: Sendable {
    public var format: MacroFormat
    public var version: Qmk.KeycodeVersion
    public var host: HostLayout

    let typesLikeUS: Bool

    public init(format: MacroFormat, version: Qmk.KeycodeVersion, host: HostLayout) {
        self.format = format
        self.version = version
        self.host = host
        typesLikeUS = host.typesLikeUS
    }
}

public struct MacroProblem: Sendable, Equatable {
    public var step: Int
    public var what: String
}

public struct MacroWriting: Sendable, Equatable {
    public var actions: [MacroAction] = []
    public var problems: [MacroProblem] = []
}

public enum MacroSteps {
    private static let levelMods: [UInt8: Mods] = [0: [], 1: .leftShift, 2: .rightAlt, 3: [.rightAlt, .rightShift]]
    private static let modifierKeys: [(Mods, String)] = [
        (.leftCtrl, "KC_LCTL"), (.leftShift, "KC_LSFT"), (.leftAlt, "KC_LALT"), (.leftGui, "KC_LGUI"),
        (.rightCtrl, "KC_RCTL"), (.rightShift, "KC_RSFT"), (.rightAlt, "KC_RALT"), (.rightGui, "KC_RGUI"),
    ]

    private static func sendsDirectly(_ scalar: Unicode.Scalar, _ context: MacroContext) -> Bool {
        context.typesLikeUS && ((0x20...0x7E).contains(scalar.value) || scalar.value == 0x0A || scalar.value == 0x09)
    }

    private static func modifierValues(_ mods: Mods, _ version: Qmk.KeycodeVersion) -> [UInt32]? {
        var values: [UInt32] = []
        for (bit, name) in modifierKeys where mods.contains(bit) {
            guard let value = Qmk.find(name: name, version: version)?.value else { return nil }
            values.append(UInt32(value))
        }
        return values
    }

    private static func keyActions(_ kind: MacroAction.Kind, _ keycode: Keycode, _ context: MacroContext) -> [MacroAction]? {
        guard let value = Qmk.encode(keycode, version: context.version) else { return nil }
        if value <= 0xFF || context.format.holdsAnyKeycode { return [MacroAction(kind, UInt32(value))] }
        guard case .modified(let mods, let key) = keycode, let base = Qmk.find(name: key, version: context.version)?.value,
              let held = modifierValues(mods, context.version) else { return nil }
        switch kind {
        case .tap: return held.map { MacroAction(.press, $0) } + [MacroAction(.tap, UInt32(base))] + held.reversed().map { MacroAction(.release, $0) }
        case .press: return held.map { MacroAction(.press, $0) } + [MacroAction(.press, UInt32(base))]
        default: return [MacroAction(.release, UInt32(base))] + held.reversed().map { MacroAction(.release, $0) }
        }
    }

    private static func strokeActions(_ stroke: HostStroke, _ context: MacroContext) -> [MacroAction]? {
        let mods = levelMods[stroke.level] ?? []
        return keyActions(.tap, mods.isEmpty ? .named(stroke.key) : .modified(mods, key: stroke.key), context)
    }

    public static func actions(of macro: Macro, _ context: MacroContext) -> MacroWriting {
        var writing = MacroWriting()
        for (index, step) in macro.enumerated() {
            switch step.kind {
            case .text:
                for scalar in step.text.unicodeScalars {
                    if sendsDirectly(scalar, context) {
                        writing.actions.append(MacroAction(.character, scalar.value))
                        continue
                    }
                    guard let strokes = HostTyping.strokes(of: scalar, context.host),
                          let typed = Optional(strokes.map { strokeActions($0, context) }), typed.allSatisfy({ $0 != nil }) else {
                        writing.problems.append(MacroProblem(step: index, what: "“\(String(scalar))” can’t be typed with the \(context.host.name) keyboard layout."))
                        continue
                    }
                    writing.actions += typed.flatMap { $0 ?? [] }
                }
            case .key, .press, .release:
                let kind: MacroAction.Kind = step.kind == .key ? .tap : step.kind == .press ? .press : .release
                guard !step.key.isNothing else {
                    writing.problems.append(MacroProblem(step: index, what: "Choose a key for this step."))
                    continue
                }
                guard let produced = keyActions(kind, step.key, context) else {
                    writing.problems.append(MacroProblem(step: index, what: "This keyboard’s macros can hold only basic keys, so \(step.key.name) can’t be used."))
                    continue
                }
                writing.actions += produced
            case .wait:
                guard context.format.hasWaits else {
                    writing.problems.append(MacroProblem(step: index, what: "This keyboard’s firmware doesn’t support waits in macros."))
                    continue
                }
                guard step.milliseconds <= context.format.longestWait else {
                    writing.problems.append(MacroProblem(step: index, what: "This keyboard’s macros can wait up to \(context.format.longestWait) ms."))
                    continue
                }
                writing.actions.append(MacroAction(.wait, step.milliseconds))
            }
        }
        return writing
    }

    public static func steps(of actions: [MacroAction], _ context: MacroContext) -> Macro {
        var raw: Macro = []
        for action in actions {
            switch action.kind {
            case .character:
                if let key = HostTyping.fixedKeys[action.value], action.value != 0x20 {
                    raw.append(.key(.named(key)))
                    continue
                }
                guard (0x20...0x7E).contains(action.value), let scalar = Unicode.Scalar(action.value) else { continue }
                if let last = raw.last, last.kind == .text { raw[raw.count - 1].text += String(scalar) } else { raw.append(.text(String(scalar))) }
            case .tap: raw.append(.key(Qmk.decode(UInt16(truncatingIfNeeded: action.value), version: context.version)))
            case .press: raw.append(.press(Qmk.decode(UInt16(truncatingIfNeeded: action.value), version: context.version)))
            case .release: raw.append(.release(Qmk.decode(UInt16(truncatingIfNeeded: action.value), version: context.version)))
            case .wait: raw.append(.wait(action.value))
            }
        }
        return foldText(foldModifiers(raw, context), context)
    }

    private static func modifierBit(_ keycode: Keycode) -> Mods? {
        guard case .named(let name) = keycode else { return nil }
        return modifierKeys.first { $0.1 == name }?.0
    }

    private static func foldModifiers(_ steps: Macro, _ context: MacroContext) -> Macro {
        guard !context.format.holdsAnyKeycode else { return steps }
        var result: Macro = []
        var index = 0
        while index < steps.count {
            var mods = Mods()
            var cursor = index
            while cursor < steps.count, steps[cursor].kind == .press, let bit = modifierBit(steps[cursor].key) {
                mods.formUnion(bit)
                cursor += 1
            }
            let count = cursor - index
            if count > 0, cursor < steps.count, steps[cursor].kind == .key, case .named(let key) = steps[cursor].key,
               modifierBit(steps[cursor].key) == nil, cursor + count < steps.count + 1,
               Array(steps[(cursor + 1)..<min(steps.count, cursor + 1 + count)]) == steps[index..<cursor].reversed().map({ .release($0.key) }),
               mods.side != .mixed {
                result.append(.key(.modified(mods, key: key)))
                index = cursor + 1 + count
                continue
            }
            result.append(steps[index])
            index += 1
        }
        return result
    }

    private static func stroke(of keycode: Keycode) -> HostStroke? {
        switch keycode {
        case .named(let key): return HostStroke(key, 0)
        case .modified(let mods, let key): return levelMods.first { $0.value == mods }.map { HostStroke(key, $0.key) }
        default: return nil
        }
    }

    private static func foldText(_ steps: Macro, _ context: MacroContext) -> Macro {
        var result: Macro = []
        var index = 0
        func appendText(_ text: String) {
            if let last = result.last, last.kind == .text { result[result.count - 1].text += text } else { result.append(.text(text)) }
        }
        while index < steps.count {
            let step = steps[index]
            if step.kind == .text {
                appendText(step.text)
                index += 1
                continue
            }
            var matched = false
            for length in [2, 1] where index + length <= steps.count {
                let run = steps[index..<(index + length)]
                guard run.allSatisfy({ $0.kind == .key }) else { continue }
                let strokes = run.compactMap { stroke(of: $0.key) }
                guard strokes.count == length, let scalar = HostTyping.typed(by: strokes, context.host),
                      HostTyping.strokes(of: scalar, context.host) == strokes,
                      actions(of: [.text(String(scalar))], context).actions == actions(of: Array(run), context).actions,
                      scalar.properties.generalCategory != .control || scalar.value == 0x20 else { continue }
                appendText(String(scalar))
                index += length
                matched = true
                break
            }
            if !matched {
                result.append(step)
                index += 1
            }
        }
        return result
    }

    public static func viaScript(of macro: Macro) -> String {
        macro.map { step in
            switch step.kind {
            case .text: step.text.replacingOccurrences(of: "{", with: "\\{")
            case .key: "{\(step.key.name)}"
            case .press: "{+\(step.key.name)}"
            case .release: "{-\(step.key.name)}"
            case .wait: "{\(step.milliseconds)}"
            }
        }.joined()
    }
}
