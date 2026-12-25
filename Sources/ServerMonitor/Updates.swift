import AppKit
import LOMKit

/// “Check for Updates…” and “Update Automatically at Launch”.
final class Updates: NSObject, NSMenuItemValidation {
    private static let atLaunch = "UpdateAtLaunch", previous = "UpdatedFrom"
    private let controller: MainController, updater: Updater, app = Bundle.main.bundleURL
    private let version = Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0"
    private var isWorking = false
    private var defaults: UserDefaults { .standard }

    init(_ c: MainController, feed: URL?) { controller = c; updater = feed.map { Updater(feed: $0) } ?? Updater(); super.init() }

    func start() {
        if let old = defaults.string(forKey: Self.previous) {
            defaults.removeObject(forKey: Self.previous)
            if old != version { tell("Server Monitor was updated from version \(old) to \(version).", "macOS may ask once for access to the saved LOM passwords. Click Always Allow.") }
        }
        guard defaults.bool(forKey: Self.atLaunch), !isWorking else { return }
        isWorking = true
        background({ try self.updater.latest() }) { r in
            // Without a network there is simply no update today. The menu command reports such errors.
            guard case .success(let n) = r, Updater.isNewer(n.version, than: self.version) else {
                if case .failure(let e) = r { Diagnostics.shared.log("update", e.localizedDescription) }
                self.isWorking = false
                return
            }
            self.background({ try self.updater.prepare(n, for: self.app) }) { r in
                switch r {
                case .success(let u): self.installWhenIdle(u, n.version)
                case .failure(let e): self.isWorking = false; self.tell("Version \(n.version) could not be installed.", e.localizedDescription)
                }
            }
        }
    }
    @objc func toggleAtLaunch() {
        let on = !defaults.bool(forKey: Self.atLaunch)
        defaults.set(on, forKey: Self.atLaunch)
        // Better to hear now that this copy cannot be replaced than at some later launch.
        if on { do { try Updater.checkPlace(app) } catch { tell("Updates cannot be installed here.", error.localizedDescription) } }
    }
    @objc func check() {
        guard !isWorking else { return NSSound.beep() }
        isWorking = true
        background({ try self.updater.latest() }) { r in
            self.isWorking = false
            switch r {
            case .failure(let e): self.tell("Updates could not be checked.", e.localizedDescription)
            case .success(let n) where !Updater.isNewer(n.version, than: self.version): self.tell("Version \(self.version) is the latest one.", "")
            case .success(let n): self.offer(n)
            }
        }
    }
    private func offer(_ n: Release) {
        let a = NSAlert()
        a.messageText = "Version \(n.version) is available. You have \(version)."
        a.informativeText = String(n.notes.prefix(1500))
        a.addButton(withTitle: "Install and Relaunch"); a.addButton(withTitle: "Later")
        a.beginSheetModal(for: controller.window) { r in
            guard r == .alertFirstButtonReturn, !self.isWorking else { return }
            DispatchQueue.main.async { self.install(n) }
        }
    }
    private func install(_ n: Release) {
        isWorking = true
        let a = NSAlert(), bar = NSProgressIndicator(frame: NSRect(x: 0, y: 0, width: 230, height: 20))
        var isCancelled = false
        a.messageText = "Downloading version \(n.version)…"
        bar.isIndeterminate = true; bar.startAnimation(nil)
        a.accessoryView = bar
        a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: controller.window) { r in if r == .alertFirstButtonReturn { isCancelled = true; self.isWorking = false } }
        background({ try self.updater.prepare(n, for: self.app) }) { r in
            if isCancelled { if case .success(let u) = r { try? FileManager.default.removeItem(at: u.deletingLastPathComponent().deletingLastPathComponent()) }; return }
            self.controller.window.endSheet(a.window, returnCode: .abort)
            switch r {
            case .success(let u): self.installWhenIdle(u, n.version)
            case .failure(let e): self.isWorking = false; self.tell("Version \(n.version) could not be installed.", e.localizedDescription)
            }
        }
    }
    /// Never interrupts an open dialog or an operation on a server.
    private func installWhenIdle(_ new: URL, _ v: String) {
        guard controller.isIdle else { return DispatchQueue.main.asyncAfter(deadline: .now() + 1) { self.installWhenIdle(new, v) } }
        do { try Updater.install(new, over: app) } catch {
            isWorking = false
            return tell("Version \(v) could not be installed.", error.localizedDescription)
        }
        defaults.set(version, forKey: Self.previous)
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/bin/sh")
        p.arguments = ["-c", "p=$0; a=$1; shift; while /bin/kill -0 $p 2>/dev/null; do /bin/sleep 0.2; done; exec /usr/bin/open -n \"$a\" --args \"$@\"",
                       "\(ProcessInfo.processInfo.processIdentifier)", app.path] + CommandLine.arguments.dropFirst()
        try? p.run()
        NSApp.terminate(nil)
    }
    private func background<T>(_ f: @escaping () throws -> T, _ done: @escaping (Result<T, Error>) -> Void) {
        DispatchQueue.global(qos: .utility).async { let r = Result(catching: f); DispatchQueue.main.async { done(r) } }
    }
    private func tell(_ t: String, _ m: String) {
        let a = NSAlert(); a.messageText = t; a.informativeText = m
        a.beginSheetModal(for: controller.window)
    }
    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        if i.action == #selector(toggleAtLaunch) { i.state = defaults.bool(forKey: Self.atLaunch) ? .on : .off; return true }
        return !isWorking
    }
}
