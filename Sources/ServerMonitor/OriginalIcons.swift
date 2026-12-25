import AppKit
import UniformTypeIdentifiers

/// Typing “appleseed” in the main window switches to the icons of Apple's Server Monitor and back.
/// They come from the user's own copy of that program and stay on this Mac: this program does not contain them.
final class OriginalIcons {
    private static let key = "OriginalIcons", appIcon = "ServerMonitor.icns"
    private static let names = ["green", "amber", "red", "gray", "halfgreen", "halfamber", "halfred", "clear", "dim", "noconnection", "si", "sidim", "sid", "Restart", "ShutDown",
                                "memory", "hd", "power", "network", "temp", "fan", "secure", "additem", "edititem", "deleteitem", "exportitems", "importitems", "mergeitems"].map { $0 + ".png" } + [appIcon]
    private static let folder = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Server Monitor 2027/Original Icons")
    /// Pictures for the README must not show them.
    static var isAllowed = true
    static var isOn: Bool { isAllowed && UserDefaults.standard.bool(forKey: key) }
    static func image(_ n: String) -> NSImage? { isOn ? NSImage(contentsOf: folder.appendingPathComponent(n)) : nil }

    private let controller: MainController
    /// The place of the keys counts as well as the letters, so that it works with any keyboard layout.
    private let word = Array(zip("appleseed", [0, 35, 35, 37, 14, 1, 14, 14, 2] as [UInt16]))
    private var typed: [(String, UInt16)] = []
    private var monitor: Any?

    init(_ c: MainController) {
        controller = c
        if Self.isOn { show() }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in self?.key(e); return e }
    }
    private func key(_ e: NSEvent) {
        guard e.window === controller.window, e.modifierFlags.intersection([.command, .control, .option]).isEmpty, !e.isARepeat else { return typed = [] }
        typed = (typed + [(e.charactersIgnoringModifiers?.lowercased() ?? "", e.keyCode)]).suffix(word.count)
        guard typed.count == word.count, zip(typed, word).allSatisfy({ $0.0 == String($1.0) || $0.1 == $1.1 }) else { return }
        typed = []
        DispatchQueue.main.async { self.toggle() }
    }
    private func toggle() {
        if Self.isOn { return set(false) }
        if Self.names.allSatisfy({ FileManager.default.fileExists(atPath: Self.folder.appendingPathComponent($0).path) }) { return set(true) }
        DispatchQueue.global().async {
            let l = Self.find()
            DispatchQueue.main.async { if l.contains(where: Self.take) { self.set(true) } else { self.ask() } }
        }
    }
    private func set(_ on: Bool) { UserDefaults.standard.set(on, forKey: Self.key); show() }
    private func show() {
        NSApp.applicationIconImage = Self.image(Self.appIcon)
        controller.reloadImages()
    }
    private func ask() {
        let p = NSOpenPanel()
        p.message = "Choose your copy of Apple's Server Monitor. Its icons are copied for this Mac only."
        p.allowedContentTypes = [.application]
        p.beginSheetModal(for: controller.window) { r in
            guard r == .OK, let u = p.url else { return }
            if Self.take(u) { return self.set(true) }
            let a = NSAlert(); a.messageText = "This is not Apple's Server Monitor."
            DispatchQueue.main.async { a.beginSheetModal(for: self.controller.window) }
        }
    }
    private static func find() -> [URL] {
        let p = Process(), o = Pipe()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/mdfind")
        p.arguments = ["kMDItemCFBundleIdentifier == 'com.apple.servermonitor'"]
        p.standardOutput = o; p.standardError = FileHandle.nullDevice
        guard (try? p.run()) != nil else { return [] }
        let d = o.fileHandleForReading.readDataToEndOfFile()
        return String(decoding: d, as: UTF8.self).split(separator: "\n").map { URL(fileURLWithPath: String($0)) }.filter { !$0.path.contains("/.Trash/") }
    }
    private static func take(_ app: URL) -> Bool {
        let f = FileManager.default, r = app.appendingPathComponent("Contents/Resources")
        guard Bundle(url: app)?.bundleIdentifier == "com.apple.servermonitor", names.allSatisfy({ f.fileExists(atPath: r.appendingPathComponent($0).path) }) else { return false }
        do {
            try? f.removeItem(at: folder)
            try f.createDirectory(at: folder, withIntermediateDirectories: true)
            for n in names { try f.copyItem(at: r.appendingPathComponent(n), to: folder.appendingPathComponent(n)) }
            return true
        } catch { try? f.removeItem(at: folder); return false }
    }
}
