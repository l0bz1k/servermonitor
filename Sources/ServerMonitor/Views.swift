import AppKit
import LOMKit

func label(_ t: String, _ f: NSRect, size: CGFloat = 11, align: NSTextAlignment = .left) -> NSTextField {
    let l = NSTextField(labelWithString: t)
    l.frame = f
    l.font = .systemFont(ofSize: size)
    l.alignment = align
    l.lineBreakMode = .byTruncatingTail
    return l
}
func button(_ t: String, _ f: NSRect, _ target: AnyObject?, _ a: Selector, size: CGFloat = 11) -> NSButton {
    let b = NSButton(title: t, target: target, action: a)
    b.frame = f
    b.font = .systemFont(ofSize: size)
    if size <= 11 { b.controlSize = .small }
    return b
}
func popup(_ f: NSRect, _ target: AnyObject?, _ a: Selector?, size: CGFloat = 11) -> NSPopUpButton {
    let p = NSPopUpButton(frame: f, pullsDown: false)
    p.font = .systemFont(ofSize: size)
    if size <= 11 { p.controlSize = .small }
    p.target = target
    p.action = a
    return p
}

/// Replacement for the deprecated NSForm: right-aligned titles, values beside them.
final class FormView: NSView {
    typealias Row = (title: String, value: NSAttributedString)
    private let rowHeight: CGFloat
    private var fields: [(NSTextField, NSTextField)] = []
    init(_ f: NSRect, rowHeight: CGFloat = 14) { self.rowHeight = rowHeight; super.init(frame: f) }
    required init?(coder: NSCoder) { fatalError() }
    override var isFlipped: Bool { true }

    static func plain(_ s: String?) -> NSAttributedString {
        NSAttributedString(string: s.flatMap { $0.isEmpty ? nil : $0 } ?? Assets.loc("UNKNOWN"), attributes: [.font: Fonts.small])
    }
    func set(_ rows: [Row]) {
        while fields.count < rows.count {
            let t = label("", .zero, align: .right), v = label("", .zero)
            v.isSelectable = true
            addSubview(t); addSubview(v)
            fields.append((t, v))
        }
        let titleWidth = ceil(rows.map { ($0.title as NSString).size(withAttributes: [.font: Fonts.small]).width }.max() ?? 0) + 5
        let h = rows.isEmpty ? rowHeight : min(rowHeight, bounds.height / CGFloat(rows.count))
        for (i, (t, v)) in fields.enumerated() {
            (t.isHidden, v.isHidden) = (i >= rows.count, i >= rows.count)
            guard i < rows.count else { continue }
            if t.stringValue != rows[i].title { t.stringValue = rows[i].title }
            if v.attributedStringValue != rows[i].value { v.attributedStringValue = rows[i].value }
            t.frame = NSRect(x: 0, y: CGFloat(i) * h, width: titleWidth, height: 14)
            v.frame = NSRect(x: titleWidth + 2, y: CGFloat(i) * h, width: max(20, bounds.width - titleWidth - 2), height: 14)
        }
    }
}

/// The two status columns of the server list.
final class OverallView: NSView {
    weak var server: ServerModel?
    override func draw(_ r: NSRect) {
        guard let s = server else { return }
        let n: String
        switch (s.health, s.snapshot?.poweredOn ?? false) {
        case (nil, _): n = "gray.png"
        case (.normal, true): n = "green.png"
        case (.warning, true): n = "amber.png"
        case (.failure, true): n = "red.png"
        case (.normal, false): n = "halfgreen.png"
        case (.warning, false): n = "halfamber.png"
        case (.failure, false): n = "halfred.png"
        }
        Assets.image(n)?.draw(in: NSRect(x: 0, y: floor((bounds.height - 16) / 2), width: 16, height: 16))
    }
}

final class SummaryView: NSView {
    static var blinkOn = true
    static let icon: CGFloat = 16
    weak var server: ServerModel?
    var showDetailed = false, problemsOnly = false, selected = false
    var pressed: (StatusType, Int)?
    /// index 0: the whole category, 1…n: one device.
    var onClick: ((StatusType, Int) -> Void)?
    private var hit: [(NSRect, StatusType, Int)] = []
    override var isFlipped: Bool { false }

    private func layoutIcons() -> [(NSRect, StatusType, Int)] {
        guard let s = server, s.isConnected, let snap = s.snapshot else { return [] }
        let y = floor((bounds.height - Self.icon) / 2)
        var x: CGFloat = 2, out: [(NSRect, StatusType, Int)] = []
        if snap.serviceLED { x += Self.icon + 6 }
        for t in StatusType.allCases {
            let states = snap.states(t)
            guard let worst = states.max(), !(problemsOnly && worst == .normal) else { continue }
            for i in 0...(showDetailed ? states.count : 0) {
                if i > 0, problemsOnly, states[i - 1] == .normal { continue }
                out.append((NSRect(x: x, y: y, width: Self.icon, height: Self.icon), t, i))
                x += Self.icon + 2
            }
            x += 6
        }
        return out
    }
    static func width(_ s: ServerModel, detailed: Bool) -> CGFloat {
        guard s.isConnected, let n = s.snapshot else { return 200 }
        return StatusType.allCases.reduce(28) { w, t in
            let c = n.states(t).count
            return c == 0 ? w : w + CGFloat(1 + (detailed ? c : 0)) * 18 + 6
        }
    }

    override func draw(_ dirty: NSRect) {
        guard let s = server else { return }
        hit = layoutIcons()
        let y = floor((bounds.height - Self.icon) / 2)
        // White text only on the dark selection of an active list.
        let onDark = selected && (superview as? NSTableRowView)?.isEmphasized == true
        func text(_ t: String, _ x: CGFloat) {
            t.draw(at: NSPoint(x: x, y: y + 1), withAttributes: [.font: Fonts.small, .foregroundColor: onDark ? NSColor.alternateSelectedControlTextColor : .labelColor])
        }
        guard s.isConnected, let snap = s.snapshot else {
            Assets.image("noconnection.png")?.draw(in: NSRect(x: 2, y: y, width: 16, height: 16))
            text(s.problemText, 22)
            return
        }
        if snap.serviceLED { Assets.image("sid.png")?.draw(in: NSRect(x: 2, y: y, width: 16, height: 16)) }
        if !snap.poweredOn { return text(Assets.loc("SHUTDWN-IMMEDIATE-SUCCESS"), snap.serviceLED ? 24 : 4) }
        for (r, t, i) in hit {
            let states = snap.states(t)
            let state = i == 0 ? states.max()! : states[i - 1]
            let img: NSImage?
            if i == 0 && showDetailed { img = Assets.image("gray.png") }
            else if state == .failure { img = Assets.image(Self.blinkOn ? "red.png" : "clear.png") }
            else { img = Assets.blob(state) }
            img?.draw(in: r)
            if let p = pressed, p == (t, i) { Assets.image("dim.png")?.draw(in: r) }
            if i == 0 { Assets.icon(t)?.draw(in: r) } else if states.count > 1 {
                let a: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 9), .foregroundColor: NSColor.black]
                let n = "\(i)" as NSString, z = n.size(withAttributes: a)
                n.draw(at: NSPoint(x: r.midX - z.width / 2, y: r.midY - z.height / 2), withAttributes: a)
            }
        }
    }

    // The original lets you press and drag across the icons to scan devices.
    private func track(_ e: NSEvent) {
        let p = convert(e.locationInWindow, from: nil)
        guard let h = hit.first(where: { $0.0.insetBy(dx: -1, dy: -3).contains(p) }) else { return }
        if pressed == nil || pressed! != (h.1, h.2) { pressed = (h.1, h.2); needsDisplay = true; onClick?(h.1, h.2) }
    }
    override func mouseDown(with e: NSEvent) {
        super.mouseDown(with: e)      // lets the table select the row
        pressed = nil
        track(e)
        while let n = window?.nextEvent(matching: [.leftMouseDragged, .leftMouseUp]), n.type != .leftMouseUp { track(n) }
        pressed = nil
        needsDisplay = true
    }
    override func hitTest(_ p: NSPoint) -> NSView? {
        let q = convert(p, from: superview)
        return layoutIcons().contains { $0.0.insetBy(dx: -1, dy: -3).contains(q) } ? self : nil
    }
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// History graph with the original's colors and geometry: one sample every 10 points, newest on the right.
final class GraphView: NSView {
    enum Unit { case celsius, fahrenheit, rpm, volts, amps, watts }
    struct Content { var values: [Double]; var unit: Unit; var lowFailure, lowWarning, target, highWarning, highFailure: Double? }
    var content: Content? { didSet { needsDisplay = true } }

    private func gray(_ v: CGFloat) -> NSColor { NSColor(deviceRed: v, green: v, blue: v, alpha: 1) }
    private let attributes: [NSAttributedString.Key: Any] = [.font: NSFont.systemFont(ofSize: 10), .foregroundColor: NSColor.black]

    private func string(_ v: Double, _ u: Unit) -> String {
        func f(_ k: String, _ v: Double, _ d: Int) -> String { Assets.loc(k).replacingOccurrences(of: "%@", with: Assets.number(v, digits: d)) }
        switch u {
        case .celsius: return f("GRAPH-TEMP-C", v, 0)
        case .fahrenheit: return f("GRAPH-TEMP-F", v * 9 / 5 + 32, 0)
        case .rpm: return f("GRAPH-FAN-RPM", v, 0)
        case .volts: return f("GRAPH-VOLTS-V", v, 2)
        case .amps: return f("GRAPH-VOLTS-A", v, 2)
        case .watts: return f("GRAPH-VOLTS-W", v, 2)
        }
    }

    override func draw(_ dirty: NSRect) {
        gray(0.96).setFill(); bounds.fill()
        gray(0.65).setStroke(); NSBezierPath(rect: bounds.insetBy(dx: 0.5, dy: 0.5)).stroke()
        guard let c = content, !c.values.isEmpty else { return }
        let limits = [c.lowFailure, c.lowWarning, c.highWarning, c.highFailure].compactMap { $0 }
        var low: Double, high: Double, step: Double
        switch c.unit {
        case .celsius, .fahrenheit:
            low = 10; high = max(40, limits.filter { $0 > 10 }.max() ?? 40); step = c.unit == .celsius ? 10 : 50 / 9
        case .rpm: low = min(1000, limits.min() ?? 1000); high = max(5000, c.highWarning ?? 0 > 10_000 ? 5000 : limits.max() ?? 5000); step = 1000
        default: low = limits.min() ?? 0; high = limits.max() ?? 0; step = 0
        }
        low = min(low, c.values.min()!); high = max(high, c.values.max()!)
        if high <= low { high = low + max(1, abs(low) * 0.25) } else if limits.isEmpty, step == 0 { high *= 1.25 }
        if c.unit == .rpm, high > 5000 { high = (high / 1000).rounded(.up) * 1000 }
        if step == 0 { step = (high - low) / 10 }

        let right: CGFloat = c.unit == .rpm ? 70 : 58, plot = NSRect(x: 8, y: 8, width: bounds.width - 8 - right, height: bounds.height - 16)
        func y(_ v: Double) -> CGFloat { plot.minY + plot.height * CGFloat((v - low) / (high - low)) }
        NSColor.white.setFill(); plot.fill()
        NSBezierPath.defaultLineWidth = 1
        gray(0.85).setStroke()
        var x = plot.maxX
        while x >= plot.minX { NSBezierPath.strokeLine(from: NSPoint(x: floor(x) - 0.5, y: plot.minY), to: NSPoint(x: floor(x) - 0.5, y: plot.maxY)); x -= 10 }
        var g = low
        while g <= high { let q = floor(y(g)) + 0.5; NSBezierPath.strokeLine(from: NSPoint(x: plot.minX, y: q), to: NSPoint(x: plot.maxX, y: q)); g += step }
        func text(_ v: Double, at q: CGFloat) { (string(v, c.unit) as NSString).draw(at: NSPoint(x: plot.maxX + 6, y: q - 6), withAttributes: attributes) }
        for v in [low, high] { gray(0.65).setStroke(); let q = floor(y(v)) + 0.5; NSBezierPath.strokeLine(from: NSPoint(x: plot.minX, y: q), to: NSPoint(x: plot.maxX + 4, y: q)); text(v, at: min(max(q, 10), bounds.height - 10)) }
        if let t = c.target, t > low, t < high { gray(0.65).setStroke(); let q = floor(y(t)) + 0.5; NSBezierPath.strokeLine(from: NSPoint(x: plot.minX, y: q), to: NSPoint(x: plot.maxX + 4, y: q)) }
        for (v, h) in [(c.lowFailure, Health.failure), (c.highFailure, .failure), (c.lowWarning, .warning), (c.highWarning, .warning)] {
            guard let v, v >= low, v <= high else { continue }
            (h == .failure ? NSColor(deviceRed: 0.9, green: 0, blue: 0, alpha: 1) : NSColor(deviceRed: 1, green: 0.64, blue: 0, alpha: 1)).setStroke()
            let p = NSBezierPath(), q = floor(y(v)) + 0.5
            p.setLineDash([4, 4], count: 2, phase: 0)
            p.move(to: NSPoint(x: plot.minX, y: q)); p.line(to: NSPoint(x: plot.maxX, y: q)); p.stroke()
        }
        NSGraphicsContext.saveGraphicsState()
        NSBezierPath(rect: plot.insetBy(dx: 0, dy: -2)).addClip()
        let line = NSBezierPath()
        for (i, v) in c.values.reversed().enumerated() {
            let p = NSPoint(x: plot.maxX - 1 - CGFloat(i) * 10, y: y(v))
            if i == 0 { line.move(to: p) } else { line.line(to: p) }
        }
        NSColor(deviceRed: 0.25, green: 0.25, blue: 0.35, alpha: 1).setStroke()
        line.lineWidth = 2
        if c.values.count > 1 { line.stroke() } else { NSBezierPath(ovalIn: NSRect(x: plot.maxX - 3, y: y(c.values[0]) - 2, width: 4, height: 4)).stroke() }
        NSGraphicsContext.restoreGraphicsState()
        // Current value in a small box beside its position.
        let s = string(c.values.last!, c.unit) as NSString, z = s.size(withAttributes: attributes)
        let q = min(max(y(c.values.last!) - z.height / 2, 1), bounds.height - z.height - 1)
        let box = NSRect(x: plot.maxX + 3, y: q, width: z.width + 6, height: z.height)
        NSColor.white.setFill(); box.fill()
        gray(0.65).setStroke(); NSBezierPath(rect: box.insetBy(dx: 0.5, dy: 0.5)).stroke()
        s.draw(at: NSPoint(x: box.minX + 3, y: q), withAttributes: attributes)
    }
}
