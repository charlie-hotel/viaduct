#!/usr/bin/env swift
import Foundation

struct Arguments {
    let rgblight: URL
    let viaMenu: URL
    let vialrgb: URL
    let out: URL

    static let usage = """
    usage: gen_lighting.swift --rgblight RGBLIGHT --via-menu VIA_MENU --vialrgb VIALRGB --out OUT

    Generate Viaduct lighting effect tables from QMK, VIA and Vial sources.

    options:
      --rgblight RGBLIGHT  qmk_firmware quantum/rgblight/rgblight_modes.h
      --via-menu VIA_MENU  the-via/reader src/common-menus/qmk_rgb_matrix.ts
      --vialrgb VIALRGB    vial-qmk quantum/vialrgb_effects.inc
      --out OUT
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
            guard ["--rgblight", "--via-menu", "--vialrgb", "--out"].contains(flag), index + 1 < arguments.count else {
                fail("unrecognized or incomplete argument: \(flag)")
            }
            values[flag] = arguments[index + 1]
            index += 2
        }
        let missing = ["--rgblight", "--via-menu", "--vialrgb", "--out"].filter { values[$0] == nil }
        if !missing.isEmpty {
            fail("the following arguments are required: \(missing.joined(separator: ", "))")
        }
        return Arguments(
            rgblight: URL(fileURLWithPath: values["--rgblight"]!),
            viaMenu: URL(fileURLWithPath: values["--via-menu"]!),
            vialrgb: URL(fileURLWithPath: values["--vialrgb"]!),
            out: URL(fileURLWithPath: values["--out"]!)
        )
    }

    static func fail(_ message: String) -> Never {
        FileHandle.standardError.write(Data("\(usage)\ngen_lighting.swift: error: \(message)\n".utf8))
        exit(2)
    }
}

let words = ["SAT": "Saturation", "VAL": "Brightness", "RGB": "RGB"]
let phrases = [
    ("ALPHAS_MODS", "ALPHAS_AND_MODIFIERS"),
    ("UP_DOWN", "UP/DOWN"),
    ("LEFT_RIGHT", "LEFT/RIGHT"),
    ("OUT_IN", "OUT/IN"),
    ("MULTISPLASH", "MULTI_SPLASH"),
    ("MULTIWIDE", "MULTI_WIDE"),
    ("MULTICROSS", "MULTI_CROSS"),
    ("MULTINEXUS", "MULTI_NEXUS"),
]
let renamed = ["STATIC_LIGHT": "Solid Color", "STATIC_GRADIENT": "Gradient", "KNIGHT": "Knight Rider"]
let viaAliases = [
    "PINWHEEL_SAT": "BAND_PINWHEEL_SAT", "PINWHEEL_VAL": "BAND_PINWHEEL_VAL",
    "SPIRAL_SAT": "BAND_SPIRAL_SAT", "SPIRAL_VAL": "BAND_SPIRAL_VAL",
]

func matches(_ pattern: String, in text: String, multiline: Bool = false) -> [[String]] {
    let expression = try! NSRegularExpression(pattern: pattern, options: multiline ? [.anchorsMatchLines] : [])
    let source = text as NSString
    return expression.matches(in: text, range: NSRange(location: 0, length: source.length)).map { match in
        (1..<match.numberOfRanges).map { group in
            let range = match.range(at: group)
            return range.location == NSNotFound ? "" : source.substring(with: range)
        }
    }
}

func capitalized(_ text: String) -> String {
    text.prefix(1).uppercased() + text.dropFirst().lowercased()
}

func display(_ identifier: String) -> String {
    if let name = renamed[identifier] { return name }
    var text = identifier
    for (old, new) in phrases {
        text = text.replacingOccurrences(of: old, with: new)
    }
    return text.components(separatedBy: "_").map { word in
        if let name = words[word] { return name }
        if word == "AND" { return "and" }
        return word.components(separatedBy: "/").map(capitalized).joined(separator: "/")
    }.joined(separator: " ")
}

func underglow(_ header: String) -> [(String, Int, Int)] {
    var modes: [(name: String, first: Int, count: Int)] = []
    for found in matches(#"^_RGBM_(SINGLE|MULTI|TMP)_(?:STATIC|DYNAMIC)\((\w+)"#, in: header, multiline: true) {
        if found[0] == "TMP" {
            modes[modes.count - 1].count += 1
        } else {
            modes.append((found[1], 0, 1))
        }
    }
    var first = 1
    for index in modes.indices {
        modes[index].first = first
        first += modes[index].count
    }
    return modes.map { ($0.name, $0.first, $0.count) }
}

func viaIdentifier(_ name: String, known: Set<String>) -> String {
    let upper = name.uppercased().replacingOccurrences(of: ".", with: "")
    var key = upper.replacingOccurrences(of: "[^A-Z]+", with: "_", options: .regularExpression)
    key = key.trimmingCharacters(in: CharacterSet(charactersIn: "_"))
    key = ["ALL_OFF": "NONE", "BAND_SAT": "BAND_SAT"][key] ?? key
    key = viaAliases[key] ?? key
    let joined = key.replacingOccurrences(of: "MULTI_", with: "MULTI")
    if !known.contains(key) && known.contains(joined) {
        key = joined
    }
    return key
}

func jsonString(_ text: String) -> String {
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
            if scalar.value < 0x20 || scalar.value > 0x7E {
                for unit in String(scalar).utf16 {
                    out += String(format: "\\u%04x", unit)
                }
            } else {
                out.unicodeScalars.append(scalar)
            }
        }
    }
    return out + "\""
}

func read(_ url: URL) -> String {
    do {
        return try String(contentsOf: url, encoding: .utf8)
    } catch {
        FileHandle.standardError.write(Data("gen_lighting.swift: error: \(url.path): \(error.localizedDescription)\n".utf8))
        exit(1)
    }
}

let arguments = Arguments.parse(Array(CommandLine.arguments.dropFirst()))
let vial = matches(#"VIALRGB_EFFECT_(\w+)"#, in: read(arguments.vialrgb)).map { $0[0] }
let menu = read(arguments.viaMenu)
var block = Substring(menu)
guard let effect = block.range(of: "id_qmk_rgb_matrix_effect") else {
    FileHandle.standardError.write(Data("gen_lighting.swift: error: no id_qmk_rgb_matrix_effect in \(arguments.viaMenu.path)\n".utf8))
    exit(1)
}
block = block[effect.lowerBound...]
guard let options = block.range(of: "options: [") else {
    FileHandle.standardError.write(Data("gen_lighting.swift: error: no effect options in \(arguments.viaMenu.path)\n".utf8))
    exit(1)
}
block = block[options.upperBound...]
guard let close = block.firstIndex(of: "]") else {
    FileHandle.standardError.write(Data("gen_lighting.swift: error: unterminated effect options in \(arguments.viaMenu.path)\n".utf8))
    exit(1)
}
block = block[..<close]
let viaNames = matches("'([^']*)'", in: String(block)).map { $0[0] }
let known = Set(vial)
let via = viaNames.enumerated().filter { $0.offset > 0 }.map { ($0.offset, viaIdentifier($0.element, known: known)) }

var lines = ["extension Lighting {", "    static let generatedUnderglow: [(String, UInt8, UInt8)] = ["]
lines += underglow(read(arguments.rgblight)).map { "        (\(jsonString(display($0.0))), \($0.1), \($0.2))," }
lines += ["    ]", "", "    static let generatedViaRgbMatrix: [(UInt16, String, String)] = ["]
lines += via.map { "        (\($0.0), \(jsonString($0.1)), \(jsonString(display($0.1))))," }
lines += ["    ]", "", "    static let generatedVialRgb: [(UInt16, String, String)] = ["]
lines += vial.enumerated().filter { $0.offset > 0 }.map {
    "        (\($0.offset), \(jsonString($0.element)), \(jsonString(display($0.element)))),"
}
lines += ["    ]", "}", ""]
do {
    try lines.joined(separator: "\n").write(to: arguments.out, atomically: false, encoding: .utf8)
} catch {
    FileHandle.standardError.write(Data("gen_lighting.swift: error: \(arguments.out.path): \(error.localizedDescription)\n".utf8))
    exit(1)
}
