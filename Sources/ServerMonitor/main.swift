import AppKit
import LOMKit

final class AppDelegate: NSObject, NSApplicationDelegate {
    var controller: MainController!
    private var updates: Updates!, icons: OriginalIcons?
    let options: Options
    init(_ o: Options) { options = o }

    func applicationDidFinishLaunching(_ n: Notification) {
        let monitor: Monitor
        if options.mock {
            let fixtures = Assets.root.appendingPathComponent("Mock"), dir = FileManager.default.temporaryDirectory
            var k = 0
            monitor = Monitor(directory: dir, isMock: true) { c in
                k += 1
                if c.address.hasSuffix(".250") { return Unreachable() }
                // Server 2: power supply 2 has no input, blower 3 has stopped, the enclosure is open. Server 3 is off.
                let problems: [[UInt8]: [UInt8]] = [[0x04, 0x2D, 0x72]: [0x00, 0xC0, 0x09, 0x80], [0x04, 0x2D, 0x14]: [0x00, 0xC0, 0xC5], [0x00, 0x01]: [0x01, 0x00, 0x41]]
                let b = try? RecordedBackend(directory: fixtures, overrides: k == 2 ? problems : [:], poweredOn: k != 3)
                b?.isLively = true
                // Invented examples of what hwmond on the server would write.
                if k < 3 {
                    let i = k
                    b?.extra = { s in
                        s.hasSystemInfo = true
                        (s.identity.model, s.identity.serial, s.identity.bootROM) = ("Xserve3,1", "EXAMPLE\(i)", "XS31.0081.B06")
                        (s.identity.osName, s.identity.osVersion, s.identity.osBuild) = ("Mac OS X Server", "10.6.8", "10K549")
                        (s.identity.cpuType, s.identity.cpuCount, s.identity.cpuMHz, s.identity.ramMB, s.identity.uptime) = ("Quad-Core Intel Xeon", 2, 2260, 24576, 1_987_000)
                        s.memory = (0..<6).map { n in
                            MemorySlot(name: "CPU\(n < 3 ? "A" : "B")/\(n < 3 ? "A" : "B")\(n % 3 + 1)", speed: "1066 MHz", type: "DDR3", sizeMB: 4096, configuration: 2, state: .normal,
                                       eccErrors: i == 1 && n == 0 ? 3 : 0, set: UInt8(n), eccCount: i == 1 && n == 0 ? 3 : 0)
                        }
                        s.drives = (0..<3).map { n in
                            Drive(kind: "Internal", manufacturer: "Example", model: "Disk 1000", bus: "SATA", location: "\(n + 1)", smartMessage: nil, raidLevel: nil, capacityMB: 953_869,
                                  bytesRead: 412 << 30, bytesWritten: 268 << 30, raidStatus: nil, rebuildProgress: nil, state: i == 2 && n == 2 ? .warning : .normal)
                        }
                        s.network = (0..<2).map { n in
                            NetworkInterface(address: "10.0.1.\(i * 10 + n)", mask: "255.255.255.0", hardwareAddress: "02:00:00:00:0\(i):0\(n)", link: "active", mbps: "1000", duplex: "full-duplex",
                                             name: "en\(n)", userName: "Ethernet \(n + 1)", state: .normal)
                        }
                        if i == 1 { s.ups = [UPS(name: "Example UPS", connection: "USB", firmware: "1.0", isBattery: false, inUse: true, minutesToEmpty: 42, minutesToFull: nil, capacity: 87, milliamps: 2300, millivolts: 26400, state: .warning)] }
                    }
                }
                return b
            }
            for (i, g) in ["Rack A", "Rack A", "Rack B", ""].enumerated() { monitor.add(ServerConfig(address: i == 3 ? "10.0.0.250" : "10.0.0.\(i + 1)", user: "mock", group: g), password: "") }
        } else if options.live.count > 1, let path = IPMITool.locate() {
            // Trial run against real LOMs. Nothing is stored: neither the list nor the password.
            let dir = FileManager.default.temporaryDirectory.appendingPathComponent("lom-live")
            monitor = Monitor(directory: dir, isMock: true) { c in IPMIToolBackend(tool: IPMITool(path: path), cacheDirectory: dir, id: c.address) }
            monitor.resolvesNames = true
            for h in options.live.dropFirst() {
                monitor.add(ServerConfig(address: h, user: options.live[0], frequency: 10), password: ProcessInfo.processInfo.environment["IPMI_PASSWORD"] ?? "")
            }
        } else {
            let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Server Monitor 2027")
            if options.diagnostics { Diagnostics.shared.enable(directory: dir) }
            monitor = Monitor(directory: dir, isMock: false) { c in
                IPMITool.locate(custom: UserDefaults.standard.string(forKey: "ipmitoolPath")).map {
                    IPMIToolBackend(tool: IPMITool(path: $0), cacheDirectory: dir.appendingPathComponent("SDR Cache"), id: c.id.uuidString)
                }
            }
        }
        controller = MainController(monitor: monitor)
        updates = Updates(controller, feed: options.updateFeed)
        OriginalIcons.isAllowed = options.snapshotDirectory == nil
        NSApp.mainMenu = makeMenu(controller, updates)
        monitor.start()
        controller.window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        if options.snapshotDirectory == nil { icons = OriginalIcons(controller) }
        if !monitor.isMock || options.updateFeed != nil { updates.start() }
        if let d = options.snapshotDirectory { Snapshots.run(controller, monitor, URL(fileURLWithPath: d)) }
    }
    func applicationShouldHandleReopen(_ s: NSApplication, hasVisibleWindows f: Bool) -> Bool { if !f { controller.window.makeKeyAndOrderFront(nil) }; return true }
    func applicationWillTerminate(_ n: Notification) { controller.saveState() }
}

final class Unreachable: LOMBackend {
    func poll(_ c: Credentials) throws -> Snapshot { throw LOMError.unreachable }
    func events(_ c: Credentials) throws -> [SELEvent] { throw LOMError.unreachable }
    func clearEvents(_ c: Credentials) throws { throw LOMError.unreachable }
    func setClock(_ c: Credentials) throws { throw LOMError.unreachable }
    func setServiceLED(_ on: Bool, _ c: Credentials) throws { throw LOMError.unreachable }
    func power(_ op: PowerOperation, boot: BootOption, _ c: Credentials) throws { throw LOMError.unreachable }
    func exchange(_ c: Credentials, _ requests: [[UInt8]], _ label: String) throws -> [RawReply] { throw LOMError.unreachable }
    func askServer(_ c: Credentials, _ request: [UInt8]) throws -> Bool { throw LOMError.unreachable }
}

func makeMenu(_ c: MainController, _ updates: Updates) -> NSMenu {
    let main = NSMenu()
    func menu(_ t: String, _ items: [(String, Selector?, String, AnyObject?)]) {
        let m = NSMenu(title: t)
        for (n, a, k, target) in items {
            if n == "-" { m.addItem(.separator()); continue }
            let i = NSMenuItem(title: n, action: a, keyEquivalent: k)
            i.target = target
            m.addItem(i)
        }
        let i = NSMenuItem(title: t, action: nil, keyEquivalent: "")
        i.submenu = m
        main.addItem(i)
        if t == "Window" { NSApp.windowsMenu = m }
    }
    menu("Server Monitor", [("About Server Monitor", #selector(MainController.about), "", c), ("Check for Updates…", #selector(Updates.check), "", updates),
        ("Update Automatically at Launch", #selector(Updates.toggleAtLaunch), "", updates), ("-", nil, "", nil),
        ("Hide Server Monitor", #selector(NSApplication.hide(_:)), "h", nil), ("Hide Others", #selector(NSApplication.hideOtherApplications(_:)), "", nil),
        ("Show All", #selector(NSApplication.unhideAllApplications(_:)), "", nil), ("-", nil, "", nil), ("Quit Server Monitor", #selector(NSApplication.terminate(_:)), "q", nil)])
    menu("File", [("Show Window", #selector(NSWindow.makeKeyAndOrderFront(_:)), "o", c.window), ("-", nil, "", nil), ("Close Window", #selector(NSWindow.performClose(_:)), "w", nil),
        ("-", nil, "", nil), ("Export…", #selector(MainController.exportServers), "", c), ("Import…", #selector(MainController.importServers), "", c), ("Merge…", #selector(MainController.mergeServers), "", c)])
    menu("Edit", [("Undo", Selector(("undo:")), "z", nil), ("Redo", Selector(("redo:")), "Z", nil), ("-", nil, "", nil), ("Cut", #selector(NSText.cut(_:)), "x", nil), ("Copy", #selector(NSText.copy(_:)), "c", nil),
        ("Paste", #selector(NSText.paste(_:)), "v", nil), ("Clear", #selector(NSText.delete(_:)), "", nil), ("Select All", #selector(NSText.selectAll(_:)), "a", nil)])
    menu("Server", [("Add Server", #selector(MainController.addServer), "=", c), ("Find Servers…", #selector(MainController.findServers), "f", c), ("Edit Server", #selector(MainController.editServer), "i", c), ("Delete Server", #selector(MainController.deleteServers), "\u{8}", c),
        ("Edit Accounts", #selector(MainController.editAccounts), "e", c), ("Configure LOM…", #selector(MainController.configureLOM), "", c),
        ("Configure Local Machine", #selector(MainController.configureLocalMachine), "", c),
        ("-", nil, "", nil), ("Update Now", #selector(MainController.updateNowAction), "r", c), ("System Event Log", #selector(MainController.showEvents), "L", c), ("-", nil, "", nil),
        ("Record Diagnostics", #selector(MainController.toggleDiagnostics), "", c)])
    menu("Window", [("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m", nil), ("Zoom", #selector(NSWindow.performZoom(_:)), "", nil), ("-", nil, "", nil), ("Show Log", #selector(MainController.toggleLog), "l", c),
        ("-", nil, "", nil), ("Show Toolbar", #selector(NSWindow.toggleToolbarShown(_:)), "t", nil), ("Customize Toolbar…", #selector(NSWindow.runToolbarCustomizationPalette(_:)), "", nil),
        ("-", nil, "", nil), ("Bring All to Front", #selector(NSApplication.arrangeInFront(_:)), "", nil)])
    return main
}

struct Options {
    var mock = false, diagnostics = false
    var snapshotDirectory: String?
    /// A file like the answer of GitHub, to try out an update without publishing one.
    var updateFeed: URL?
    /// User name, then addresses.
    var live: [String] = []
}

/// --snapshot DIR: draws every tab and dialog to PNG files and quits. Works only with --mock and --live.
enum Snapshots {
    static func write(_ w: NSWindow, _ u: URL) {
        w.displayIfNeeded()
        // The window as it is on the screen. A program may take its own windows without permission.
        typealias Capture = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
        if w.isVisible, let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage"),
           let i = unsafeBitCast(f, to: Capture.self)(.null, 8, UInt32(w.windowNumber), 1)?.takeRetainedValue(), i.width > 10 {
            try? NSBitmapImageRep(cgImage: i).representation(using: .png, properties: [:])?.write(to: u)
            return
        }
        guard let v = w.contentView?.superview, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: r)
        try? r.representation(using: .png, properties: [:])?.write(to: u)
    }
    static func run(_ c: MainController, _ m: Monitor, _ dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        NSApp.appearance = NSAppearance(named: .aqua)
        c.prepareForSnapshots()
        // Extra polls so that the graphs have history.
        var steps: [() -> Void] = (0..<60).map { _ in { m.servers.forEach(m.updateNow) } }
        steps.append { c.selectServer(0) }
        for i in 0..<c.tabs.numberOfTabViewItems {
            steps.append { c.tabs.selectTabViewItem(at: i) }
            steps.append { write(c.window, dir.appendingPathComponent("\(i + 1)-\(c.tabs.tabViewItem(at: i).label).png")) }
        }
        // Server 2 with its stopped blower.
        steps += [{ c.selectServer(1); c.select(.blowers, 0) }, { write(c.window, dir.appendingPathComponent("problem.png")) }, { c.selectServer(0) }]
        steps += [{ c.setDetailed(true); c.select(.temperature, 1) }, { write(c.window, dir.appendingPathComponent("detailed.png")) },
                  { c.showEvents() }, {}, { if let w = c.eventController?.window { write(w, dir.appendingPathComponent("events.png")); w.close() } },
                  { c.toggleLog() }, { if let w = c.logController?.window { write(w, dir.appendingPathComponent("log.png")); w.close() } }, { c.window.makeKeyAndOrderFront(nil) }]
        let sheets: [(String, () -> SheetController)] = [("add", { ServerSheet(monitor: m, server: nil) { _, _ in } })]
            + [PowerOperation.restart, .shutDownNow].map { o in ("power-\(o.rawValue)", { PowerSheet(server: m.servers[0], operation: o) { _, _, _ in } }) }
        steps.append {
            let a = EventWindowController.clearAlert(m.servers[0])
            a.window.appearance = NSAppearance(named: .aqua)
            a.layout()
            write(a.window, dir.appendingPathComponent("sheet-clear-log.png"))
        }
        // The whole way from a reading to a message, without sending one.
        if let s = m.servers.first, let b = s.backend as? RecordedBackend {
            var n = NotificationSettings()
            n.devices = NotificationSettings.allDevices; n.onThisMac = true
            func poll() { m.updateNow(s) }
            steps += [{ m.setNotifications(n, s); b.isSilent = true; poll() }, {}, { poll() }, {}, { b.isSilent = false; poll() }, {}, {}, {}, {},
                      { s.lastMessage = .distantPast; b.replace([0x04, 0x2D, 0x14], [0x00, 0xC0, 0xC5]); poll() }, {}, {}, {}, {},
                      { try? s.log.string.write(to: dir.appendingPathComponent("notification-log.txt"), atomically: true, encoding: .utf8); m.setNotifications(nil, s) }]
        }
        var held: SheetController?
        for (n, f) in [("configure-lom", { NetworkSheet(monitor: m, server: m.servers[0]) { _ in } }), ("accounts", { AccountsSheet(monitor: m, server: m.servers[0]) { _ in } }), ("notifications", { NotificationsSheet(monitor: m, server: m.servers[0]) })] as [(String, () -> SheetController)] {
            steps += [{ held = f(); if let h = held { c.window.beginSheet(h.window) } }, {}, {}, {}, { if let h = held { write(h.window, dir.appendingPathComponent("sheet-\(n).png")); c.window.endSheet(h.window); h.window.orderOut(nil) } }, {}]
        }
        steps += [{
            let a = ServerSheet(monitor: m, server: nil) { _, _ in }
            a.showBrowser(true)
            for (i, h) in ["10.0.0.1", "10.0.0.5", "10.0.0.6"].enumerated() { a.browserForSnapshots?.add(ip: h, host: "xserve-\(i + 1)-lom.example") }
            held = a
            c.window.beginSheet(a.window)
        }, {}, {}, { if let h = held { write(h.window, dir.appendingPathComponent("sheet-find.png")); c.window.endSheet(h.window); h.window.orderOut(nil) } }, {},
        { c.setDetailed(false); c.selectServer(0); c.select(.power, 5) }, { write(c.window, dir.appendingPathComponent("power-ups.png")) },
        {
            var x = LOMMail()
            (x.isOn, x.from, x.subject, x.smtpServer, x.recipients, x.devices) = (true, "xserve@example.com", "Xserve 2", "10.0.0.25", ["admin@example.com", "night@example.com"], [.power, .blowers, .drives])
            if let b = m.servers[1].backend { let k = LOMConfigurator(b), a = m.servers[1].credentials; if let s = try? k.readMail(a) { _ = try? k.change(a, s, mail: x, name: "xserve-2") } }
            held = NotificationsSheet(monitor: m, server: m.servers[1])
            if let h = held { c.window.beginSheet(h.window) }
        }, {}, {}, {}, { if let h = held { write(h.window, dir.appendingPathComponent("sheet-notifications-lom.png")); c.window.endSheet(h.window); h.window.orderOut(nil) } }, {},
        { c.about() }, {}, { if let w = NSApp.windows.first(where: { $0.isVisible && $0 !== c.window && $0.title.isEmpty }) { write(w, dir.appendingPathComponent("about.png")) } },
        { c.sortByStatus() }, { write(c.window, dir.appendingPathComponent("sorted.png")) }]
        for (n, f) in sheets { steps.append { write(f().window, dir.appendingPathComponent("sheet-\(n).png")) } }
        func next(_ i: Int) {
            guard i < steps.count else { return NSApp.terminate(nil) }
            steps[i]()
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { next(i + 1) }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + (m.resolvesNames ? 25 : 0)) { next(0) }
    }
}

// MARK: Entry point

let args = Array(CommandLine.arguments.dropFirst())
if args.first == "--probe", args.count >= 3 {
    // Command-line check against a real LOM: --probe HOST USER, password in IPMI_PASSWORD.
    guard let path = IPMITool.locate() else { fputs("ipmitool not found\n", stderr); exit(2) }
    let c = Credentials(host: args[1], user: args[2], password: ProcessInfo.processInfo.environment["IPMI_PASSWORD"] ?? "")
    let b = IPMIToolBackend(tool: IPMITool(path: path), cacheDirectory: FileManager.default.temporaryDirectory.appendingPathComponent("lom-probe"), id: "probe-\(c.host)")
    do {
        if args.count > 3, args[3] == "--led" { try b.setServiceLED(args.last == "on", c) }
        if args.contains("--set-clock") { try b.setClock(c) }
        if args.contains("--clear-log") { try b.clearEvents(c); print("# \(try b.events(c).count) events left") }
        if args.count == 5, args[3] == "--power" {
            guard let op = PowerOperation(rawValue: args[4]) else { fputs("unknown operation\n", stderr); exit(2) }
            try b.power(op, boot: .normal, c)
            print("# \(op.rawValue) accepted by the LOM")
            exit(0)
        }
        let s = try b.poll(c)
        for g in s.power + s.temperature + s.blowers {
            for r in g.sensors { print("\(r.record.name)|\(r.value.map { String(format: "%.3f", $0) } ?? "-")|\(r.state)|\(Assets.groupName(g))") }
        }
        print("# power \(s.poweredOn) led \(s.serviceLED) intrusion \(s.intrusion) locked \(s.locked) fanFault \(s.fanFault) lom \(s.lomVersion ?? "-") clock \(s.lomClock.map { String(format: "%+.0f s", $0.timeIntervalSince(s.date)) } ?? "-") overall \(s.overall) systemInfo \(s.hasSystemInfo) unavailable \(s.unavailable.count)")
        exit(0)
    } catch { fputs("\(error)\n", stderr); exit(1) }
}
if args.first == "--scan", args.count == 2 {
    // Lists every address that answers as a LOM. Needs no password and changes nothing.
    do {
        try LOMScanner().scan(AddressRange.parse(args[1]), found: { print("\($0)\t\(Monitor.reverseLookup($0.description) ?? "")") })
        exit(0)
    } catch { fputs("\(error)\n", stderr); exit(1) }
}
if args.first == "--read-list", args.count == 2 {
    // Shows what an import of a list saved by the original would bring. Changes nothing.
    do {
        for c in try LegacyList.servers(Data(contentsOf: URL(fileURLWithPath: args[1]))) {
            let n = c.notifications
            print([c.address, c.user, "\(c.frequency) s", n?.from ?? "", n?.recipients.map(\.address).joined(separator: " ") ?? "", n?.subject ?? "", n?.smtpServer ?? ""].joined(separator: " | "))
        }
        exit(0)
    } catch { fputs("not a list of the original Server Monitor\n", stderr); exit(1) }
}
var options = Options()
options.mock = args.contains("--mock")
options.diagnostics = args.contains("--diagnostics")
if let i = args.firstIndex(of: "--update-feed"), i + 1 < args.count { options.updateFeed = URL(fileURLWithPath: args[i + 1]) }
if let i = args.firstIndex(of: "--live") { options.live = args[(i + 1)...].prefix { !$0.hasPrefix("--") } }
if options.mock || !options.live.isEmpty, let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count { options.snapshotDirectory = args[i + 1] }
let app = NSApplication.shared
app.setActivationPolicy(.regular)
let delegate = AppDelegate(options)
app.delegate = delegate
app.run()
