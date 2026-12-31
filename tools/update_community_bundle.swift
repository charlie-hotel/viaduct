#!/usr/bin/env swift
import CryptoKit
import Foundation

let repository = "mymakercorner/nazg-community-definitions"
let asset = "community_definitions.tar.xz"
let root = URL(fileURLWithPath: realpath(#filePath, nil).map { String(cString: $0) } ?? #filePath)
    .deletingLastPathComponent().deletingLastPathComponent()
let pin = root.appendingPathComponent("resources/community-definitions.release")
let output = root.appendingPathComponent("Sources/Viaduct/Resources/\(asset)")

let usage = """
usage: update_community_bundle.swift [-h] [--update TAG]

Fetch the bundle of community keyboard definitions.

options:
  -h, --help    show this help message and exit
  --update TAG  pin this release first
"""

func fail(_ message: String, code: Int32 = 1) -> Never {
    fflush(stdout)
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

func hex(_ data: Data) -> String {
    SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
}

func readPin() -> (String, String) {
    guard let text = try? String(contentsOf: pin, encoding: .utf8) else {
        fail("\(pin.path): cannot be read")
    }
    var fields: [String: String] = [:]
    for line in text.split(separator: "\n", omittingEmptySubsequences: false) {
        let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
        let parts = trimmed.split(separator: " ", maxSplits: 1, omittingEmptySubsequences: false)
        let key = String(parts[0])
        if !key.isEmpty {
            fields[key] = parts.count > 1 ? parts[1].trimmingCharacters(in: .whitespacesAndNewlines) : ""
        }
    }
    guard let tag = fields["tag"], let digest = fields["sha256"] else {
        fail("\(pin.path): needs a tag and a sha256 line")
    }
    return (tag, digest)
}

func download(_ tag: String) async -> Data {
    let url = URL(string: "https://github.com/\(repository)/releases/download/\(tag)/\(asset)")!
    print("downloading \(url.absoluteString)")
    var request = URLRequest(url: url, timeoutInterval: 60)
    request.setValue("viaduct-update-community-bundle", forHTTPHeaderField: "User-Agent")
    do {
        let (data, response) = try await URLSession.shared.data(for: request)
        if let http = response as? HTTPURLResponse, !(200..<300).contains(http.statusCode) {
            fail("\(url.absoluteString): HTTP \(http.statusCode)")
        }
        return data
    } catch {
        fail("\(url.absoluteString): \(error.localizedDescription)")
    }
}

var update: String?
var arguments = Array(CommandLine.arguments.dropFirst())
while let flag = arguments.first {
    arguments.removeFirst()
    switch flag {
    case "-h", "--help":
        print(usage)
        exit(0)
    case "--update":
        guard let tag = arguments.first else { fail("\(usage)\nupdate_community_bundle.swift: error: --update needs a TAG", code: 2) }
        arguments.removeFirst()
        update = tag
    default:
        fail("\(usage)\nupdate_community_bundle.swift: error: unrecognized argument: \(flag)", code: 2)
    }
}

let tag: String
let data: Data
if let update {
    tag = update
    data = await download(tag)
    do {
        try "tag \(tag)\nsha256 \(hex(data))\n".write(to: pin, atomically: false, encoding: .utf8)
    } catch {
        fail("\(pin.path): \(error.localizedDescription)")
    }
} else {
    let (pinned, digest) = readPin()
    tag = pinned
    data = await download(tag)
    if hex(data) != digest {
        fail("the bundle is not release \(tag)'s: its SHA-256 differs from \(pin.lastPathComponent)'s")
    }
}
do {
    try FileManager.default.createDirectory(at: output.deletingLastPathComponent(), withIntermediateDirectories: true)
    try data.write(to: output)
} catch {
    fail("\(output.path): \(error.localizedDescription)")
}
print("\(output.path): release \(tag), \(String(format: "%.0f", Double(data.count) / 1024)) KB")
