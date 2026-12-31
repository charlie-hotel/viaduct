#!/usr/bin/env swift
import Foundation

let versions = ["0.0.1", "0.0.2", "0.0.3", "0.0.4", "0.0.5", "0.0.6", "0.0.7", "0.0.8", "0.0.9"]
let swiftVersion: [String: String] = Dictionary(uniqueKeysWithValues: versions.map { ($0, "v" + $0.replacingOccurrences(of: ".", with: "_")) })
    .merging(["legacy": "legacy", "legacyVia10": "legacyVia10"]) { $1 }
let order = ["legacy", "legacyVia10"] + versions
let renumberedGroups: Set<String> = ["midi", "steno"]

func fail(_ message: String, code: Int32 = 1) -> Never {
    FileHandle.standardError.write(Data("gen_keycodes.swift: error: \(message)\n".utf8))
    exit(code)
}

struct Arguments {
    let qmk: URL
    let via: URL
    let vial: URL
    let legacyHeader: URL
    let out: URL

    static let required = ["--qmk", "--via", "--vial", "--legacy-header", "--out"]
    static let usage = """
    usage: gen_keycodes.swift --qmk QMK --via VIA --vial VIAL --legacy-header LEGACY_HEADER --out OUT [--revisions REVISIONS]

    Generate Viaduct keycode tables from QMK, VIA and Vial sources.

    options:
      --qmk QMK             qmk_firmware/data/constants/keycodes
      --via VIA             the-via/app src/utils/key-to-byte
      --vial VIAL           vial-gui src/main/python/keycodes
      --legacy-header LEGACY_HEADER
                            quantum/quantum_keycodes.h before the QMK data-driven keycode migration
      --out OUT
      --revisions REVISIONS
    """

    static func parse(_ arguments: [String]) -> Arguments {
        var values: [String: String] = [:]
        var index = 0
        while index < arguments.count {
            let flag = arguments[index]
            if flag == "-h" || flag == "--help" {
                print(usage)
                exit(0)
            }
            guard (required + ["--revisions"]).contains(flag), index + 1 < arguments.count else {
                fail("\(usage)\nunrecognized or incomplete argument: \(flag)", code: 2)
            }
            values[flag] = arguments[index + 1]
            index += 2
        }
        let missing = required.filter { values[$0] == nil }
        if !missing.isEmpty {
            fail("\(usage)\nthe following arguments are required: \(missing.joined(separator: ", "))", code: 2)
        }
        func url(_ flag: String) -> URL { URL(fileURLWithPath: values[flag]!) }
        return Arguments(qmk: url("--qmk"), via: url("--via"), vial: url("--vial"), legacyHeader: url("--legacy-header"), out: url("--out"))
    }
}

struct OrderedObject {
    private(set) var keys: [String] = []
    private var storage: [String: JSON] = [:]

    subscript(key: String) -> JSON? {
        get { storage[key] }
        set {
            if let newValue {
                if storage.updateValue(newValue, forKey: key) == nil { keys.append(key) }
            } else if storage.removeValue(forKey: key) != nil {
                keys.removeAll { $0 == key }
            }
        }
    }

    func contains(_ key: String) -> Bool { storage[key] != nil }
    var items: [(String, JSON)] { keys.map { ($0, storage[$0]!) } }
}

indirect enum JSON {
    case object(OrderedObject)
    case array([JSON])
    case string(String)
    case number(String)
    case bool(Bool)
    case null

    var object: OrderedObject? { if case .object(let value) = self { value } else { nil } }
    var array: [JSON]? { if case .array(let value) = self { value } else { nil } }
    var string: String? { if case .string(let value) = self { value } else { nil } }
}

struct JSONReader {
    let scalars: [Unicode.Scalar]
    var position = 0
    let path: String

    init(_ text: String, path: String) {
        scalars = Array(text.unicodeScalars)
        self.path = path
    }

    func failure(_ message: String) -> Never {
        fail("\(path): \(message) at scalar \(position)")
    }

    mutating func skipSpace() {
        while position < scalars.count, [" ", "\t", "\n", "\r"].contains(scalars[position]) { position += 1 }
    }

    mutating func expect(_ scalar: Unicode.Scalar) {
        skipSpace()
        guard position < scalars.count, scalars[position] == scalar else { failure("expected \(scalar)") }
        position += 1
    }

    mutating func document() -> JSON {
        let value = self.value()
        skipSpace()
        if position != scalars.count { failure("extra data") }
        return value
    }

    mutating func value() -> JSON {
        skipSpace()
        guard position < scalars.count else { failure("unexpected end") }
        switch scalars[position] {
        case "{":
            position += 1
            var object = OrderedObject()
            skipSpace()
            if position < scalars.count, scalars[position] == "}" {
                position += 1
                return .object(object)
            }
            while true {
                skipSpace()
                guard position < scalars.count, scalars[position] == "\"" else { failure("expected a property name") }
                let key = string()
                expect(":")
                object[key] = value()
                skipSpace()
                guard position < scalars.count else { failure("unterminated object") }
                if scalars[position] == "," {
                    position += 1
                } else if scalars[position] == "}" {
                    position += 1
                    return .object(object)
                } else {
                    failure("expected , or }")
                }
            }
        case "[":
            position += 1
            var array: [JSON] = []
            skipSpace()
            if position < scalars.count, scalars[position] == "]" {
                position += 1
                return .array(array)
            }
            while true {
                array.append(value())
                skipSpace()
                guard position < scalars.count else { failure("unterminated array") }
                if scalars[position] == "," {
                    position += 1
                } else if scalars[position] == "]" {
                    position += 1
                    return .array(array)
                } else {
                    failure("expected , or ]")
                }
            }
        case "\"":
            return .string(string())
        default:
            for (word, result) in [("true", JSON.bool(true)), ("false", .bool(false)), ("null", .null)] {
                let candidate = Array(word.unicodeScalars)
                if position + candidate.count <= scalars.count, Array(scalars[position..<position + candidate.count]) == candidate {
                    position += candidate.count
                    return result
                }
            }
            let start = position
            while position < scalars.count, "+-0123456789.eE".unicodeScalars.contains(scalars[position]) { position += 1 }
            guard position > start else { failure("unexpected character") }
            var text = ""
            text.unicodeScalars.append(contentsOf: scalars[start..<position])
            return .number(text)
        }
    }

    mutating func string() -> String {
        position += 1
        var units: [UInt16] = []
        while true {
            guard position < scalars.count else { failure("unterminated string") }
            let scalar = scalars[position]
            position += 1
            if scalar == "\"" { break }
            if scalar.value < 0x20 { failure("invalid control character") }
            if scalar != "\\" {
                units.append(contentsOf: String(scalar).utf16)
                continue
            }
            guard position < scalars.count else { failure("unterminated string") }
            let escape = scalars[position]
            position += 1
            switch escape {
            case "\"": units.append(0x22)
            case "\\": units.append(0x5C)
            case "/": units.append(0x2F)
            case "b": units.append(0x08)
            case "f": units.append(0x0C)
            case "n": units.append(0x0A)
            case "r": units.append(0x0D)
            case "t": units.append(0x09)
            case "u":
                guard position + 4 <= scalars.count else { failure("invalid \\u escape") }
                var digits = ""
                digits.unicodeScalars.append(contentsOf: scalars[position..<position + 4])
                guard let unit = UInt16(digits, radix: 16) else { failure("invalid \\u escape") }
                units.append(unit)
                position += 4
            default:
                failure("invalid escape")
            }
        }
        return String(decoding: units, as: UTF16.self)
    }
}

func regexMatches(_ pattern: String, in text: String, multiline: Bool = false) -> [[String]] {
    let expression = try! NSRegularExpression(pattern: pattern, options: multiline ? [.anchorsMatchLines] : [])
    let source = text as NSString
    return expression.matches(in: text, range: NSRange(location: 0, length: source.length)).map { match in
        (1..<match.numberOfRanges).map { group in
            let range = match.range(at: group)
            return range.location == NSNotFound ? "" : source.substring(with: range)
        }
    }
}

func regexReplace(_ pattern: String, in text: String, with template: String) -> String {
    let expression = try! NSRegularExpression(pattern: pattern)
    return expression.stringByReplacingMatches(in: text, range: NSRange(location: 0, length: (text as NSString).length), withTemplate: template)
}

func read(_ url: URL) -> String {
    do {
        return try String(contentsOf: url, encoding: .utf8)
    } catch {
        fail("\(url.path): \(error.localizedDescription)")
    }
}

func integer(_ text: String) -> Int {
    let value = text.hasPrefix("0x") || text.hasPrefix("0X") ? Int(text.dropFirst(2), radix: 16) : Int(text)
    guard let value else { fail("unreadable number \(text)") }
    return value
}

func hex4(_ value: Int) -> String { String(format: "0x%04X", value) }

func precedes(_ a: String, _ b: String) -> Bool { a.unicodeScalars.lexicographicallyPrecedes(b.unicodeScalars) }

func stripComments(_ text: String) -> String {
    let scalars = Array(text.unicodeScalars)
    var out = String.UnicodeScalarView()
    var index = 0
    var inString = false
    func starts(_ prefix: String, at position: Int) -> Bool {
        let wanted = Array(prefix.unicodeScalars)
        return position + wanted.count <= scalars.count && Array(scalars[position..<position + wanted.count]) == wanted
    }
    while index < scalars.count {
        let scalar = scalars[index]
        if inString {
            out.append(scalar)
            if scalar == "\\" {
                out.append(scalars[index + 1])
                index += 2
                continue
            }
            if scalar == "\"" { inString = false }
            index += 1
            continue
        }
        if scalar == "\"" {
            inString = true
            out.append(scalar)
            index += 1
        } else if starts("//", at: index) {
            while index < scalars.count, scalars[index] != "\n" { index += 1 }
        } else if starts("/*", at: index) {
            var end = index
            while end < scalars.count, !starts("*/", at: end) { end += 1 }
            guard end < scalars.count else { fail("unterminated comment") }
            index = end + 2
        } else {
            out.append(scalar)
            index += 1
        }
    }
    let joined = regexReplace(#"(?<=["\]}\w])(\s*\n\s*)(?=")"#, in: String(out), with: ",$1")
    return regexReplace(#",(\s*[}\]])"#, in: joined, with: "$1")
}

func loadHjson(_ url: URL) -> OrderedObject {
    let text = stripComments(read(url)).trimmingCharacters(in: .whitespacesAndNewlines)
    if text.isEmpty { return OrderedObject() }
    var reader = JSONReader(text, path: url.path)
    guard let object = reader.document().object else { fail("\(url.path): not an object") }
    return object
}

func merge(_ objects: [OrderedObject]) -> OrderedObject {
    var result = OrderedObject()
    for object in objects {
        for (key, value) in object.items {
            if result.contains(key), case .object(var nested) = value {
                if !nested.contains("!reset!"), let existing = result[key]?.object {
                    nested = merge([existing, nested])
                }
                nested["!reset!"] = nil
                result[key] = .object(nested)
            } else if result.contains(key), case .array(let list) = value {
                if let first = list.first?.string, first == "!reset!" {
                    result[key] = .array(Array(list.dropFirst()))
                } else {
                    result[key] = .array((result[key]?.array ?? []) + list)
                }
            } else if value.string == "!delete!" {
                result[key] = nil
            } else {
                result[key] = value
            }
        }
    }
    return result
}

func deepUpdate(_ target: OrderedObject, _ new: OrderedObject) -> OrderedObject {
    var target = target
    for (key, value) in new.items {
        if case .object(let nested) = value {
            target[key] = .object(deepUpdate(target[key]?.object ?? OrderedObject(), nested))
        } else {
            target[key] = value
        }
    }
    return target
}

func spec(_ folder: URL, _ version: String) -> OrderedObject {
    let wanted = versions[...versions.firstIndex(of: version)!]
    let listing = (try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []
    var groupNames = ["_"]
    var groups: [String: [URL]] = ["_": []]
    for v in wanted {
        groups["_"]!.append(folder.appendingPathComponent("keycodes_\(v).hjson"))
        let prefix = "keycodes_\(v)_"
        for name in listing.filter({ $0.hasPrefix(prefix) && $0.hasSuffix(".hjson") && !$0.hasPrefix(".") }).sorted(by: precedes) {
            let group = String(name.dropLast(".hjson".count)).replacingOccurrences(of: prefix, with: "")
            if groups[group] == nil {
                groupNames.append(group)
                groups[group] = []
            }
            groups[group]!.append(folder.appendingPathComponent(name))
        }
    }
    var result = OrderedObject()
    for name in groupNames {
        result = deepUpdate(result, merge(groups[name]!.map(loadHjson)))
    }
    return result
}

struct OrderedTable {
    private(set) var names: [String] = []
    private(set) var values: [String: Int] = [:]

    subscript(name: String) -> Int? {
        get { values[name] }
        set {
            guard let newValue else { return }
            if values.updateValue(newValue, forKey: name) == nil { names.append(name) }
        }
    }

    var items: [(String, Int)] { names.map { ($0, values[$0]!) } }

    func filter(_ keep: (Int) -> Bool) -> OrderedTable {
        var result = OrderedTable()
        for (name, value) in items where keep(value) { result[name] = value }
        return result
    }
}

func tsTable(_ url: URL) -> OrderedTable {
    var table = OrderedTable()
    for found in regexMatches(#"^\s*([A-Z_][A-Za-z0-9_]*)\s*:\s*(0x[0-9a-fA-F]+|\d+)\s*,"#, in: read(url), multiline: true) {
        table[found[0]] = integer(found[1])
    }
    return table
}

enum PythonToken {
    case name(String, line: Int)
    case string(String, plain: Bool)
    case number(String)
    case op(String)
}

func pythonTokens(_ text: String) -> [PythonToken] {
    let scalars = Array(text.unicodeScalars)
    var tokens: [PythonToken] = []
    var index = 0
    var line = 1
    func isNameStart(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "_" || scalar.properties.isXIDStart
    }
    func isNameContinue(_ scalar: Unicode.Scalar) -> Bool {
        scalar == "_" || scalar.properties.isXIDContinue
    }
    func readString(prefix: String) -> PythonToken {
        let quote = scalars[index]
        let triple = index + 2 < scalars.count && scalars[index + 1] == quote && scalars[index + 2] == quote
        index += triple ? 3 : 1
        let raw = prefix.lowercased().contains("r")
        var body = String.UnicodeScalarView()
        while index < scalars.count {
            let scalar = scalars[index]
            if scalar == "\\", index + 1 < scalars.count {
                body.append(scalar)
                body.append(scalars[index + 1])
                if scalars[index + 1] == "\n" { line += 1 }
                index += 2
                continue
            }
            if scalar == quote {
                if !triple {
                    index += 1
                    break
                }
                if index + 2 < scalars.count, scalars[index + 1] == quote, scalars[index + 2] == quote {
                    index += 3
                    break
                }
            }
            if scalar == "\n" { line += 1 }
            body.append(scalar)
            index += 1
        }
        let lowered = prefix.lowercased()
        let plain = !lowered.contains("b") && !lowered.contains("f")
        return .string(raw ? String(body) : decodeEscapes(String(body)), plain: plain)
    }
    while index < scalars.count {
        let scalar = scalars[index]
        if scalar == "\n" {
            line += 1
            index += 1
        } else if scalar == "#" {
            while index < scalars.count, scalars[index] != "\n" { index += 1 }
        } else if scalar == "\\", index + 1 < scalars.count, scalars[index + 1] == "\n" {
            line += 1
            index += 2
        } else if scalar.properties.isWhitespace {
            index += 1
        } else if scalar == "\"" || scalar == "'" {
            tokens.append(readString(prefix: ""))
        } else if isNameStart(scalar) {
            let start = index
            while index < scalars.count, isNameContinue(scalars[index]) { index += 1 }
            var word = ""
            word.unicodeScalars.append(contentsOf: scalars[start..<index])
            let prefixes: Set<String> = ["r", "u", "b", "f", "br", "rb", "fr", "rf"]
            if index < scalars.count, scalars[index] == "\"" || scalars[index] == "'", prefixes.contains(word.lowercased()) {
                tokens.append(readString(prefix: word))
            } else {
                tokens.append(.name(word, line: line))
            }
        } else if ("0"..."9").contains(scalar) || (scalar == "." && index + 1 < scalars.count && ("0"..."9").contains(scalars[index + 1])) {
            let start = index
            while index < scalars.count, isNameContinue(scalars[index]) || scalars[index] == "." { index += 1 }
            var number = ""
            number.unicodeScalars.append(contentsOf: scalars[start..<index])
            tokens.append(.number(number))
        } else {
            let pair = index + 1 < scalars.count ? String(scalar) + String(scalars[index + 1]) : ""
            if ["==", "!=", "<=", ">=", ":=", "->", "**", "//", "<<", ">>", "+=", "-=", "*=", "/=", "|=", "&=", "%=", "^=", "@="].contains(pair) {
                tokens.append(.op(pair))
                index += 2
            } else {
                tokens.append(.op(String(scalar)))
                index += 1
            }
        }
    }
    return tokens
}

func decodeEscapes(_ text: String) -> String {
    let scalars = Array(text.unicodeScalars)
    var out = String.UnicodeScalarView()
    var index = 0
    func hexValue(_ count: Int) -> Unicode.Scalar? {
        guard index + count <= scalars.count else { return nil }
        var digits = ""
        digits.unicodeScalars.append(contentsOf: scalars[index..<index + count])
        guard let value = UInt32(digits, radix: 16) else { return nil }
        return Unicode.Scalar(value)
    }
    while index < scalars.count {
        let scalar = scalars[index]
        index += 1
        guard scalar == "\\", index < scalars.count else {
            out.append(scalar)
            continue
        }
        let escape = scalars[index]
        index += 1
        switch escape {
        case "\n": break
        case "\\": out.append("\\")
        case "'": out.append("'")
        case "\"": out.append("\"")
        case "a": out.append("\u{07}")
        case "b": out.append("\u{08}")
        case "f": out.append("\u{0C}")
        case "n": out.append("\n")
        case "r": out.append("\r")
        case "t": out.append("\t")
        case "v": out.append("\u{0B}")
        case "x", "u", "U":
            let count = escape == "x" ? 2 : escape == "u" ? 4 : 8
            if let value = hexValue(count) {
                out.append(value)
                index += count
            } else {
                out.append("\\")
                out.append(escape)
            }
        case "0"..."7":
            var value = escape.value - 48
            var digits = 1
            while digits < 3, index < scalars.count, ("0"..."7").contains(scalars[index]) {
                value = value * 8 + scalars[index].value - 48
                index += 1
                digits += 1
            }
            out.append(Unicode.Scalar(value)!)
        default:
            out.append("\\")
            out.append(escape)
        }
    }
    return String(out)
}

func splitTopLevel(_ tokens: ArraySlice<PythonToken>) -> [ArraySlice<PythonToken>] {
    var parts: [ArraySlice<PythonToken>] = []
    var depth = 0
    var start = tokens.startIndex
    for index in tokens.indices {
        guard case .op(let op) = tokens[index] else { continue }
        if ["(", "[", "{"].contains(op) { depth += 1 }
        if [")", "]", "}"].contains(op) { depth -= 1 }
        if op == ",", depth == 0 {
            parts.append(tokens[start..<index])
            start = index + 1
        }
    }
    if start < tokens.endIndex { parts.append(tokens[start..<tokens.endIndex]) }
    return parts
}

func constantString(_ tokens: ArraySlice<PythonToken>) -> String? {
    guard !tokens.isEmpty else { return nil }
    var text = ""
    for token in tokens {
        guard case .string(let value, let plain) = token, plain else { return nil }
        text += value
    }
    return text
}

func declaredKeycodes(_ url: URL) -> [(String, Int, [String])] {
    let tokens = pythonTokens(read(url))
    var declared: [(String, Int, [String])] = []
    for index in tokens.indices {
        guard case .name(let name, let line) = tokens[index], name == "K" || name == "Keycode",
              index + 1 < tokens.count, case .op("(") = tokens[index + 1] else { continue }
        if index > 0 {
            if case .op(".") = tokens[index - 1] { continue }
            if case .name(let previous, _) = tokens[index - 1], previous == "def" || previous == "class" { continue }
        }
        var depth = 0
        var close = index + 1
        repeat {
            if case .op(let op) = tokens[close] {
                if ["(", "[", "{"].contains(op) { depth += 1 }
                if [")", "]", "}"].contains(op) { depth -= 1 }
            }
            close += 1
        } while depth > 0 && close < tokens.count
        let arguments = splitTopLevel(tokens[(index + 2)..<(close - 1)])
        guard let first = arguments.first else { continue }
        if first.count >= 2, case .name = first[first.startIndex], case .op("=") = first[first.startIndex + 1] { continue }
        if case .op(let op) = first[first.startIndex], op == "*" || op == "**" { continue }
        guard let qmkID = constantString(first) else { continue }
        var aliases: [String] = []
        for argument in arguments.dropFirst() {
            guard argument.count >= 3, case .name("alias", _) = argument[argument.startIndex],
                  case .op("=") = argument[argument.startIndex + 1],
                  case .op("[") = argument[argument.startIndex + 2],
                  case .op("]") = argument[argument.endIndex - 1] else { continue }
            let inner = argument[(argument.startIndex + 3)..<(argument.endIndex - 1)]
            var depth = 0
            var closesAtEnd = true
            var comprehension = false
            for (offset, token) in zip(inner.indices, inner) {
                if case .op(let op) = token {
                    if ["(", "[", "{"].contains(op) { depth += 1 }
                    if [")", "]", "}"].contains(op) { depth -= 1 }
                    if depth < 0 && offset != inner.endIndex { closesAtEnd = false }
                }
                if case .name("for", _) = token, depth == 0 { comprehension = true }
            }
            guard closesAtEnd, !comprehension else { continue }
            aliases = splitTopLevel(inner).compactMap(constantString)
        }
        declared.append((qmkID, line, aliases))
    }
    return declared
}

func vialNames(_ folder: URL, _ tableFile: String) -> (OrderedTable, [Int: String], [(String, String)]) {
    let text = read(folder.appendingPathComponent(tableFile))
    guard let start = text.range(of: "kc = {") else { fail("\(tableFile): no kc table") }
    var body = text[start.lowerBound...]
    guard let end = body.range(of: "\n    }") else { fail("\(tableFile): unterminated kc table") }
    body = body[..<end.lowerBound]
    var kc = OrderedTable()
    for found in regexMatches(#""([^"]+)"\s*:\s*(0x[0-9a-fA-F]+|\d+)"#, in: String(body)) {
        kc[found[0]] = integer(found[1])
    }
    let old = tableFile.hasSuffix("v5.py")
    func base(_ name: String) -> Int {
        guard let value = kc[name] else { fail("\(tableFile): no \(name)") }
        return value
    }
    for x in 0..<256 {
        kc["M\(x)"] = base("QK_MACRO") + x
        kc["TD(\(x))"] = base("QK_TAP_DANCE") + x
    }
    for x in 0..<32 {
        for (prefix, name) in [("MO", "QK_MOMENTARY"), ("DF", "QK_DEF_LAYER"), ("TG", "QK_TOGGLE_LAYER"),
                               ("TT", "QK_LAYER_TAP_TOGGLE"), ("OSL", "QK_ONE_SHOT_LAYER")] {
            kc["\(prefix)(\(x))"] = old ? base(name) | x : base(name) + x
        }
        kc["TO(\(x))"] = old ? base("QK_TO") | (1 << 4) | x : base("QK_TO") + x
        kc["PDF(\(x))"] = base("QK_PERSISTENT_DEF_LAYER") + x
    }
    for x in 0..<16 {
        kc["LT\(x)(kc)"] = base("QK_LAYER_TAP") | ((x & 0xF) << 8)
    }
    for x in 0..<64 {
        kc["USER\(String(format: "%02d", x))"] = base("QK_KB") + x
    }
    kc = kc.filter { $0 <= 0xFFFF }

    let declared = declaredKeycodes(folder.appendingPathComponent("keycodes.py"))
        .enumerated().sorted { ($0.element.1, $0.offset) < ($1.element.1, $1.offset) }.map(\.element)
    func layerNames(_ numbers: Range<Int>) -> [String] {
        numbers.flatMap { x in ["MO", "DF", "PDF", "TG", "TT", "OSL", "TO"].map { "\($0)(\(x))" } }
    }
    let dynamic = layerNames(0..<16) + (0..<16).map { "LT\($0)(kc)" } + ["FN_MO13", "FN_MO23"]
        + (0..<16).map { "USER\(String(format: "%02d", $0))" } + (0..<256).map { "TD(\($0))" } + (0..<256).map { "M\($0)" }
        + layerNames(16..<32)
    let dynamicSet = Set(dynamic)
    var spelling: [Int: String] = [:]
    var aliasNames: [String] = []
    var aliasTargets: [String: String] = [:]
    let entries: [(String, Int?, [String])] = declared.map { ($0.0, Optional($0.1), $0.2) } + dynamic.map { ($0, nil, []) }
    for (qmkID, line, names) in entries {
        guard let value = kc[qmkID] else { continue }
        if line != nil || spelling[value] == nil || !dynamicSet.contains(spelling[value]!) {
            spelling[value] = qmkID
        }
        for alias in names where alias != qmkID {
            if aliasTargets.updateValue(qmkID, forKey: alias) == nil { aliasNames.append(alias) }
        }
    }
    return (kc, spelling, aliasNames.map { ($0, aliasTargets[$0]!) })
}

func stems(_ names: [String]) -> Set<String> {
    Set(names.map { regexReplace("^(KC|QK)_", in: $0, with: "") })
}

func isIdentifier(_ name: String) -> Bool {
    guard let first = name.unicodeScalars.first, ("A"..."Z").contains(first) else { return false }
    return name.unicodeScalars.allSatisfy { ("A"..."Z").contains($0) || ("a"..."z").contains($0) || ("0"..."9").contains($0) || $0 == "_" }
}

func canonical(_ names: [String]) -> String {
    let usable = names.dropFirst().filter { isIdentifier($0) && Set($0.unicodeScalars).count > 1 }
    return usable.first ?? names[0]
}

func swiftString(_ text: String) -> String {
    var out = "\""
    for scalar in text.unicodeScalars {
        switch scalar {
        case "\"": out += "\\\""
        case "\\": out += "\\\\"
        case "\n": out += "\\n"
        case "\r": out += "\\r"
        case "\t": out += "\\t"
        case "\u{08}": out += "\\b"
        case "\u{0C}": out += "\\f"
        default:
            if scalar.value < 0x20 {
                out += String(format: "\\u%04x", scalar.value)
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
    }
    return out + "\""
}

typealias Present = (names: [String], group: String, label: String)

struct Row {
    let value: Int
    let since: String
    let until: String?
    let names: [String]
    let group: String
    let label: String
}

let arguments = Arguments.parse(Array(CommandLine.arguments.dropFirst()))
let specs = Dictionary(uniqueKeysWithValues: versions.map { ($0, spec(arguments.qmk, $0)) })
var timelineOrder: [Int] = []
var timeline: [Int: [String: Present]] = [:]
for v in versions {
    for (raw, entry) in specs[v]!["keycodes"]?.object?.items ?? [] {
        guard let object = entry.object, let key = object["key"]?.string else { fail("keycode \(raw) in \(v) has no key") }
        let names = [key] + (object["aliases"]?.array ?? []).compactMap(\.string)
        let value = integer("0x" + raw.dropFirst(raw.hasPrefix("0x") || raw.hasPrefix("0X") ? 2 : 0))
        if timeline[value] == nil {
            timelineOrder.append(value)
            timeline[value] = [:]
        }
        timeline[value]![v] = (names, object["group"]?.string ?? "", object["label"]?.string ?? "")
    }
}

var rows: [Row] = []
var modern: [Int: Present] = [:]
var byAlias: [String: Present] = [:]
for value in timelineOrder {
    let present = timeline[value]!
    var runs: [[String?]] = []
    for v in versions {
        guard let current = present[v] else {
            if let last = runs.last, last.last! != nil { runs[runs.count - 1].append(nil) }
            continue
        }
        let previous: Present? = runs.last.flatMap { $0.last! }.flatMap { present[$0] }
        let renumbered = previous.map { renumberedGroups.contains($0.group) && current.group == $0.group } ?? false
        if let previous, !stems(current.names).isDisjoint(with: stems(previous.names)) || !renumbered {
            runs[runs.count - 1].append(v)
        } else {
            runs.append([v])
        }
    }
    for run in runs {
        let members = run.compactMap { $0 }
        let latest = present[members.last!]!
        var names = [canonical(latest.names)]
        for v in members.reversed() {
            for name in present[v]!.names where !names.contains(name) { names.append(name) }
        }
        let following = versions.firstIndex(of: members.last!)! + 1
        let until = following < versions.count ? versions[following] : nil
        rows.append(Row(value: value, since: members[0], until: until, names: names, group: latest.group, label: latest.label))
        let source: Present = (names, latest.group, latest.label)
        if members[0] == "0.0.1" { modern[value] = source }
        for name in names where byAlias[name] == nil { byAlias[name] = source }
    }
}

let legacyTables: [(String, OrderedTable)] = [
    ("legacy", tsTable(arguments.via.appendingPathComponent("default.ts"))),
    ("legacyVia10", tsTable(arguments.via.appendingPathComponent("v10.ts"))),
]
struct LegacyKey: Hashable {
    let value: Int
    let version: String
}
var legacyOrder: [LegacyKey] = []
var legacyGroups: [LegacyKey: [String]] = [:]
for (version, table) in legacyTables {
    for (name, value) in table.items where !name.hasPrefix("_") {
        let key = LegacyKey(value: value, version: version)
        if legacyGroups[key] == nil { legacyOrder.append(key) }
        legacyGroups[key, default: []].append(name)
    }
}
let (legacyVial, legacySpelling, legacyAliases) = vialNames(arguments.vial, "keycodes_v5.py")
var vialLegacyNames: [Int: [String]] = [:]
for (qmkID, value) in legacyVial.items where legacySpelling[value] == qmkID {
    vialLegacyNames[value, default: []].append(qmkID)
}
for (alias, qmkID) in legacyAliases {
    if let value = legacyVial[qmkID] { vialLegacyNames[value, default: []].append(alias) }
}
struct MergedKey: Hashable {
    let value: Int
    let names: [String]
}
var mergedOrder: [MergedKey] = []
var merged: [MergedKey: [String]] = [:]
var legacyMeta: [MergedKey: Present?] = [:]
for key in legacyOrder {
    let names = legacyGroups[key]!
    let known = names + (vialLegacyNames[key.value] ?? []).filter { !names.contains($0) }
    var source: Present? = known.lazy.compactMap { byAlias[$0] }.first
    if source == nil && key.value <= 0xFF { source = modern[key.value] }
    let ordered: [String]
    if let source {
        ordered = source.names + names.filter { !source.names.contains($0) }
    } else {
        let preferred = canonical([names[0]] + names)
        ordered = [preferred] + names.filter { $0 != preferred }
    }
    let mergedKey = MergedKey(value: key.value, names: ordered)
    if merged[mergedKey] == nil { mergedOrder.append(mergedKey) }
    merged[mergedKey, default: []].append(key.version)
    legacyMeta[mergedKey] = .some(source)
}
for key in mergedOrder {
    let source = legacyMeta[key]!
    let until = merged[key]!.last == "legacyVia10" ? "0.0.1" : "legacyVia10"
    rows.append(Row(value: key.value, since: merged[key]![0], until: until, names: key.names,
                    group: source?.group ?? "quantum", label: source?.label ?? ""))
}

let sortedRows = rows.enumerated().sorted { a, b in
    let left = a.element
    let right = b.element
    if left.value != right.value { return left.value < right.value }
    let leftOrder = order.firstIndex(of: left.since)!
    let rightOrder = order.firstIndex(of: right.since)!
    if leftOrder != rightOrder { return leftOrder < rightOrder }
    if left.names[0] != right.names[0] { return precedes(left.names[0], right.names[0]) }
    return a.offset < b.offset
}.map(\.element)
let lines = sortedRows.map { row in
    let removed = row.until.map { "." + swiftVersion[$0]! } ?? ".never"
    let nameList = row.names.map(swiftString).joined(separator: ", ")
    return "        .init(\(hex4(row.value)), .\(swiftVersion[row.since]!), \(removed), [\(nameList)], \(swiftString(row.group)), \(swiftString(row.label))),"
}

var header = OrderedTable()
for found in regexMatches(#"^\s*(QK_[A-Z_]+)\s*=\s*(0x[0-9A-Fa-f]+)"#, in: read(arguments.legacyHeader), multiline: true) {
    header[found[0]] = integer(found[1])
}
var ranges: [(String, String, Int, Int)] = []
for (version, table) in legacyTables {
    for (name, value) in header.items {
        if let maximum = header["\(name)_MAX"], name != "QK_BASIC", name != "QK_UNICODE" {
            ranges.append((version, name, value, maximum))
        }
    }
    for name in ["_QK_MACRO", "_QK_KB"] {
        guard let start = table[name], let end = table["\(name)_MAX"] else { fail("no \(name) in the VIA tables") }
        ranges.append((version, String(name.dropFirst()), start, end))
    }
}
for v in versions {
    for (raw, entry) in specs[v]!["ranges"]?.object?.items ?? [] {
        guard let define = entry.object?["define"]?.string else { continue }
        let parts = raw.split(separator: "/").map { integer("0x" + $0.dropFirst($0.hasPrefix("0x") || $0.hasPrefix("0X") ? 2 : 0)) }
        guard parts.count == 2 else { fail("unreadable range \(raw)") }
        ranges.append((v, define, parts[0], parts[0] + parts[1]))
    }
}
let rangeLines = ranges.map { "        .init(.\(swiftVersion[$0.0]!), \(swiftString($0.1)), \(hex4($0.2)), \(hex4($0.3)))," }

let via: [(Int, OrderedTable)] = [(9, "default.ts"), (10, "v10.ts"), (11, "v11.ts"), (12, "v12.ts")].map {
    ($0.0, tsTable(arguments.via.appendingPathComponent($0.1)))
}
let vial = [(5, vialNames(arguments.vial, "keycodes_v5.py")), (6, vialNames(arguments.vial, "keycodes_v6.py"))]

func dictionary(_ pairs: [(String, String)]) -> String {
    "[\n" + pairs.map { "            \($0.0): \($0.1),\n" }.joined() + "        ]"
}

let deprecated = regexMatches(#"^\s*([A-Z_][A-Z0-9_]*)\s*:\s*'([^']*)'"#, in: read(arguments.via.appendingPathComponent("deprecated-keycodes.ts")), multiline: true)
let deprecatedLines = deprecated.map { "        \(swiftString($0[0])): \(swiftString($0[1]))," }
let viaLines = via.map { "        \($0.0): \(dictionary($0.1.items.map { (swiftString($0.0), hex4($0.1)) }))," }
let vialValueLines = vial.map { "        \($0.0): \(dictionary($0.1.0.items.map { (swiftString($0.0), hex4($0.1)) }))," }
let vialSpellingLines = vial.map { "        \($0.0): \(dictionary($0.1.1.sorted { $0.key < $1.key }.map { (hex4($0.key), swiftString($0.value)) }))," }
let vialAliasLines = vial.map { "        \($0.0): \(dictionary($0.1.2.map { (swiftString($0.0), swiftString($0.1)) }))," }

var swift = ["extension Qmk {", "    static let generatedEntries: [KeycodeEntry] = ["]
swift += lines
swift += ["    ]", "", "    static let generatedRanges: [KeycodeRange] = ["]
swift += rangeLines
swift += ["    ]", "}", "", "extension Via {", "    static let generatedNameTables: [Int: [String: UInt16]] = ["]
swift += viaLines
swift += ["    ]", "", "    static let generatedDeprecated: [String: String] = ["]
swift += deprecatedLines
swift += ["    ]", "}", "", "extension Vial {", "    static let generatedValues: [Int: [String: UInt16]] = ["]
swift += vialValueLines
swift += ["    ]", "", "    static let generatedSpelling: [Int: [UInt16: String]] = ["]
swift += vialSpellingLines
swift += ["    ]", "", "    static let generatedAliases: [Int: [String: String]] = ["]
swift += vialAliasLines
swift += ["    ]", "}", ""]
do {
    try FileManager.default.createDirectory(at: arguments.out.deletingLastPathComponent(), withIntermediateDirectories: true)
    try swift.joined(separator: "\n").write(to: arguments.out, atomically: false, encoding: .utf8)
} catch {
    fail("\(arguments.out.path): \(error.localizedDescription)")
}
FileHandle.standardError.write(Data("\(arguments.out.path): \(lines.count) keycodes, \(rangeLines.count) ranges\n".utf8))
