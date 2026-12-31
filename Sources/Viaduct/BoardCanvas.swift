import AppKit
import SwiftUI
import ViaductCore

struct KeyGeometry {
    let key: DefinitionKey
    let bounds: CGRect
    let first: CGRect
    let second: CGRect?

    init(_ key: DefinitionKey) {
        self.key = key
        let first = CGRect(x: 0, y: 0, width: key.width, height: key.height)
        let second = key.hasSecondRectangle
            ? CGRect(x: key.secondX, y: key.secondY, width: key.secondWidth, height: key.secondHeight) : nil
        let local = second.map { first.union($0) } ?? first
        bounds = local.offsetBy(dx: key.x, dy: key.y)
        self.first = first.offsetBy(dx: -local.minX, dy: -local.minY)
        self.second = second?.offsetBy(dx: -local.minX, dy: -local.minY)
    }

    var anchor: UnitPoint {
        UnitPoint(x: (key.rotationX - bounds.minX) / max(bounds.width, 0.001),
                  y: (key.rotationY - bounds.minY) / max(bounds.height, 0.001))
    }

    func corners() -> [CGPoint] {
        let points = [CGPoint(x: bounds.minX, y: bounds.minY), CGPoint(x: bounds.maxX, y: bounds.minY),
                      CGPoint(x: bounds.minX, y: bounds.maxY), CGPoint(x: bounds.maxX, y: bounds.maxY)]
        guard key.rotation != 0 else { return points }
        let angle = key.rotation * .pi / 180
        return points.map { point in
            let dx = point.x - key.rotationX, dy = point.y - key.rotationY
            return CGPoint(x: key.rotationX + dx * cos(angle) - dy * sin(angle),
                           y: key.rotationY + dx * sin(angle) + dy * cos(angle))
        }
    }

    var centre: CGPoint {
        let points = corners()
        return CGPoint(x: points.map(\.x).reduce(0, +) / 4, y: points.map(\.y).reduce(0, +) / 4)
    }

    static func extent(_ geometries: [KeyGeometry]) -> CGRect {
        let points = geometries.flatMap { $0.corners() }
        guard let minX = points.map(\.x).min(), let minY = points.map(\.y).min(),
              let maxX = points.map(\.x).max(), let maxY = points.map(\.y).max() else { return .zero }
        return CGRect(x: minX, y: minY, width: maxX - minX, height: maxY - minY)
    }
}

struct KeycapShape: Shape {
    let geometry: KeyGeometry
    let unit: CGFloat
    let isKnob: Bool

    func path(in rect: CGRect) -> Path {
        let gap = unit * 0.05
        let radius = unit * 0.12
        func scaled(_ r: CGRect) -> CGRect {
            CGRect(x: r.minX * unit + gap, y: r.minY * unit + gap, width: r.width * unit - 2 * gap, height: r.height * unit - 2 * gap)
        }
        if isKnob {
            let box = scaled(geometry.first)
            let side = min(box.width, box.height)
            return Path(ellipseIn: CGRect(x: box.midX - side / 2, y: box.midY - side / 2, width: side, height: side))
        }
        let first = Path(roundedRect: scaled(geometry.first), cornerRadius: radius)
        guard let second = geometry.second else { return first }
        return first.union(Path(roundedRect: scaled(second), cornerRadius: radius))
    }
}

struct KeycapView: View {
    let geometry: KeyGeometry
    let unit: CGFloat
    let legend: KeyLegend
    let isSelected: Bool
    let isKnob: Bool
    let direction: String?

    var body: some View {
        let shape = KeycapShape(geometry: geometry, unit: unit, isKnob: isKnob)
        let legendBox = CGRect(x: geometry.first.minX * unit, y: geometry.first.minY * unit,
                               width: geometry.first.width * unit, height: geometry.first.height * unit)
        ZStack(alignment: .topLeading) {
            shape.fill(isSelected ? Color.accentColor.opacity(0.18) : Color(nsColor: .controlColor))
            shape.stroke(isSelected ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: isSelected ? 2.5 : 1)
            legendView
                .frame(width: legendBox.width - unit * 0.2, height: legendBox.height - unit * 0.2)
                .offset(x: legendBox.minX + unit * 0.1, y: legendBox.minY + unit * 0.1)
        }
        .frame(width: geometry.bounds.width * unit, height: geometry.bounds.height * unit, alignment: .topLeading)
        .contentShape(shape)
    }

    private var foreground: Color {
        switch legend.tone {
        case .normal: .primary
        case .special: .primary
        case .faint: .secondary
        }
    }

    private var legendView: some View {
        VStack(spacing: 0) {
            if let direction {
                Text(direction).font(.system(size: unit * 0.16)).foregroundStyle(.secondary)
            }
            if !legend.bottom.isEmpty {
                Text(legend.top).font(.system(size: unit * 0.24))
                Text(legend.bottom).font(.system(size: unit * 0.24))
            } else {
                Text(legend.top)
                    .font(.system(size: unit * (legend.top.count > 3 ? 0.2 : 0.3), weight: legend.tone == .special ? .medium : .regular))
            }
            if !legend.caption.isEmpty {
                Text(legend.caption).font(.system(size: unit * 0.15)).foregroundStyle(.secondary).lineLimit(1)
            }
        }
        .foregroundStyle(foreground)
        .lineLimit(2)
        .minimumScaleFactor(0.5)
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

struct BoardCanvas: View {
    @AppStorage(KeyLegend.layerStyleKey) private var layerStyle = "qmk"
    @Bindable var session: BoardSession
    let host: HostLayout
    var interactive = true
    @Environment(\.undoManager) private var undoManager
    @FocusState private var focused: Bool

    private var geometries: [KeyGeometry] {
        session.placedKeys.map(KeyGeometry.init)
    }

    var body: some View {
        let _ = layerStyle
        let geometries = geometries.filter { !$0.key.decal }
        let indices = session.placedKeys.indices.filter { !session.placedKeys[$0].decal }
        let extent = KeyGeometry.extent(geometries)
        GeometryReader { proxy in
            let unit = max(24, min(72, min((proxy.size.width - 48) / max(extent.width, 1),
                                           (proxy.size.height - 48) / max(extent.height, 1))))
            ZStack(alignment: .topLeading) {
                ForEach(Array(zip(indices, geometries)), id: \.0) { index, geometry in
                    key(index: index, geometry: geometry, unit: unit)
                        .rotationEffect(.degrees(geometry.key.rotation), anchor: geometry.anchor)
                        .offset(x: (geometry.bounds.minX - extent.minX) * unit, y: (geometry.bounds.minY - extent.minY) * unit)
                }
            }
            .frame(width: extent.width * unit, height: extent.height * unit, alignment: .topLeading)
            .frame(width: proxy.size.width, height: proxy.size.height)
        }
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onKeyPress(.leftArrow) { move(dx: -1, dy: 0) }
        .onKeyPress(.rightArrow) { move(dx: 1, dy: 0) }
        .onKeyPress(.upArrow) { move(dx: 0, dy: -1) }
        .onKeyPress(.downArrow) { move(dx: 0, dy: 1) }
        .onKeyPress(.delete) {
            guard session.selectedTarget != nil else { return .ignored }
            session.assign(.no, undo: undoManager)
            return .handled
        }
        .onKeyPress(.escape) {
            session.selectedKey = nil
            return .handled
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Keyboard layer \(session.layer)")
    }

    private func legend(for key: DefinitionKey) -> (KeyLegend, String?) {
        guard let keyboard = session.keyboard, let target = session.target(of: key) else { return (KeyLegend(tone: .faint), nil) }
        let keycode = session.keycode(target) ?? .no
        let legend = KeyLegend.of(keycode, host: host, definition: keyboard.definition, version: keyboard.keycodeVersion)
        var direction: String?
        if case .knob(_, let clockwise) = target { direction = key.encoderDirection >= 0 ? (clockwise ? "↻" : "↺") : (clockwise ? "↻" : "↺") }
        return (legend, direction)
    }

    @ViewBuilder
    private func key(index: Int, geometry: KeyGeometry, unit: CGFloat) -> some View {
        let (legend, direction) = legend(for: geometry.key)
        let isKnob = geometry.key.encoderIndex >= 0 && !geometry.key.encoderPush
        let selected = session.selectedKey == index
        let keycap = KeycapView(geometry: geometry, unit: unit, legend: legend, isSelected: selected, isKnob: isKnob,
                                direction: direction)
        if interactive {
            interactions(keycap, index: index, geometry: geometry, legend: legend, selected: selected)
        } else {
            keycap
        }
    }

    private func interactions(_ keycap: KeycapView, index: Int, geometry: KeyGeometry, legend: KeyLegend,
                              selected: Bool) -> some View {
        keycap
            .onTapGesture {
                session.selectedKey = index
                session.keySelections += 1
                focused = true
            }
            .contextMenu { contextMenu(index: index) }
            .dropDestination(for: String.self) { items, _ in
                guard let text = items.first, let keyboard = session.keyboard,
                      let keycode = Qmk.parseExpression(text, version: keyboard.keycodeVersion),
                      let target = session.target(of: geometry.key) else { return false }
                session.selectedKey = index
                session.assign(keycode, to: target, undo: undoManager)
                return true
            }
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(accessibilityLabel(geometry.key, legend))
            .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
            .help(helpText(geometry.key))
    }

    private func accessibilityLabel(_ key: DefinitionKey, _ legend: KeyLegend) -> String {
        let text = [legend.top, legend.bottom, legend.caption].filter { !$0.isEmpty }.joined(separator: " ")
        if key.encoderIndex >= 0 && !key.encoderPush { return "Encoder \(key.encoderIndex): \(text)" }
        return "\(session.keyName(row: key.row, column: key.column)): \(text.isEmpty ? "none" : text)"
    }

    private func helpText(_ key: DefinitionKey) -> String {
        guard let keyboard = session.keyboard, let target = session.target(of: key), let keycode = session.keycode(target) else {
            return ""
        }
        return KeyLegend.describe(keycode, version: keyboard.keycodeVersion)
    }

    @ViewBuilder
    private func contextMenu(index: Int) -> some View {
        if let target = session.target(of: session.placedKeys[index]) {
            Button("Copy") {
                if let keycode = session.keycode(target) {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(keycode.name, forType: .string)
                }
            }
            Button("Paste") {
                if let text = NSPasteboard.general.string(forType: .string), let keyboard = session.keyboard,
                   let keycode = Qmk.parseExpression(text, version: keyboard.keycodeVersion) {
                    session.assign(keycode, to: target, undo: undoManager)
                }
            }
            Divider()
            Button("Set to Transparent") { session.assign(.transparent, to: target, undo: undoManager) }
            Button("Set to None") { session.assign(.no, to: target, undo: undoManager) }
        }
    }

    private func move(dx: CGFloat, dy: CGFloat) -> KeyPress.Result {
        let all = session.placedKeys.enumerated().filter { !$0.element.decal }.map { ($0.offset, KeyGeometry($0.element).centre) }
        guard !all.isEmpty else { return .ignored }
        guard let current = session.selectedKey, let origin = all.first(where: { $0.0 == current })?.1 else {
            session.selectedKey = all.min { ($0.1.y, $0.1.x) < ($1.1.y, $1.1.x) }?.0
            return .handled
        }
        let candidates = all.filter { candidate in
            let vx = candidate.1.x - origin.x, vy = candidate.1.y - origin.y
            return vx * dx + vy * dy > 0.3
        }
        let best = candidates.min { a, b in
            func cost(_ p: CGPoint) -> CGFloat {
                let vx = p.x - origin.x, vy = p.y - origin.y
                let along = vx * dx + vy * dy
                let across = abs(vx * dy - vy * dx)
                return along + across * 3
            }
            return cost(a.1) < cost(b.1)
        }
        if let best { session.selectedKey = best.0 }
        return .handled
    }
}
