import Foundation

enum KeyLayoutReader {
    private static let alignments: [[Int]] = [
        [0, 6, 2, 8, 9, 11, 3, 5, 1, 4, 7, 10],
        [1, 7, -1, -1, 9, 11, 4, -1, -1, -1, -1, 10],
        [3, -1, 5, -1, 9, 11, -1, -1, 4, -1, -1, 10],
        [4, -1, -1, -1, 9, 11, -1, -1, -1, -1, -1, 10],
        [0, 6, 2, 8, 10, -1, 3, 5, 1, 4, 7, -1],
        [1, 7, -1, -1, 10, -1, 4, -1, -1, -1, -1, -1],
        [3, -1, 5, -1, 10, -1, -1, -1, 4, -1, -1, -1],
        [4, -1, -1, -1, 10, -1, -1, -1, -1, -1, -1, -1],
    ]

    private struct Pen {
        var x = 0.0
        var y = 0.0
        var width = 1.0
        var height = 1.0
        var secondX = 0.0
        var secondY = 0.0
        var secondWidth: Double?
        var secondHeight: Double?
        var rotation = 0.0
        var originX = 0.0
        var originY = 0.0
        var align = 4
        var decal = false
    }

    static func place(_ labels: [String], align: Int) -> [String] {
        var placed = [String](repeating: "", count: 12)
        let map = alignments[(0..<alignments.count).contains(align) ? align : 4]
        for (index, label) in labels.prefix(12).enumerated() where map[index] >= 0 {
            placed[map[index]] = label.trimmingCharacters(in: .whitespaces)
        }
        return placed
    }

    static func pair(_ text: String) -> (Int, Int)? {
        let parts = text.split(whereSeparator: { $0 == "," || $0 == "，" }).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2, let first = Int(parts[0]), let second = Int(parts[1]) else { return nil }
        return (first, second)
    }

    static func read(_ rows: [JSONTree]) throws -> [DefinitionKey] {
        var pen = Pen()
        var keys: [DefinitionKey] = []
        for row in rows {
            guard let items = row.listValue else { continue }
            for item in items {
                if let text = item.stringValue {
                    if var key = key(from: place(text.components(separatedBy: "\n"), align: pen.align), decal: pen.decal) {
                        key.x = pen.x
                        key.y = pen.y
                        key.width = pen.width
                        key.height = pen.height
                        if let secondWidth = pen.secondWidth, let secondHeight = pen.secondHeight,
                           pen.secondX != 0 || pen.secondY != 0 || secondWidth != pen.width || secondHeight != pen.height {
                            key.secondX = pen.secondX
                            key.secondY = pen.secondY
                            key.secondWidth = secondWidth
                            key.secondHeight = secondHeight
                        }
                        key.rotation = pen.rotation
                        key.rotationX = pen.originX
                        key.rotationY = pen.originY
                        keys.append(key)
                    }
                    pen.x += pen.width
                    pen.width = 1
                    pen.height = 1
                    pen.secondX = 0
                    pen.secondY = 0
                    pen.secondWidth = nil
                    pen.secondHeight = nil
                    pen.decal = false
                } else if item.isMap {
                    func number(_ name: String) -> Double? { item[name]?.doubleValue }
                    if let rotation = number("r") { pen.rotation = rotation }
                    if let originX = number("rx") {
                        pen.originX = originX
                        pen.x = originX
                        pen.y = pen.originY
                    }
                    if let originY = number("ry") {
                        pen.originY = originY
                        pen.x = pen.originX
                        pen.y = originY
                    }
                    if let align = item["a"]?.intValue { pen.align = Int(align) }
                    if let step = number("x") { pen.x += step }
                    if let step = number("y") { pen.y += step }
                    if let width = number("w") { pen.width = width }
                    if let height = number("h") { pen.height = height }
                    if let value = number("x2") { pen.secondX = value }
                    if let value = number("y2") { pen.secondY = value }
                    if let value = number("w2") { pen.secondWidth = value }
                    if let value = number("h2") { pen.secondHeight = value }
                    if let decal = item["d"]?.boolValue { pen.decal = decal }
                }
            }
            pen.y += 1
            pen.x = pen.originX
            pen.width = 1
            pen.height = 1
            pen.secondX = 0
            pen.secondY = 0
            pen.secondWidth = nil
            pen.secondHeight = nil
            pen.decal = false
        }
        return keys
    }

    private static func key(from labels: [String], decal: Bool) -> DefinitionKey? {
        var key = DefinitionKey()
        key.decal = decal
        let marker = labels[4]
        if decal {
            key.row = 0
            key.column = 0
        } else if marker == "e", let (index, direction) = pair(labels[0]), direction == 0 || direction == 1 {
            key.encoderIndex = index
            key.encoderDirection = direction
        } else if marker.count > 1, marker.first == "e" || marker.first == "E", let index = Int(marker.dropFirst()) {
            key.encoderIndex = index
            if let (row, column) = pair(labels[0]) {
                key.row = UInt8(clamping: row)
                key.column = UInt8(clamping: column)
                key.encoderPush = true
            }
        } else if let (row, column) = pair(labels[0]) {
            key.row = UInt8(clamping: row)
            key.column = UInt8(clamping: column)
        } else {
            return nil
        }
        if let (group, option) = pair(labels[8]) {
            key.layoutIndex = group
            key.layoutOption = option
        }
        return key
    }

    private static func corner(_ key: DefinitionKey) -> (x: Double, y: Double) {
        guard key.hasSecondRectangle else { return (key.x, key.y) }
        let secondFirst = key.secondY == 0 ? key.secondX < 0 : key.secondY < 0
        return secondFirst ? (key.x + key.secondX, key.y + key.secondY) : (key.x, key.y)
    }

    private static func anchor(_ keys: [DefinitionKey]) -> (x: Double, y: Double)? {
        keys.map(corner).min { ($0.y, $0.x) < ($1.y, $1.x) }
    }

    static func optionShifts(_ keys: [DefinitionKey]) -> [String: (Double, Double)] {
        var offsets: [String: (Double, Double)] = [:]
        let groups = Dictionary(grouping: keys.filter { $0.layoutIndex >= 0 }, by: \.layoutIndex)
        for (group, members) in groups {
            guard let base = anchor(members.filter { $0.layoutOption == 0 }) else { continue }
            for (option, choice) in Dictionary(grouping: members, by: \.layoutOption) where option != 0 {
                if let other = anchor(choice) { offsets["\(group),\(option)"] = (other.x - base.x, other.y - base.y) }
            }
        }
        return offsets
    }
}
