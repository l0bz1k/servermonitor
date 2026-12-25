import AppKit
import LOMKit

/// Texts and images. A folder "Original" in the bundle, made by `scripts/build.sh --original` from Apple's program, takes precedence.
enum Assets {
    static var root: URL = Bundle.main.resourceURL ?? URL(fileURLWithPath: ".")

    private static func dict(_ n: String) -> [String: String] {
        NSDictionary(contentsOf: root.appendingPathComponent("Original/\(n)")) as? [String: String] ?? [:]
    }
    private static let localizable = dict("Localizable.strings")
    private static let responses = dict("Responses.strings")
    private static let entities: [String: String] = {
        let d = NSDictionary(contentsOf: root.appendingPathComponent("Original/PlatformHardwareManagement-IPMI.plist"))
        return d?["entity_id_vals"] as? [String: String] ?? [:]
    }()
    private static var images: [String: NSImage] = [:]

    static func loc(_ k: String) -> String { localizable[k] ?? Texts.messages[k] ?? k }
    static func response(_ k: String) -> String { responses[k] ?? (responses.isEmpty ? Texts.name(k) : k) }

    static func groupName(_ g: SensorGroup) -> String {
        let n = entities[String(format: "0x%08X", g.entityID)] ?? Texts.entities[Int(g.entityID)] ?? loc("UNKNOWN")
        return response(g.instance == 0 ? n : "\(n) \(g.instance)")
    }
    static func image(_ n: String) -> NSImage? {
        if let i = images[n] { return i }
        let i = OriginalIcons.image(n) ?? NSImage(contentsOf: root.appendingPathComponent("Original/\(n)")) ?? Drawing.image(n)
        images[n] = i
        return i
    }
    static func forgetImages() { images = [:] }
    static func blob(_ h: Health) -> NSImage? { image(["green.png", "amber.png", "red.png"][h.rawValue]) }
    static func icon(_ t: StatusType) -> NSImage? {
        let n: [StatusType: String] = [.memory: "memory", .drives: "hd", .power: "power", .network: "network",
                                       .temperature: "temp", .blowers: "fan", .security: "secure"]
        return image(n[t]! + ".png")
    }
    /// The icon on a grey disc: alone it is white and only visible on a colour.
    static func badge(_ t: StatusType) -> NSImage {
        NSImage(size: NSSize(width: 16, height: 16), flipped: false) { r in
            image("gray.png")?.draw(in: r)
            icon(t)?.draw(in: r)
            return true
        }
    }

    /// Fills templates such as "<ICON> <VALUE> volts, <STATE>".
    static func format(_ key: String, value: String = "", state: Health, stateText: String? = nil) -> NSAttributedString {
        let t = key.contains("<") ? key : loc(key)
        let words = [loc("NORMAL"), loc("WARNING"), loc("HIGH")]
        let failure = key.hasPrefix("TEMP") ? words[2] : loc("FAILURE")
        let s = NSMutableAttributedString(string: t.replacingOccurrences(of: "<VALUE>", with: value)
            .replacingOccurrences(of: "<STATE>", with: stateText ?? (state == .failure ? failure : words[state.rawValue])))
        let r = (s.string as NSString).range(of: "<ICON>")
        if r.location != NSNotFound, let img = blob(state) {
            let a = NSTextAttachment()
            a.image = img
            a.bounds = NSRect(x: 0, y: -2, width: 11, height: 11)
            s.replaceCharacters(in: r, with: NSAttributedString(attachment: a))
        }
        s.addAttribute(.font, value: Fonts.small, range: NSRange(location: 0, length: s.length))
        return s
    }

    static func number(_ v: Double, digits: Int) -> String {
        let f = NumberFormatter()
        f.numberStyle = .decimal
        f.maximumFractionDigits = digits
        return f.string(from: NSNumber(value: v)) ?? "\(v)"
    }
    static func megabytes(_ mb: UInt64) -> String {
        let v = Double(mb)
        if v >= 1024 * 1024 { return loc("RAM-TB").replacingOccurrences(of: "%@", with: number(v / 1048576, digits: 2)) }
        if v >= 1024 { return loc("RAM-GB").replacingOccurrences(of: "%@", with: number(v / 1024, digits: 2)) }
        return loc("RAM-MB").replacingOccurrences(of: "%@", with: number(v, digits: 0))
    }
    static let dateFormatter: DateFormatter = {
        let f = DateFormatter()
        f.dateStyle = .short
        f.timeStyle = .medium
        return f
    }()
}

/// The images of this program, drawn from shapes and SF Symbols.
enum Drawing {
    private static let colors: [String: NSColor] = [
        "green": NSColor(srgbRed: 0.20, green: 0.72, blue: 0.35, alpha: 1), "amber": NSColor(srgbRed: 0.96, green: 0.66, blue: 0.13, alpha: 1),
        "red": NSColor(srgbRed: 0.87, green: 0.22, blue: 0.20, alpha: 1), "gray": NSColor(srgbRed: 0.53, green: 0.55, blue: 0.58, alpha: 1)]
    /// Symbol names, the first one that this macOS has is used.
    private static let white: [String: [String]] = ["memory": ["memorychip"], "hd": ["internaldrive.fill", "internaldrive"], "power": ["bolt.fill"], "network": ["network"],
        "temp": ["thermometer"], "fan": ["fanblades.fill", "wind"], "secure": ["lock.fill"]]
    private static let tools: [String: [String]] = ["additem": ["plus.circle"], "edititem": ["pencil.circle"], "deleteitem": ["minus.circle"],
        "importitems": ["square.and.arrow.down"], "exportitems": ["square.and.arrow.up"], "mergeitems": ["arrow.triangle.merge"], "Restart": ["arrow.clockwise.circle.fill"], "ShutDown": ["power.circle.fill"]]

    static func image(_ file: String) -> NSImage? {
        let n = file.replacingOccurrences(of: ".png", with: "")
        if let c = colors[n] { return small { disc(c, $0) } }
        if n.hasPrefix("half"), let c = colors[String(n.dropFirst(4))] {
            return small { r in
                NSGraphicsContext.saveGraphicsState()
                NSBezierPath(rect: NSRect(x: 0, y: 0, width: 16, height: 8)).addClip()
                disc(c, r)
                NSGraphicsContext.restoreGraphicsState()
                c.setStroke()
                let p = NSBezierPath(ovalIn: r.insetBy(dx: 1.5, dy: 1.5)); p.lineWidth = 1; p.stroke()
            }
        }
        if let s = white[n] { return small { symbol(s, 9, .white, $0) } }
        if let s = tools[n] {
            let big = n == "Restart" || n == "ShutDown", z: CGFloat = big ? 128 : 32
            return NSImage(size: NSSize(width: z, height: z), flipped: false) { symbol(s, big ? 92 : 22, big ? .controlAccentColor : NSColor(white: 0.35, alpha: 1), $0); return true }
        }
        switch n {
        case "clear": return small { _ in }
        case "dim": return small { NSColor(white: 0, alpha: 0.35).setFill(); NSBezierPath(ovalIn: $0.insetBy(dx: 1, dy: 1)).fill() }
        case "noconnection": return small { disc(colors["gray"]!, $0); symbol(["questionmark"], 9, .white, $0) }
        case "si", "sid": return small { symbol(["lightbulb.fill"], 11, .systemBlue, $0) }
        case "sidim": return small { symbol(["lightbulb"], 11, .secondaryLabelColor, $0) }
        default: return nil
        }
    }
    private static func small(_ f: @escaping (NSRect) -> Void) -> NSImage { NSImage(size: NSSize(width: 16, height: 16), flipped: false) { f($0); return true } }
    private static func disc(_ c: NSColor, _ r: NSRect) { c.setFill(); NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill() }
    private static func symbol(_ names: [String], _ size: CGFloat, _ c: NSColor, _ r: NSRect) {
        guard let s = names.lazy.compactMap({ NSImage(systemSymbolName: $0, accessibilityDescription: nil) }).first?
            .withSymbolConfiguration(.init(pointSize: size, weight: .semibold)) else { return }
        let z = s.size, k = min(1, r.width / z.width, r.height / z.height), w = NSSize(width: z.width * k, height: z.height * k)
        let t = NSImage(size: w, flipped: false) { q in s.draw(in: q); c.set(); q.fill(using: .sourceAtop); return true }
        t.draw(in: NSRect(x: r.midX - w.width / 2, y: r.midY - w.height / 2, width: w.width, height: w.height))
    }
}

enum Fonts {
    static let small = NSFont.systemFont(ofSize: 11)
    static let smallBold = NSFont.boldSystemFont(ofSize: 11)
}

extension StatusType {
    var changeMessage: String? {
        switch self {
        case .drives: return "DRIVE-CHANGE"
        case .power: return "POWER-CHANGE"
        case .network: return "NETWORK-CHANGE"
        case .temperature: return "TEMP-CHANGE"
        case .blowers: return "FAN-CHANGE"
        case .security: return "SECURITY-CHANGE"
        case .memory: return nil
        }
    }
}
