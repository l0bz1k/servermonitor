import AppKit
import LOMKit

class SheetController: NSObject {
    let window: NSWindow
    private(set) var okButton, cancelButton: NSButton!
    var view: NSView { window.contentView! }
    init(size: NSSize) {
        window = NSWindow(contentRect: NSRect(origin: .zero, size: size), styleMask: [.titled], backing: .buffered, defer: false)
        window.appearance = NSAppearance(named: .aqua)
        window.isReleasedWhenClosed = false
        super.init()
        let ok = button("OK", NSRect(x: size.width - 98, y: 13, width: 84, height: 32), self, #selector(okAction), size: 13)
        ok.keyEquivalent = "\r"
        let cancel = button("Cancel", NSRect(x: size.width - 182, y: 13, width: 84, height: 32), self, #selector(cancelAction), size: 13)
        cancel.keyEquivalent = "\u{1b}"
        view.addSubview(cancel); view.addSubview(ok)
        (okButton, cancelButton) = (ok, cancel)
    }
    @objc func okAction() {}
    @objc func cancelAction() { close() }
    func close() { window.sheetParent?.endSheet(window) ?? window.close() }
    func field(_ f: NSRect, secure: Bool = false) -> NSTextField {
        let t = secure ? NSSecureTextField(frame: f) : NSTextField(frame: f)
        t.font = .systemFont(ofSize: 13)
        view.addSubview(t)
        return t
    }
    func complain(_ t: String, _ m: String) {
        let a = NSAlert(); a.messageText = t; a.informativeText = m
        a.beginSheetModal(for: window)
    }
}

/// Add Server / Edit Server. Frames follow ServerBrowser.nib.
final class ServerSheet: SheetController, NSTextFieldDelegate {
    private let monitor: Monitor, server: ServerModel?, done: ([ServerConfig], String) -> Void
    private var address, user, password, group: NSTextField!
    private var save: NSButton!, schedule: NSPopUpButton!
    private var disclosure: NSButton?, browser: ServerBrowserView?

    init(monitor: Monitor, server: ServerModel?, done: @escaping ([ServerConfig], String) -> Void) {
        (self.monitor, self.server, self.done) = (monitor, server, done)
        super.init(size: NSSize(width: 600, height: 261))
        func l(_ t: String, _ y: CGFloat) { view.addSubview(label(t, NSRect(x: 20, y: y, width: 160, height: 17), size: 13, align: .right)) }
        l("Server Address:", 221); l("Name:", 157); l("Password:", 127); l("Update every:", 61)
        address = field(NSRect(x: 185, y: 219, width: 338, height: 22))
        view.addSubview(label("Example: 128.1.2.3 or server.domain.com", NSRect(x: 185, y: 197, width: 340, height: 14)))
        user = field(NSRect(x: 185, y: 155, width: 209, height: 22))
        password = field(NSRect(x: 185, y: 125, width: 209, height: 22), secure: true)
        save = NSButton(checkboxWithTitle: "Save password in my keychain", target: nil, action: nil)
        save.frame = NSRect(x: 183, y: 101, width: 260, height: 18)
        view.addSubview(save)
        schedule = popup(NSRect(x: 182, y: 55, width: 127, height: 26), nil, nil, size: 13)
        MainController.fillSchedule(schedule)
        view.addSubview(schedule)
        view.addSubview(label("Group:", NSRect(x: 320, y: 61, width: 60, height: 17), size: 13, align: .right))
        group = field(NSRect(x: 385, y: 58, width: 138, height: 22))
        group.placeholderString = "optional"
        address.stringValue = server?.config.address ?? ""
        user.stringValue = server?.config.user ?? Assets.loc("NEW_ACCOUNT")
        password.stringValue = server?.password ?? ""
        group.stringValue = server?.config.group ?? ""
        save.state = server?.config.savePassword ?? true ? .on : .off
        schedule.selectItem(withTag: server?.config.frequency ?? 10)
        window.initialFirstResponder = address
        [address, user, password, group].enumerated().forEach { i, f in f!.nextKeyView = [user, password, group, address][i] }
        guard server == nil else { return }
        let d = NSButton(frame: NSRect(x: 18, y: 19, width: 17, height: 17))
        d.setButtonType(.pushOnPushOff); d.bezelStyle = .disclosure; d.title = ""; d.target = self; d.action = #selector(toggleBrowser)
        d.setAccessibilityLabel("Available Servers")
        view.addSubview(d)
        view.addSubview(label("Available Servers", NSRect(x: 38, y: 21, width: 140, height: 14)))
        disclosure = d
        address.delegate = self
        // Everything keeps its distance to the upper edge while the window grows downwards.
        view.subviews.forEach { $0.autoresizingMask = [.minYMargin] }
    }

    @objc private func toggleBrowser() { showBrowser(disclosure?.state == .on) }
    func showBrowser(_ on: Bool) {
        guard let d = disclosure, on != (browser != nil) else { return }
        d.state = on ? .on : .off
        browser?.stop()
        browser?.removeFromSuperview()
        browser = nil
        let h: CGFloat = 290
        var f = window.frame
        f.size.height += on ? h : -h; f.origin.y -= on ? h : -h
        window.setFrame(f, display: true, animate: window.isVisible)
        guard on else { return }
        let b = ServerBrowserView(frame: NSRect(x: 0, y: 0, width: 600, height: h), monitor: monitor) { [weak self] list in
            self?.address.stringValue = list.joined(separator: ", ")
        }
        view.addSubview(b)
        browser = b
        window.makeFirstResponder(b.subnet)
    }
    var browserForSnapshots: ServerBrowserView? { browser }
    func controlTextDidChange(_ n: Notification) { browser?.deselect() }
    override func close() { browser?.stop(); super.close() }

    override func okAction() {
        // Several addresses can be chosen in Available Servers. They share the account.
        let list = address.stringValue.split(whereSeparator: { $0 == "," || $0.isWhitespace }).map(String.init), u = user.stringValue.trimmingCharacters(in: .whitespaces)
        guard !list.isEmpty, !u.isEmpty else { return complain(Assets.loc("INVALID_USER_SERVER"), Assets.loc("INVALID_USER_SERVER_INSTRUCT")) }
        guard list.allSatisfy(IPMITool.isValidHost), server == nil || list.count == 1 else { return complain(Assets.loc("INVALID_FORMATTED_IP"), "Enter an IP address or a host name.") }
        guard u.utf8.count <= 16 else { return complain(Assets.loc("INVALID_USERNAME_LENGTH"), Assets.loc("INVALID_USERNAME_LENGTH_INSTRUCT")) }
        guard password.stringValue.utf8.count <= 20 else { return complain(Assets.loc("INVALID_PASSWORD_LENGTH"), Assets.loc("INVALID_PASSWORD_LENGTH_INSTRUCT")) }
        guard !list.contains(where: { monitor.contains($0, except: server) }), Set(list.map { $0.lowercased() }).count == list.count else { return complain(Assets.loc("ITEM-DUP-TITLE"), Assets.loc("ITEM-DUP-MSG")) }
        close()
        done(list.map { ServerConfig(id: server?.config.id ?? UUID(), address: $0, user: u, group: group.stringValue.trimmingCharacters(in: .whitespaces),
                                     frequency: schedule.selectedTag(), savePassword: save.state == .on) }, password.stringValue)
    }
}

/// Available Servers: LOMs that announce themselves with Bonjour in the own subnet, as in the original,
/// and LOMs found by scanning any subnet the user enters.
final class ServerBrowserView: NSView, NSTableViewDataSource, NSTableViewDelegate, NetServiceBrowserDelegate, NetServiceDelegate {
    private struct Found { let ip: String; var name = "", host = "" }
    private static let lastSubnet = "LastScannedSubnet"
    private let monitor: Monitor, chosen: ([String]) -> Void
    let subnet = NSComboBox(frame: NSRect(x: 72, y: 255, width: 300, height: 26))
    private let table = NSTableView(), status = label("", NSRect(x: 72, y: 236, width: 508, height: 14)), bar = NSProgressIndicator(frame: NSRect(x: 466, y: 259, width: 114, height: 16))
    private var scanButton: NSButton!
    private var found: [Found] = [], scanner: LOMScanner?
    private let bonjour = NetServiceBrowser()
    private var resolving: [NetService] = [], isSelecting = false

    init(frame: NSRect, monitor: Monitor, chosen: @escaping ([String]) -> Void) {
        (self.monitor, self.chosen) = (monitor, chosen)
        super.init(frame: frame)
        addSubview(label("Subnet:", NSRect(x: 14, y: 261, width: 54, height: 14), align: .right))
        subnet.font = Fonts.small; subnet.controlSize = .small
        subnet.placeholderString = "192.168.10.0/24 or 192.168.10.30-60"
        subnet.completes = false
        var known = monitor.isMock ? ["10.0.0.0/24"] : AddressRange.own()
        if !monitor.isMock, let l = UserDefaults.standard.string(forKey: Self.lastSubnet) { known.removeAll { $0 == l }; known.insert(l, at: 0) }
        // Networks of the servers in the list are the most likely places for more of them.
        for s in monitor.servers { if let a = IPv4(s.config.address) { let t = "\(a.bytes[0]).\(a.bytes[1]).\(a.bytes[2]).0/24"; if !known.contains(t) { known.append(t) } } }
        subnet.addItems(withObjectValues: known)
        // Left empty, so that the example of the syntax can be read. Known subnets are in the menu.
        subnet.target = self; subnet.action = #selector(entered)
        addSubview(subnet)
        scanButton = button("Scan", NSRect(x: 376, y: 252, width: 84, height: 28), self, #selector(scan))
        addSubview(scanButton)
        bar.isIndeterminate = false; bar.minValue = 0; bar.maxValue = 1; bar.controlSize = .small; bar.isHidden = true
        addSubview(bar); addSubview(status)
        let s = NSScrollView(frame: NSRect(x: 20, y: 20, width: 560, height: 208))
        s.borderType = .bezelBorder; s.hasVerticalScroller = true
        for (id, t, w) in [("ip", "IP Address", 120.0), ("name", "Name", 180), ("host", "Host", 220)] {
            let c = NSTableColumn(identifier: .init(id)); c.title = t; c.width = w
            table.addTableColumn(c)
        }
        table.rowHeight = 17; table.style = .plain; table.allowsMultipleSelection = true; table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self; table.delegate = self
        s.documentView = table
        addSubview(s)
        idle()
        guard !monitor.isMock || monitor.resolvesNames else { return }
        bonjour.delegate = self
        bonjour.searchForServices(ofType: "_xservelom._udp", inDomain: "")
    }
    required init?(coder: NSCoder) { fatalError() }
    private func idle() { status.stringValue = "Enter a subnet or choose one from the menu, then click Scan. No password is needed." }
    func stop() { scanner?.stop(); scanner = nil; bonjour.stop(); resolving.forEach { $0.stop() }; resolving = [] }
    func deselect() { isSelecting = true; table.deselectAll(nil); isSelecting = false }

    // MARK: Scan

    /// The combo box sends its action also when an entry is chosen; only Return starts a scan.
    @objc private func entered() { if let e = NSApp.currentEvent, e.type == .keyDown, e.keyCode == 36 || e.keyCode == 76 { scan() } }
    @objc private func scan() {
        if let s = scanner { s.stop(); return }
        let ranges: [AddressRange]
        do { ranges = try AddressRange.parse(subnet.stringValue) } catch {
            let a = NSAlert(); a.messageText = "This subnet cannot be scanned."; a.informativeText = "\(error)"
            if let w = window { a.beginSheetModal(for: w) }
            return
        }
        if !monitor.isMock { UserDefaults.standard.set(subnet.stringValue, forKey: Self.lastSubnet) }
        let s = LOMScanner(), n = ranges.reduce(0) { $0 + $1.count }
        scanner = s
        found.removeAll { $0.name.isEmpty }
        table.reloadData()
        scanButton.title = "Stop"
        bar.doubleValue = 0; bar.isHidden = false
        status.stringValue = "Scanning \(n) addresses…"
        DispatchQueue.global(qos: .userInitiated).async {
            var count = 0, failure: String?
            do {
                try s.scan(ranges, found: { ip in
                    count += 1
                    DispatchQueue.main.async { if self.scanner === s { self.add(Found(ip: ip.description)) } }
                    DispatchQueue.global(qos: .utility).async {
                        guard let h = Monitor.reverseLookup(ip.description) else { return }
                        DispatchQueue.main.async { if self.window != nil { self.add(Found(ip: ip.description, host: h)) } }
                    }
                }, progress: { p in DispatchQueue.main.async { if self.scanner === s { self.bar.doubleValue = p } } })
            } catch { failure = "\(error)" }
            DispatchQueue.main.async {
                guard self.scanner === s else { return }
                self.scanner = nil
                self.scanButton.title = "Scan"
                self.bar.isHidden = true
                self.status.stringValue = failure ?? (count == 0 ? "No LOM answered in \(self.subnet.stringValue)." : "\(count) found. Other devices with IPMI are listed too. Select one or more to add them.")
                self.status.toolTip = failure
            }
        }
    }
    func add(ip: String, name: String = "", host: String = "") { add(Found(ip: ip, name: name, host: host)) }
    private func add(_ f: Found) {
        let keep = Set(table.selectedRowIndexes.map { found[$0].ip })
        if let i = found.firstIndex(where: { $0.ip == f.ip }) {
            if !f.name.isEmpty { found[i].name = f.name }
            if !f.host.isEmpty { found[i].host = f.host }
        } else { found.append(f) }
        found.sort { (IPv4($0.ip)?.value ?? 0) < (IPv4($1.ip)?.value ?? 0) }
        isSelecting = true
        table.reloadData()
        table.selectRowIndexes(IndexSet(found.indices.filter { keep.contains(found[$0].ip) }), byExtendingSelection: false)
        isSelecting = false
    }

    // MARK: Bonjour

    func netServiceBrowser(_ b: NetServiceBrowser, didFind s: NetService, moreComing: Bool) { resolving.append(s); s.delegate = self; s.resolve(withTimeout: 10) }
    func netServiceBrowser(_ b: NetServiceBrowser, didRemove s: NetService, moreComing: Bool) { resolving.removeAll { $0 == s } }
    func netServiceDidResolveAddress(_ s: NetService) {
        for d in s.addresses ?? [] {
            let ip: String? = d.withUnsafeBytes { p in
                guard p.count >= MemoryLayout<sockaddr_in>.size, p.loadUnaligned(as: sockaddr_in.self).sin_family == sa_family_t(AF_INET) else { return nil }
                return IPv4(Array(p[4..<8])).description
            }
            if let ip { add(Found(ip: ip, name: s.name, host: s.hostName ?? "")) }
        }
    }

    // MARK: Table

    func numberOfRows(in t: NSTableView) -> Int { found.count }
    func tableView(_ t: NSTableView, shouldSelectRow r: Int) -> Bool { !monitor.contains(found[r].ip) }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row r: Int) -> NSView? {
        let f = found[r], known = monitor.servers.first { $0.config.address == f.ip }
        let v = NSTableCellView(), l = label("", NSRect(x: 0, y: 1, width: 10, height: 14))
        switch c?.identifier.rawValue {
        case "ip": l.stringValue = f.ip
        case "name": l.stringValue = known != nil ? "Already in the list" : f.name
        default: l.stringValue = f.host
        }
        if known != nil { l.textColor = .disabledControlTextColor }
        l.autoresizingMask = [.width]
        l.frame.size.width = v.bounds.width
        v.addSubview(l); v.textField = l
        return v
    }
    func tableViewSelectionDidChange(_ n: Notification) { if !isSelecting { chosen(table.selectedRowIndexes.map { found[$0].ip }) } }
}

/// Power control. Like the original, it asks for an administrator password every time. Frames follow Authentication.nib.
final class PowerSheet: SheetController {
    private var user, password: NSTextField!, boot: NSPopUpButton?
    private let done: (BootOption, String, String) -> Void
    static let bootTitles = ["Normal start", "Start from the optical drive", "Start from a NetBoot server",
                             "Start from the first internal drive that has a system", "Start from any drive except the current startup disk",
                             "Target Disk Mode", "Reset NVRAM, then start from the first drive that has a system", "Diagnostics from a NetBoot server"]

    init(server: ServerModel, operation op: PowerOperation, done: @escaping (BootOption, String, String) -> Void) {
        self.done = done
        let hasBoot = op == .restart || op == .restartNow || op == .powerOn
        let dy: CGFloat = hasBoot ? 0 : -40
        super.init(size: NSSize(width: 542, height: 274 + dy))
        let icon = NSImageView(frame: NSRect(x: 20, y: 193 + dy, width: 64, height: 64))
        icon.image = Assets.image(op == .restart || op == .restartNow ? "Restart.png" : "ShutDown.png")
        icon.imageScaling = .scaleProportionallyUpOrDown
        view.addSubview(icon)
        let key: String
        var note: String
        switch op {
        case .shutDown, .shutDownNow: key = "POWER-CONTROL-SHUT-DOWN-INSTRUCTIONS"
        case .restart, .restartNow: key = "POWER-CONTROL-RESTART-INSTRUCTIONS"
        case .powerOn: key = "POWER-CONTROL-POWER-ON-INSTRUCTIONS"
        }
        switch op {
        case .shutDownNow: note = "“\(server.name)”: the hardware is powered off immediately, without shutting down the operating system. Unsaved data is lost."
        case .restartNow: note = "“\(server.name)”: the hardware is reset immediately, without shutting down the operating system. Unsaved data is lost."
        case .powerOn: note = "Server: \(server.name)"
        default:
            note = "“\(server.name)”: the server's operating system is asked to do this."
            note += " The LOM sees only whether the power is on, not whether the system shut down cleanly."
        }
        let t = NSTextField(wrappingLabelWithString: Assets.loc(key))
        t.frame = NSRect(x: 97, y: 224 + dy, width: 428, height: 34)
        let m = NSTextField(wrappingLabelWithString: note)
        m.frame = NSRect(x: 97, y: 178 + dy, width: 428, height: 44)
        m.font = Fonts.small
        view.addSubview(t); view.addSubview(m)
        for (s, y) in [("Name:", 149.0), ("Password:", 117)] { view.addSubview(label(s, NSRect(x: 46, y: y + Double(dy), width: 100, height: 17), size: 13, align: .right)) }
        user = field(NSRect(x: 151, y: 147 + dy, width: 220, height: 22))
        password = field(NSRect(x: 151, y: 115 + dy, width: 220, height: 22), secure: true)
        user.stringValue = server.config.user
        if hasBoot {
            view.addSubview(label(Assets.loc(op == .powerOn ? "POWER-CONTROL-POWER-ON-MENU-DESCR" : "POWER-CONTROL-RESTART-MENU-DESCR"), NSRect(x: 10, y: 78, width: 136, height: 17), size: 13, align: .right))
            let p = popup(NSRect(x: 148, y: 73, width: 377, height: 22), nil, nil)
            p.addItems(withTitles: Self.bootTitles)
            view.addSubview(p)
            boot = p
        }
        window.initialFirstResponder = password
    }
    override func okAction() {
        guard !user.stringValue.isEmpty, !password.stringValue.isEmpty else { return NSSound.beep() }
        close()
        done(BootOption(rawValue: boot?.indexOfSelectedItem ?? 0) ?? .normal, user.stringValue, password.stringValue)
    }
}

final class LogWindowController: NSWindowController, NSWindowDelegate {
    private let text = NSTextView()
    private weak var server: ServerModel?
    private let closed: () -> Void
    init(closed: @escaping () -> Void) {
        self.closed = closed
        let w = NSPanel(contentRect: NSRect(x: 0, y: 0, width: 560, height: 300), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .aqua)
        w.hidesOnDeactivate = false
        w.isReleasedWhenClosed = false
        super.init(window: w)
        w.delegate = self
        let v = w.contentView!
        let s = NSScrollView(frame: NSRect(x: 0, y: 44, width: 560, height: 256))
        s.autoresizingMask = [.width, .height]
        s.hasVerticalScroller = true
        text.frame = s.bounds
        text.isEditable = false
        text.autoresizingMask = [.width]
        text.textContainerInset = NSSize(width: 4, height: 4)
        s.documentView = text
        v.addSubview(s)
        let c = button("Clear Log", NSRect(x: 338, y: 8, width: 100, height: 28), self, #selector(clear)), a = button("Save As…", NSRect(x: 444, y: 8, width: 100, height: 28), self, #selector(save))
        for b in [c, a] { b.autoresizingMask = [.minXMargin]; v.addSubview(b) }
        w.center()
        NotificationCenter.default.addObserver(forName: .serverLogChanged, object: nil, queue: .main) { [weak self] n in
            if let self, let m = n.object as? ServerModel, m === self.server { self.show(m) }
        }
    }
    required init?(coder: NSCoder) { fatalError() }
    func show(_ s: ServerModel?) {
        server = s
        window?.title = s.map { Assets.loc("LOG-FOR-SERVER").replacingOccurrences(of: "%@", with: $0.name) } ?? Assets.loc("NO-SELECTION")
        text.textStorage?.setAttributedString(s?.log ?? NSAttributedString())
        text.scrollToEndOfDocument(nil)
    }
    @objc private func clear() { server?.log.setAttributedString(NSAttributedString()); show(server) }
    @objc private func save() {
        guard let s = server, let w = window else { return }
        let p = NSSavePanel()
        p.nameFieldStringValue = "\(s.name).txt"
        p.beginSheetModal(for: w) { r in
            guard r == .OK, let u = p.url else { return }
            do { try s.log.string.write(to: u, atomically: true, encoding: .utf8) } catch {
                let a = NSAlert(); a.messageText = Assets.loc("LOG-NO-SAVE-TITLE"); a.informativeText = Assets.loc("LOG-NO-SAVE-MSG"); a.beginSheetModal(for: w)
            }
        }
    }
    func windowWillClose(_ n: Notification) { DispatchQueue.main.async { self.closed() } }
}

/// System Event Log of the LOM. The original had no such window.
final class EventWindowController: NSWindowController, NSTableViewDataSource, NSTableViewDelegate {
    private let monitor: Monitor, table = NSTableView(), status = label("", NSRect(x: 12, y: 42, width: 756, height: 14))
    private var refreshButton, saveButton, clearButton, clockButton: NSButton!
    private weak var server: ServerModel?
    private var events: [SELEvent] { (server?.events ?? []).reversed() }

    init(monitor: Monitor) {
        self.monitor = monitor
        let w = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 780, height: 380), styleMask: [.titled, .closable, .resizable, .miniaturizable], backing: .buffered, defer: false)
        w.appearance = NSAppearance(named: .aqua)
        w.isReleasedWhenClosed = false
        super.init(window: w)
        let v = w.contentView!, s = NSScrollView(frame: NSRect(x: 0, y: 64, width: 780, height: 316))
        s.autoresizingMask = [.width, .height]
        s.hasVerticalScroller = true
        for (id, t, wd) in [("severity", "", 20.0), ("time", "Time (LOM clock)", 140), ("component", "Component", 160), ("event", "Event", 200), ("status", "Status", 80), ("detail", "Reading", 200)] {
            let c = NSTableColumn(identifier: .init(id)); c.title = t; c.width = wd; table.addTableColumn(c)
        }
        table.rowHeight = 17
        table.style = .plain
        table.usesAlternatingRowBackgroundColors = true
        table.dataSource = self; table.delegate = self
        s.documentView = table
        v.addSubview(s)
        status.autoresizingMask = [.width]
        v.addSubview(status)
        refreshButton = button("Update Now", NSRect(x: 668, y: 6, width: 100, height: 28), self, #selector(reload))
        refreshButton.autoresizingMask = [.minXMargin]
        v.addSubview(refreshButton)
        clockButton = button("Set LOM Clock…", NSRect(x: 8, y: 6, width: 126, height: 28), self, #selector(setClock))
        saveButton = button("Save As…", NSRect(x: 138, y: 6, width: 90, height: 28), self, #selector(saveLog))
        clearButton = button("Clear Event Log…", NSRect(x: 232, y: 6, width: 130, height: 28), self, #selector(clearLog))
        for b in [clockButton!, saveButton!, clearButton!] { v.addSubview(b) }
        w.center()
        NotificationCenter.default.addObserver(forName: .serverChanged, object: nil, queue: .main) { [weak self] n in
            if let self, !self.busy, let s = n.object as? ServerModel, s === self.server { self.summary() }
        }
    }
    required init?(coder: NSCoder) { fatalError() }

    /// Requests in progress. The selection may change while one is running.
    private var running = 0 { didSet { updateButtons() } }
    private var busy: Bool { running > 0 }
    private func updateButtons() {
        let on = server != nil && !busy
        refreshButton.isEnabled = on
        clockButton.isEnabled = on && server?.isConnected == true
        saveButton.isEnabled = on && !events.isEmpty
        clearButton.isEnabled = on && !events.isEmpty && server?.isConnected == true
    }

    /// Text copy with every column, oldest event first.
    private var plainText: String {
        (server?.events ?? []).map { [$0.id, $0.date, $0.time, $0.component, $0.event, $0.direction, $0.detail].joined(separator: " | ") + "\n" }.joined()
    }
    private func save(then next: (() -> Void)? = nil) {
        guard let s = server, let w = window else { return }
        let p = NSSavePanel(), text = plainText
        p.nameFieldStringValue = "\(s.name) event log.txt"
        p.beginSheetModal(for: w) { r in
            guard r == .OK, let u = p.url else { return }
            do { try text.write(to: u, atomically: true, encoding: .utf8); next?() } catch {
                let a = NSAlert(); a.messageText = Assets.loc("LOG-NO-SAVE-TITLE"); a.informativeText = Assets.loc("LOG-NO-SAVE-MSG")
                DispatchQueue.main.async { a.beginSheetModal(for: w) }
            }
        }
    }
    @objc private func saveLog() { save() }

    static func clearAlert(_ s: ServerModel) -> NSAlert {
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = "Clear the event log of “\(s.name)”?"
        a.informativeText = "All \(s.events?.count ?? 0) events are erased from the LOM. This cannot be undone."
        a.addButton(withTitle: "Save Copy and Clear…")
        a.addButton(withTitle: "Clear Without Copy").hasDestructiveAction = true
        a.addButton(withTitle: "Cancel").keyEquivalent = "\u{1b}"
        return a
    }
    @objc private func clearLog() {
        guard let s = server, let w = window else { return }
        Self.clearAlert(s).beginSheetModal(for: w) { r in
            // The next sheet may open only after this one has closed.
            DispatchQueue.main.async {
                if r == .alertFirstButtonReturn { self.save { self.clear(s) } } else if r == .alertSecondButtonReturn { self.clear(s) }
            }
        }
    }
    private func clear(_ s: ServerModel) {
        running += 1
        status.stringValue = "Clearing the event log…"
        monitor.clearEvents(s) { [weak self] e in
            guard let self else { return }
            self.running -= 1
            guard self.server === s else { return }
            if let e { self.status.stringValue = "The event log could not be cleared (\(e))." } else { self.table.reloadData(); self.summary() }
        }
    }
    @objc private func setClock() {
        guard let s = server, let w = window else { return }
        let a = NSAlert()
        a.messageText = "Set the LOM clock of “\(s.name)” to the time of this Mac?"
        a.informativeText = "Now: \(Assets.dateFormatter.string(from: Date())). New events get correct times; the times of recorded events do not change."
        a.addButton(withTitle: "Set Clock"); a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: w) { r in
            guard r == .alertFirstButtonReturn else { return }
            self.running += 1
            self.status.stringValue = "Setting the LOM clock…"
            self.monitor.setClock(s) { [weak self] e in
                guard let self else { return }
                self.running -= 1
                guard self.server === s else { return }
                if let e { self.status.stringValue = "The LOM clock could not be set (\(e))." }
            }
        }
    }

    func show(_ s: ServerModel?) {
        let new = s !== server
        server = s
        window?.title = "System Event Log" + (s.map { " for ‘\($0.name)’" } ?? "")
        table.reloadData()
        if new, s?.events == nil, s != nil { reload() } else { summary() }
    }
    private func summary() {
        updateButtons()
        guard let s = server else { status.stringValue = ""; return }
        var t = "\(events.count) events, newest first."
        if let c = s.snapshot?.lomClock, let d = s.snapshot?.date {
            let off = d.timeIntervalSince(c)
            if abs(off) < 120 { t += " The LOM clock is correct." } else {
                let f = DateComponentsFormatter()
                f.unitsStyle = .full
                f.maximumUnitCount = 2
                f.allowedUnits = [.year, .month, .day, .hour, .minute]
                f.calendar = { var k = Calendar(identifier: .gregorian); k.locale = Locale(identifier: "en_US"); return k }()
                t += " The LOM clock is \(f.string(from: abs(off)) ?? "") \(off > 0 ? "behind" : "ahead")."
            }
        }
        status.stringValue = t
    }
    @objc func reload() {
        guard let s = server else { return }
        running += 1
        status.stringValue = "Reading the event log…"
        monitor.loadEvents(s) { [weak self] e in
            guard let self else { return }
            self.running -= 1
            guard self.server === s else { return }
            self.table.reloadData()
            if let e { self.status.stringValue = "The event log could not be read (\(e))." } else { self.summary() }
        }
    }
    func numberOfRows(in t: NSTableView) -> Int { events.count }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row: Int) -> NSView? {
        let e = events[row]
        if c?.identifier.rawValue == "severity" {
            guard let h = e.severity else { return nil }
            let i = NSImageView()
            // A deasserted event means the condition ended.
            i.image = e.isDeasserted ? Assets.blob(.normal) : Assets.blob(h)
            i.toolTip = Assets.loc(["NORMAL", "WARNING", "FAILURE"][h.rawValue])
            return i
        }
        let s: String
        switch c?.identifier.rawValue {
        case "time": s = "\(e.date) \(e.time)"
        case "component": s = e.component
        case "event": s = e.event
        case "status": s = e.direction
        default: s = e.detail
        }
        let l = label(s, .zero)
        l.toolTip = s
        return l
    }
}
