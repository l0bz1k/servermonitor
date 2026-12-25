import AppKit
import IOKit
import LOMKit

/// Option key switches "Shut Down…" / "Restart…" to their immediate variants, as in the original.
final class MainWindow: NSWindow {
    var onFlags: ((Bool) -> Void)?
    override func flagsChanged(with e: NSEvent) { onFlags?(e.modifierFlags.contains(.option)); super.flagsChanged(with: e) }
}

final class MainController: NSObject, NSTableViewDataSource, NSTableViewDelegate, NSToolbarDelegate, NSWindowDelegate, NSMenuItemValidation, NSToolbarItemValidation {
    enum Row { case group(String), server(ServerModel) }
    let monitor: Monitor
    let window: MainWindow
    private var rows: [Row] = []
    private let table = NSTableView()
    private let search = NSSearchField(frame: NSRect(x: 0, y: 0, width: 156, height: 22))
    private var problemsOnly: NSButton!, detailed: NSButton!, logButton: NSButton!, notifications: NSButton!
    let tabs = NSTabView(frame: NSRect(x: 14, y: 1, width: 637, height: 210))
    private var option = false
    private var sheet: SheetController?
    private var logWindow: LogWindowController?
    private var eventWindow: EventWindowController?

    // Info
    private var info1: FormView!, info2: FormView!, schedule: NSPopUpButton!, updateNow: NSButton!, led: NSButton!
    private var profile: NSButton!, restart: NSButton!, shutdown: NSButton!
    // Memory, Drives
    private var slot: NSPopUpButton!, memoryForm: FormView!, eccReset: NSButton!
    private var drive: NSPopUpButton!, driveForm: FormView!, driveForm2: FormView!
    // Network
    private var interface: NSPopUpButton!, networkForm: FormView!
    // Sensor tabs
    private final class SensorTab { var popup, graphPopup: NSPopUpButton!; var form: FormView!; var graph: GraphView! }
    private var sensorTabs: [StatusType: SensorTab] = [:]
    private var units: [NSButton] = []
    private var security: FormView!
    private let noInfo = "This server has not written its system information to the LOM. The hwmond service of Mac OS X Server provides it."

    init(monitor: Monitor) {
        self.monitor = monitor
        window = MainWindow(contentRect: NSRect(x: 0, y: 0, width: 662, height: 442), styleMask: [.titled, .closable, .miniaturizable, .resizable], backing: .buffered, defer: false)
        super.init()
        window.title = monitor.isMock && !monitor.resolvesNames ? "Server Monitor — MOCK DATA" : "Server Monitor"
        window.appearance = NSAppearance(named: .aqua)      // the original artwork is made for a light window
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentMinSize = NSSize(width: 645, height: 442)
        window.onFlags = { [weak self] o in self?.option = o; self?.updateButtons() }
        build()
        let tb = NSToolbar(identifier: "Toolbar")
        tb.delegate = self
        tb.allowsUserCustomization = true
        tb.autosavesConfiguration = !monitor.isMock
        tb.displayMode = .iconAndLabel
        window.toolbarStyle = .expanded
        window.toolbar = tb
        window.center()
        if !monitor.isMock { window.setFrameAutosaveName("Main") }
        let nc = NotificationCenter.default
        nc.addObserver(forName: .serverListChanged, object: nil, queue: .main) { [weak self] _ in self?.reloadList() }
        nc.addObserver(forName: .serverChanged, object: nil, queue: .main) { [weak self] n in
            self?.reloadList()
            if let s = n.object as? ServerModel, s === self?.selected { self?.refresh() }
        }
        let t = Timer(timeInterval: 0.5, repeats: true) { [weak self] _ in
            SummaryView.blinkOn.toggle()
            guard let self, self.monitor.servers.contains(where: { $0.health == .failure }) else { return }
            self.eachSummary { $0.needsDisplay = true }
        }
        RunLoop.main.add(t, forMode: .common)
        monitor.onPasswordProblem = { [weak self] p in DispatchQueue.main.async { self?.passwordProblem(p) } }
        refresh()
    }

    var selected: ServerModel? {
        guard table.selectedRowIndexes.count == 1, case .server(let s) = rows[table.selectedRow] else { return nil }
        return s
    }
    private var selectedAll: [ServerModel] { table.selectedRowIndexes.compactMap { if case .server(let s) = rows[$0] { return s }; return nil } }

    // MARK: Construction. Frames are those of the original MainMenu.nib.

    private func build() {
        let d = UserDefaults.standard
        let content = NSView(frame: NSRect(x: 0, y: 0, width: 662, height: 442))
        let box = NSBox(frame: NSRect(x: 12, y: 212, width: 638, height: 226))
        box.titlePosition = .noTitle
        box.autoresizingMask = [.width, .height]
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 638, height: 226))
        v.autoresizingMask = [.width, .height]
        box.contentView = v
        let title = label("Choose a server to monitor:", NSRect(x: 11, y: 194, width: 300, height: 14))
        title.autoresizingMask = [.minYMargin]
        v.addSubview(title)
        let scroll = NSScrollView(frame: NSRect(x: 14, y: 39, width: 605, height: 147))
        scroll.autoresizingMask = [.width, .height]
        scroll.borderType = .bezelBorder
        scroll.hasVerticalScroller = true
        scroll.hasHorizontalScroller = true
        scroll.autohidesScrollers = true
        for (id, t, w) in [("Status", "", 20.0), ("Name", "Name", 150), ("IP", "IP Address", 105), ("Status Summary", "Status Summary", 300)] {
            let c = NSTableColumn(identifier: .init(id))
            c.title = t
            c.width = w
            c.minWidth = id == "Status" ? 20 : 60
            if id == "Status" { c.maxWidth = 20 }
            if id == "Status" { c.headerToolTip = "Sorts by availability: running, switched off, not reachable" }
            c.sortDescriptorPrototype = NSSortDescriptor(key: id, ascending: true)
            table.addTableColumn(c)
        }
        table.rowHeight = 17
        table.style = .plain
        table.usesAlternatingRowBackgroundColors = true
        table.allowsMultipleSelection = true
        table.columnAutoresizingStyle = .noColumnAutoresizing
        table.autosaveName = monitor.isMock ? nil : "Servers"
        table.autosaveTableColumns = !monitor.isMock
        table.sortDescriptors = [NSSortDescriptor(key: "Name", ascending: true)]
        table.dataSource = self
        table.delegate = self
        table.target = self
        table.doubleAction = #selector(doubleClicked)
        let menu = NSMenu()
        for (t, a) in [("Update Now", #selector(updateNowAction)), ("Edit Server", #selector(editServer)), ("Show Log", #selector(toggleLog)), ("System Event Log", #selector(showEvents)), ("Delete Server", #selector(deleteServers))] {
            menu.addItem(withTitle: t, action: a, keyEquivalent: "").target = self
        }
        table.menu = menu
        scroll.documentView = table
        v.addSubview(scroll)
        problemsOnly = NSButton(checkboxWithTitle: "Show warnings and failures only", target: self, action: #selector(checkboxes))
        problemsOnly.frame = NSRect(x: 13, y: 13, width: 205, height: 18)
        detailed = NSButton(checkboxWithTitle: "Show detailed status", target: self, action: #selector(checkboxes))
        detailed.frame = NSRect(x: 226, y: 13, width: 145, height: 18)
        for b in [problemsOnly!, detailed!] { b.font = Fonts.small; b.controlSize = .small; v.addSubview(b) }
        problemsOnly.state = d.bool(forKey: "ShowWarningsAndFailuresOnly") ? .on : .off
        detailed.state = d.bool(forKey: "ShowDetailedStatus") ? .on : .off
        logButton = button(Assets.loc("SHOW-LOG"), NSRect(x: 406, y: 7, width: 86, height: 28), self, #selector(toggleLog))
        notifications = button("Edit Notifications", NSRect(x: 497, y: 7, width: 127, height: 28), self, #selector(editNotifications))
        for b in [logButton!, notifications!] { b.autoresizingMask = [.minXMargin]; v.addSubview(b) }
        content.addSubview(box)

        tabs.autoresizingMask = [.width]
        tabs.font = Fonts.small
        tabs.controlSize = .small
        for (id, t) in [("Info", "Info"), ("Memory", "Memory"), ("Drives", "Drives"), ("Power", "Power"), ("Connectivity", "Network"),
                        ("Temperature", "Temperature"), ("Blowers", "Blowers"), ("Security", "Security")] {
            let i = NSTabViewItem(identifier: id)
            i.label = t
            let c = NSView(frame: NSRect(x: 0, y: 0, width: 617, height: 172))
            // Children keep the nib's coordinates; the holder stretches horizontally with the tab.
            fill(id, c)
            let holder = NSView(frame: c.frame)
            c.autoresizingMask = [.width, .minYMargin]
            holder.addSubview(c)
            i.view = holder
            tabs.addTabViewItem(i)
        }
        content.addSubview(tabs)
        window.contentView = content
        window.setContentSize(NSSize(width: 662, height: 500))
        if !monitor.isMock, let t = d.string(forKey: "TabView"), tabs.indexOfTabViewItem(withIdentifier: t) != NSNotFound { tabs.selectTabViewItem(withIdentifier: t) }
    }

    private func fill(_ id: String, _ v: NSView) {
        let changed = #selector(popupChanged)
        func form(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ h: CGFloat, _ rh: CGFloat = 14) -> FormView {
            let f = FormView(NSRect(x: x, y: y, width: w, height: h), rowHeight: rh); f.autoresizingMask = [.width]; v.addSubview(f); return f
        }
        func pop(_ x: CGFloat, _ y: CGFloat, _ w: CGFloat, _ a: Selector = #selector(popupChanged)) -> NSPopUpButton { let p = popup(NSRect(x: x, y: y, width: w, height: 22), self, a); v.addSubview(p); return p }
        func selector(_ t: String) -> NSPopUpButton { v.addSubview(label(t, NSRect(x: 8, y: 144, width: 90, height: 14), align: .right)); return pop(100, 140, 221) }
        _ = changed
        switch id {
        case "Info":
            info1 = form(20, 91, 280, 72); info2 = form(310, 71, 290, 90, 15)
            info1.autoresizingMask = [.maxXMargin]
            v.addSubview(label("Update every:", NSRect(x: 0, y: 18, width: 84, height: 14), align: .right))
            schedule = pop(86, 15, 127, #selector(frequencyChanged))
            Self.fillSchedule(schedule)
            updateNow = button("Update Now", NSRect(x: 213, y: 12, width: 99, height: 28), self, #selector(updateNowAction))
            led = NSButton(frame: NSRect(x: 8, y: 43, width: 26, height: 26))
            led.bezelStyle = .smallSquare; led.title = ""; led.imagePosition = .imageOnly; led.target = self; led.action = #selector(ledChanged)
            led.setAccessibilityLabel("System identifier light")
            v.addSubview(led)
            v.addSubview(label("System identifier light", NSRect(x: 38, y: 49, width: 139, height: 14)))
            profile = button("Get Apple System Profiler Report", NSRect(x: 363, y: 39, width: 239, height: 28), self, #selector(getProfile))
            restart = button(Assets.loc("RESTART"), NSRect(x: 363, y: 12, width: 120, height: 28), self, #selector(restartAction))
            shutdown = button(Assets.loc("POWER-OFF"), NSRect(x: 482, y: 12, width: 120, height: 28), self, #selector(shutdownAction))
            for b in [profile!, restart!, shutdown!] { b.autoresizingMask = [.minXMargin] }
            [updateNow, profile, restart, shutdown].forEach { v.addSubview($0!) }
        case "Memory":
            slot = selector("Slot:"); memoryForm = form(20, 42, 577, 84)
            eccReset = button("Reset ECC Error Count", NSRect(x: 12, y: 10, width: 160, height: 28), self, #selector(resetECC))
            v.addSubview(eccReset)
        case "Drives":
            drive = selector("Drive:"); driveForm = form(20, 56, 280, 70); driveForm2 = form(302, 42, 295, 84)
            driveForm.autoresizingMask = [.maxXMargin]
        case "Connectivity":
            interface = selector("Interface:"); networkForm = form(20, 28, 577, 98)
        case "Security":
            security = form(20, 26, 565, 126)
        default:
            let type = StatusType(rawValue: id)!, t = SensorTab()
            t.popup = selector(type == .power ? "Power Supply:" : "Location:")
            t.form = type == .power ? form(20, 8, 340, 128) : form(20, 24, 340, 112)
            v.addSubview({ let l = label("Graph:", NSRect(x: 340, y: 8, width: 58, height: 14), align: .right); l.autoresizingMask = [.minXMargin]; return l }())
            t.graphPopup = pop(401, 4, 187)
            t.graphPopup.autoresizingMask = [.minXMargin]
            t.graph = GraphView(frame: NSRect(x: 376, y: 38, width: 220, height: 120))
            t.graph.autoresizingMask = [.minXMargin]
            v.addSubview(t.graph)
            sensorTabs[type] = t
            if type == .temperature {
                t.form.frame = NSRect(x: 20, y: 20, width: 340, height: 116)
                v.addSubview(label("Units:", NSRect(x: 14, y: 0, width: 38, height: 14), align: .right))
                for (i, n) in ["Fahrenheit", "Celsius"].enumerated() {
                    let b = NSButton(radioButtonWithTitle: n, target: self, action: #selector(unitsChanged))
                    b.font = Fonts.small; b.controlSize = .small
                    b.frame = NSRect(x: 54 + i * 88, y: -2, width: 86, height: 18)
                    units.append(b); v.addSubview(b)
                }
                let f = UserDefaults.standard.object(forKey: "Fahrenheit") as? Bool ?? ((Locale.current as NSLocale).object(forKey: .measurementSystem) as? String == "U.S.")
                units[f ? 0 : 1].state = .on
            }
        }
    }
    static func fillSchedule(_ p: NSPopUpButton) {
        for (t, s) in [("10 seconds", 10), ("30 seconds", 30), ("1 minute", 60), ("5 minutes", 300), ("10 minutes", 600), ("30 minutes", 1800)] {
            p.addItem(withTitle: t); p.lastItem!.tag = s
        }
    }

    // MARK: Server list

    private func reloadList() {
        let keep = selectedAll
        var list = monitor.servers
        if problemsOnly.state == .on { list.removeAll { $0.health == .normal } }
        let q = search.stringValue.trimmingCharacters(in: .whitespaces)
        if !q.isEmpty { list.removeAll { s in ![s.name, s.config.address, s.config.group].contains { $0.localizedCaseInsensitiveContains(q) } } }
        let d = table.sortDescriptors.first, up = d?.ascending ?? true
        func ip(_ s: String) -> UInt32? { let p = s.split(separator: ".").compactMap { UInt8($0) }; return p.count == 4 ? p.reduce(0) { $0 << 8 | UInt32($1) } : nil }
        func rank(_ s: ServerModel) -> Int { s.health.map(\.rawValue) ?? 4 }
        list.sort { a, b in
            var r = a.name.localizedStandardCompare(b.name)
            if d?.key == "IP" {
                switch (ip(a.config.address), ip(b.config.address)) {
                case let (x?, y?): r = x < y ? .orderedAscending : x > y ? .orderedDescending : r
                case (_?, nil): r = .orderedAscending
                case (nil, _?): r = .orderedDescending
                default: r = a.config.address.localizedStandardCompare(b.config.address)
                }
            } else if d?.key == "Status" {
                if a.availability != b.availability { r = a.availability < b.availability ? .orderedAscending : .orderedDescending }
            } else if d?.key != "Name", rank(a) != rank(b) { r = rank(a) > rank(b) ? .orderedAscending : .orderedDescending }
            return up ? r == .orderedAscending : r == .orderedDescending
        }
        let groups = Dictionary(grouping: list, by: { $0.config.group })
        if groups.keys.contains(where: { !$0.isEmpty }) {
            rows = groups.keys.sorted { $0.isEmpty != $1.isEmpty ? $1.isEmpty : $0.localizedStandardCompare($1) == .orderedAscending }
                .flatMap { g in [Row.group(g.isEmpty ? "Other" : g)] + groups[g]!.map(Row.server) }
        } else { rows = list.map(Row.server) }
        table.reloadData()
        fitSummaryColumn()
        var idx = IndexSet()
        for (i, r) in rows.enumerated() { if case .server(let s) = r, keep.contains(where: { $0 === s }) { idx.insert(i) } }
        if idx.isEmpty, keep.isEmpty, let f = rows.firstIndex(where: { if case .server = $0 { return true }; return false }) { idx = [f] }
        let changed = idx != table.selectedRowIndexes
        table.selectRowIndexes(idx, byExtendingSelection: false)
        if changed { refresh() }
    }
    /// Status Summary fills the list and grows beyond it only when the icons need more room.
    private func fitSummaryColumn() {
        guard let c = table.tableColumn(withIdentifier: .init("Status Summary")), let clip = table.enclosingScrollView?.contentView else { return }
        let others = table.tableColumns.filter { $0 !== c }.reduce(0) { $0 + $1.width } + CGFloat(table.numberOfColumns) * table.intercellSpacing.width
        let need = monitor.servers.map { SummaryView.width($0, detailed: detailed.state == .on) }.max() ?? 0
        c.width = max(need, clip.bounds.width - others)
    }
    func windowDidResize(_ n: Notification) { fitSummaryColumn() }
    func windowDidBecomeKey(_ n: Notification) { eachSummary { $0.needsDisplay = true } }
    func windowDidResignKey(_ n: Notification) { eachSummary { $0.needsDisplay = true } }
    func numberOfRows(in t: NSTableView) -> Int { rows.count }
    func tableView(_ t: NSTableView, isGroupRow r: Int) -> Bool { if case .group = rows[r] { return true }; return false }
    func tableView(_ t: NSTableView, shouldSelectRow r: Int) -> Bool { !tableView(t, isGroupRow: r) }
    func tableView(_ t: NSTableView, sortDescriptorsDidChange old: [NSSortDescriptor]) { reloadList() }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row r: Int) -> NSView? {
        switch rows[r] {
        case .group(let g):
            let l = label(g, .zero); l.font = Fonts.smallBold; return l
        case .server(let s):
            switch c?.identifier.rawValue {
            case "Status": let v = OverallView(); v.server = s; return v
            case "Status Summary":
                let v = SummaryView()
                v.server = s
                v.showDetailed = detailed.state == .on
                v.problemsOnly = problemsOnly.state == .on
                v.selected = t.selectedRowIndexes.contains(r)
                v.toolTip = s.snapshot.map { n in "Last update: \(Assets.dateFormatter.string(from: n.date))" + (n.unavailable.isEmpty ? "" : "\nNo reading: \(n.unavailable.count) sensors") }
                v.onClick = { [weak self] in self?.clicked(s, $0, $1) }
                return v
            default:
                let l = label(c?.identifier.rawValue == "IP" ? s.config.address : s.name, .zero)
                let cell = NSTableCellView()
                l.autoresizingMask = [.width]
                l.frame = NSRect(x: 0, y: 1, width: cell.bounds.width, height: 14)
                cell.addSubview(l); cell.textField = l
                return cell
            }
        }
    }
    private func eachSummary(_ f: (SummaryView) -> Void) {
        let c = table.column(withIdentifier: .init("Status Summary"))
        for r in 0..<table.numberOfRows { if let v = table.view(atColumn: c, row: r, makeIfNecessary: false) as? SummaryView { v.selected = table.selectedRowIndexes.contains(r); f(v) } }
    }
    func tableViewSelectionDidChange(_ n: Notification) {
        eachSummary { $0.needsDisplay = true }
        refresh()
        if logWindow?.window?.isVisible == true { logWindow?.show(selected) }
        if eventWindow?.window?.isVisible == true { eventWindow?.show(selected) }
    }

    private func clicked(_ s: ServerModel, _ t: StatusType, _ index: Int) {
        if selected !== s, let r = rows.firstIndex(where: { if case .server(let x) = $0 { return x === s }; return false }) { table.selectRowIndexes([r], byExtendingSelection: false) }
        // On a category icon the original opens the first device with a problem.
        let i = index > 0 ? index - 1 : (s.snapshot?.states(t).firstIndex { $0 != .normal } ?? 0)
        select(t, i)
    }
    func select(_ t: StatusType, _ i: Int) {
        let p: NSPopUpButton? = [.memory: slot, .drives: drive, .network: interface][t] ?? sensorTabs[t]?.popup
        if let p, i < p.numberOfItems { p.selectItem(at: i) }
        tabs.selectTabViewItem(withIdentifier: t.rawValue)
        refresh()
    }

    // MARK: Tabs

    private func setMenu(_ p: NSPopUpButton, _ titles: [String], _ states: [Health]? = nil) {
        if p.itemTitles != titles {
            let i = p.indexOfSelectedItem
            p.removeAllItems()
            for t in titles { p.menu!.addItem(withTitle: t, action: nil, keyEquivalent: "") }   // keeps duplicate titles
            p.selectItem(at: titles.isEmpty ? -1 : min(max(i, 0), titles.count - 1))
        }
        if let states {
            for (i, h) in states.enumerated() where i < p.numberOfItems {
                let m = Assets.blob(h)?.copy() as? NSImage
                m?.size = NSSize(width: 12, height: 12)
                p.item(at: i)!.image = m
            }
        }
        p.isEnabled = !titles.isEmpty
    }
    private func cell(_ t: String) -> String { Assets.loc("CELL-TITLE").replacingOccurrences(of: "%@", with: t) }
    private var none: [FormView.Row] { [(Assets.loc("NO-DEVICES"), NSAttributedString())] }

    func refresh() {
        let s = selected
        // Data from a server that no longer answers is not shown as current.
        let n = s?.isConnected == true ? s?.snapshot : nil
        updateInfo(s, n)
        updateMemory(n)
        updateDrives(n)
        updateNetwork(n)
        for t in [StatusType.power, .temperature, .blowers] { updateSensors(t, s, n) }
        updateSecurity(n)
        updateButtons()
        if logWindow?.window?.isVisible == true { logWindow?.show(s) }
    }

    private func updateInfo(_ s: ServerModel?, _ n: Snapshot?) {
        let i = n?.identity, p = FormView.plain
        let up = i?.uptime.map { String(format: "%d days %02d:%02d:%02d", $0 / 86400, $0 / 3600 % 24, $0 / 60 % 60, $0 % 60) }
        info1.set([("IP address:", p(s?.config.address)), ("Name:", p(s?.name)), ("Kind:", p(i?.model.map(Assets.response))), ("Up time:", p(up)),
                   ("Last update:", p(s?.lastContact.map(Assets.dateFormatter.string)))])
        let os = i?.osName.map { [$0, i?.osVersion, i?.osBuild.map { "(\($0))" }].compactMap { $0 }.joined(separator: " ") }
        var cpu: String?
        if let i, let c = i.cpuCount, let m = i.cpuMHz, c > 0 {
            cpu = Assets.loc("PROCESSOR").replacingOccurrences(of: "<COUNT>", with: "\(c)").replacingOccurrences(of: "<SPEED>", with: Assets.number(Double(m) / 1000, digits: 2))
            if let k = i.cpuType { cpu! += " " + k }
        }
        info2.set([("OS version:", p(os)), ("Processor:", p(cpu)), ("Memory:", p(i?.ramMB.map { Assets.megabytes(UInt64($0)) })), ("Boot ROM:", p(i?.bootROM)),
                   ("Serial number:", p(i?.serial)), (cell(Assets.loc("LOM-VERSION")), p(n?.lomVersion))])
        info2.toolTip = n != nil && n?.hasSystemInfo == false ? noInfo : nil
        if let s { schedule.selectItem(withTag: s.config.frequency) } else { schedule.selectItem(at: -1) }
    }
    private func updateButtons() {
        let s = selected, n = s?.isConnected == true ? s?.snapshot : nil, on = n?.poweredOn ?? false
        schedule.isEnabled = s != nil
        updateNow.isEnabled = s != nil
        notifications.isEnabled = s != nil
        logButton.isEnabled = s != nil
        logButton.title = Assets.loc(logWindow?.window?.isVisible == true ? "HIDE-LOG" : "SHOW-LOG")
        led.isEnabled = n != nil
        led.image = Assets.image(n?.serviceLED == true ? "si.png" : "sidim.png")
        profile.isEnabled = on && n?.hasSystemInfo == true && s?.isFetchingReport == false
        profile.toolTip = n != nil && n?.hasSystemInfo == false ? noInfo : nil
        restart.isEnabled = on
        shutdown.isEnabled = n != nil
        restart.title = Assets.loc(option && on ? "RESTART-IMMEDIATE" : "RESTART")
        shutdown.title = Assets.loc(n != nil && !on ? "POWER-ON" : option && on ? "POWER-OFF-IMMEDIATE" : "POWER-OFF")
        restart.toolTip = on ? "Hold the Option key for an immediate hardware restart." : nil
        shutdown.toolTip = on ? "Hold the Option key for an immediate hardware power-off." : nil
    }
    private func absent(_ n: Snapshot?) -> [FormView.Row] {
        guard let n, n.poweredOn, !n.hasSystemInfo else { return none }
        return none + [("", FormView.plain("The server's operating system has not reported this to the LOM."))]
    }
    private func updateMemory(_ n: Snapshot?) {
        let m = n?.memory ?? []
        setMenu(slot, m.indices.map { Assets.loc("MEMORY-N").replacingOccurrences(of: "%d", with: "\($0 + 1)") }, m.map(\.state))
        let i = slot.indexOfSelectedItem, p = FormView.plain
        eccReset.isEnabled = i >= 0 && i < m.count && m[i].eccErrors != nil && !isResetting
        guard i >= 0, i < m.count else { return memoryForm.set(absent(n)) }
        let x = m[i]
        var r: [FormView.Row] = [(cell(Assets.loc("RAM-NAME")), p(x.name.map(Assets.response)))]
        if x.state == .failure { r.append((cell(Assets.loc("RAM-STATUS")), p(Assets.loc("RAM-TEST-FAILED")))) } else {
            r.append((cell(Assets.loc("RAM-SIZE")), p(x.sizeMB > 0 ? Assets.megabytes(UInt64(x.sizeMB)) : nil)))
            r.append((cell(Assets.loc("RAM-SPEED")), p(x.speed)))
            r.append((cell(Assets.loc("RAM-TYPE")), p(x.type.map { x.configuration == 2 ? "\($0) \(Assets.loc("RAM-TYPE-ECC"))" : $0 })))
            if let e = x.eccErrors { r.append((cell(Assets.loc("RAM-ECC-COUNT")), p("\(e)"))) }
        }
        memoryForm.set(r)
    }
    private func updateDrives(_ n: Snapshot?) {
        let d = n?.drives ?? []
        setMenu(drive, d.indices.map { Assets.loc("DRIVE-N").replacingOccurrences(of: "%d", with: "\($0 + 1)") }, d.map(\.state))
        let i = drive.indexOfSelectedItem, p = FormView.plain
        guard i >= 0, i < d.count else { driveForm.set(absent(n)); return driveForm2.set([]) }
        let x = d[i]
        driveForm.set([("Kind:", p(x.kind.map(Assets.response))), ("Manufacturer:", p(x.manufacturer)), ("Model:", p(x.model)), ("Bus:", p(x.bus.map(Assets.response))),
                       ("Drive Bay:", p(x.location))])
        func bytes(_ b: UInt64) -> String { b >= 1 << 20 ? Assets.megabytes(b >> 20) : Assets.loc("RAM-KB").replacingOccurrences(of: "%@", with: "\(b >> 10)") }
        var r: [FormView.Row] = [("Capacity:", p(x.capacityMB > 0 ? Assets.megabytes(x.capacityMB) : nil))]
        if x.bytesRead | x.bytesWritten != 0 { r += [("Bytes Written:", p(bytes(x.bytesWritten))), ("Bytes Read:", p(bytes(x.bytesRead)))] }
        if let q = x.raidStatus {
            let k = ["RAID-RUNNING", "RAID-DEGRADED", "RAID-FAILED", "RAID-FORMING", "RAID-BUILDINPROGRESS", "RAID-PENDING", "RAID-OFFLINE", "RAID-ONLINE", "RAID-MISSING", "RAID-STANDBY"]
            var t = q < k.count ? Assets.loc(k[q]).replacingOccurrences(of: "%d", with: "\(x.rebuildProgress ?? 0)").replacingOccurrences(of: "%%", with: "%") : Assets.loc("UNKNOWN-STATE")
            if let l = x.raidLevel { t += " (\(l))" }
            r.append((cell(Assets.loc("RAID-STATUS")), p(t)))
        }
        if let m = x.smartMessage { r.append((cell(Assets.loc("SMART-WARNING")), p(Assets.response(m)))) }
        driveForm2.set(r)
    }
    private func updateNetwork(_ n: Snapshot?) {
        let d = n?.network ?? []
        setMenu(interface, d.indices.map { Assets.loc("INTERFACE-N").replacingOccurrences(of: "%d", with: "\($0 + 1)") }, d.map(\.state))
        let i = interface.indexOfSelectedItem, p = FormView.plain
        guard i >= 0, i < d.count else { return networkForm.set(absent(n)) }
        let x = d[i]
        func v(_ s: String?) -> String? { s == "None" ? nil : s }
        networkForm.set([("IP Address:", p(v(x.address))), ("Subnet Mask:", p(v(x.mask))), ("Ethernet Address:", p(x.hardwareAddress)),
                         ("Link Status:", p(x.link.map { Assets.loc($0 == "active" ? "LINK-UP" : "LINK-DOWN") })), ("Speed:", p(x.mbps.map(Assets.response))),
                         ("Duplex:", p(x.duplex.map(Assets.response))), ("Physical Location:", p((x.userName ?? x.name).map(Assets.response)))])
    }

    private var fahrenheit: Bool { units[0].state == .on }
    private func updateSensors(_ type: StatusType, _ s: ServerModel?, _ n: Snapshot?) {
        let t = sensorTabs[type]!
        let groups = n.map { type == .power ? $0.power : type == .temperature ? $0.temperature : $0.blowers } ?? []
        let ups = type == .power ? n?.ups ?? [] : []
        setMenu(t.popup, groups.map(Assets.groupName) + ups.map { $0.name ?? ($0.isBattery ? "Battery" : "UPS") }, groups.map(\.state) + ups.map(\.state))
        let i = t.popup.indexOfSelectedItem
        if i >= groups.count, i - groups.count < ups.count { t.form.set(rows(ups[i - groups.count])); setMenu(t.graphPopup, []); t.graph.content = nil; return }
        guard i >= 0, i < groups.count else { t.form.set(none); setMenu(t.graphPopup, []); t.graph.content = nil; return }
        var r: [FormView.Row] = []
        for x in groups[i].sensors {
            let name = cell(Assets.response(x.record.name))
            guard let v = x.value else {
                // Power supply status sensor: one line per reported condition.
                if x.statusKeys.isEmpty { r.append((name, Assets.format("<ICON> <STATE>", state: .normal))) }
                for (j, k) in x.statusKeys.enumerated() { r.append((j == 0 ? name : "", Assets.format("<ICON> <STATE>", state: k.state, stateText: Assets.response(k.key)))) }
                continue
            }
            let f: (String, String)
            switch (type, x.record.unit) {
            case (.temperature, _): f = fahrenheit ? ("TEMP-FORMAT-F", Assets.number(v * 9 / 5 + 32, digits: 0)) : ("TEMP-FORMAT-C", Assets.number(v, digits: 0))
            case (.blowers, _): f = ("FAN-FORMAT", Assets.number(v, digits: 0))
            case (_, 6): f = ("WATT-FORMAT", Assets.number(v, digits: 2))
            case (_, 5): f = ("CURRENT-FORMAT", Assets.number(v, digits: 2))
            default: f = ("POWER-FORMAT", Assets.number(v, digits: 2))
            }
            r.append((name, Assets.format(f.0, value: f.1, state: x.state)))
        }
        t.form.set(r)
        let g = groups[i].sensors.filter { $0.value != nil }
        setMenu(t.graphPopup, g.map { Assets.response($0.record.name) })
        let j = t.graphPopup.indexOfSelectedItem
        guard let s, j >= 0, j < g.count else { t.graph.content = nil; return }
        let c = g[j].record
        let unit: GraphView.Unit = type == .temperature ? (fahrenheit ? .fahrenheit : .celsius) : type == .blowers ? .rpm : c.unit == 6 ? .watts : c.unit == 5 ? .amps : .volts
        t.graph.content = .init(values: s.history[ServerModel.historyKey(type, c)] ?? [], unit: unit, lowFailure: c.lowerCritical, lowWarning: c.lowerNonCritical,
                                target: type == .power ? c.nominal : nil, highWarning: c.upperNonCritical, highFailure: c.upperCritical)
    }
    private func rows(_ u: UPS) -> [FormView.Row] {
        let p = FormView.plain
        func minutes(_ k: String, _ v: Int) -> String { Assets.loc(k).replacingOccurrences(of: "<VALUE>", with: "\(v)") }
        func milli(_ k: String, _ v: Int) -> String { Assets.loc(k).replacingOccurrences(of: "<VALUE>", with: Assets.number(Double(v) / 1000, digits: 1)) }
        var status = "\(u.capacity)% "
        if u.inUse { status += u.minutesToEmpty.map { minutes("UPS-IS-IN-USE", $0) } ?? "" } else { status += u.minutesToFull.map { minutes("UPS-IS-CHARGING", $0) } ?? Assets.loc("UPS-IS-READY") }
        var r: [FormView.Row] = [(cell(Assets.loc("UPS-SOURCE")), p(Assets.loc(u.inUse ? "UPS-SOURCE-DC" : "UPS-SOURCE-AC"))), (cell(Assets.loc("UPS-STATUS")), Assets.format("<ICON> <STATE>", state: u.state, stateText: status))]
        if let v = u.millivolts { r.append((cell(Assets.loc("UPS-VOLTAGE")), p(milli("UPS-VOLTAGE-VALUE", v)))) }
        if let a = u.milliamps { r.append((cell(Assets.loc("UPS-CURRENT")), p(milli("UPS-CURRENT-VALUE", a)))) }
        if let c = u.connection { r.append((cell(Assets.loc("UPS-CONNECTION")), p(["USB", "Ethernet", "Serial"].contains(c) ? Assets.loc("UPS-\(c.uppercased())") : c))) }
        if let f = u.firmware { r.append((cell("Firmware"), p(f))) }
        return r
    }
    private func updateSecurity(_ n: Snapshot?) {
        guard let n, n.poweredOn else { return security.set(none) }
        security.set([(cell(Assets.response("Enclosure Intrusion")), Assets.format("SECURITY-FORMAT", state: n.intrusion ? .warning : .normal, stateText: Assets.loc(n.intrusion ? "YES" : "NO"))),
                      ("", NSAttributedString()), (cell(Assets.loc("SECURITY-LOCK")), FormView.plain(Assets.loc(n.locked ? "LOCKED" : "UNLOCKED")))])
    }

    // MARK: Actions

    @objc private func popupChanged() { refresh() }
    @objc private func unitsChanged() { UserDefaults.standard.set(fahrenheit, forKey: "Fahrenheit"); refresh() }
    @objc private func checkboxes() {
        if !monitor.isMock {
            UserDefaults.standard.set(problemsOnly.state == .on, forKey: "ShowWarningsAndFailuresOnly")
            UserDefaults.standard.set(detailed.state == .on, forKey: "ShowDetailedStatus")
        }
        reloadList()
    }
    @objc private func doubleClicked() {
        // As in the help: double-clicking an icon in Status Summary switches between detailed and summary views.
        guard table.clickedRow >= 0, table.clickedColumn == table.column(withIdentifier: .init("Status Summary")) else { return }
        detailed.state = detailed.state == .on ? .off : .on
        checkboxes()
    }
    @objc private func frequencyChanged() { if let s = selected, let t = schedule.selectedItem?.tag { monitor.setFrequency(s, t) } }
    @objc func updateNowAction() { selectedAll.forEach(monitor.updateNow) }
    @objc private func getProfile() {
        guard let s = selected else { return }
        monitor.profilerReport(s)
        showLog(s)
    }
    private var isResetting = false
    @objc private func resetECC() {
        guard let s = selected, let m = s.snapshot?.memory, m.indices.contains(slot.indexOfSelectedItem) else { return }
        isResetting = true
        eccReset.isEnabled = false
        monitor.resetECC(s, m[slot.indexOfSelectedItem]) { [weak self] in self?.isResetting = false; self?.refresh() }
    }
    @objc private func ledChanged() { if let s = selected { monitor.setServiceLED(s, !(s.snapshot?.serviceLED ?? false)) } }
    @objc private func restartAction() { power(option ? .restartNow : .restart) }
    @objc private func shutdownAction() { guard let n = selected?.snapshot else { return }; power(!n.poweredOn ? .powerOn : option ? .shutDownNow : .shutDown) }
    private func power(_ op: PowerOperation) {
        guard let s = selected else { return }
        option = false
        updateButtons()
        let c = PowerSheet(server: s, operation: op) { [weak self] boot, user, password in
            guard let self else { return }
            self.monitor.power(s, op, boot: boot, user: user, password: password)
            self.showLog(s)
        }
        present(c)
    }
    func present(_ c: SheetController) {
        sheet = c
        window.beginSheet(c.window) { [weak self] _ in self?.sheet = nil }
    }
    private func showLog(_ s: ServerModel?) {
        if logWindow == nil { logWindow = LogWindowController { [weak self] in self?.updateButtons() } }
        logWindow!.show(s)
        logWindow!.showWindow(nil)
        updateButtons()
    }
    @objc func toggleLog() {
        if logWindow?.window?.isVisible == true { logWindow!.close(); updateButtons() } else { showLog(selected) }
    }
    @objc func showEvents() {
        if eventWindow == nil { eventWindow = EventWindowController(monitor: monitor) }
        eventWindow!.show(selected)
        eventWindow!.showWindow(nil)
    }
    @objc func addServer() { edit(nil) }
    /// Add Server with the list of available servers open.
    @objc func findServers() { edit(nil); (sheet as? ServerSheet)?.showBrowser(true) }
    @objc func editServer() { if let s = selected { edit(s) } }
    private func edit(_ s: ServerModel?) {
        present(ServerSheet(monitor: monitor, server: s) { [weak self] list, password in
            guard let self, let c = list.first else { return }
            let ok = s.map { self.monitor.replace($0, with: self.keepingNotifications(c, $0), password: password) } ?? self.monitor.add(list, password: password)
            if !ok { self.alert(Assets.loc("KC-NO-SAVE-TITLE"), Assets.loc("KC-NO-SAVE-MSG")) }
            if let r = self.rows.firstIndex(where: { if case .server(let x) = $0 { return x.config.id == c.id }; return false }) { self.table.selectRowIndexes([r], byExtendingSelection: false) }
        })
    }
    private func keepingNotifications(_ c: ServerConfig, _ old: ServerModel) -> ServerConfig { var n = c; n.notifications = old.config.notifications; return n }
    @objc func about() {
        let t = NSMutableAttributedString(string: "by l0bz1k\n", attributes: [.font: Fonts.small, .foregroundColor: NSColor.labelColor])
        let u = "https://github.com/l0bz1k/servermonitor"
        t.append(NSAttributedString(string: u, attributes: [.font: Fonts.small, .link: URL(string: u)!]))
        let p = NSMutableParagraphStyle(); p.alignment = .center
        t.addAttribute(.paragraphStyle, value: p, range: NSRange(location: 0, length: t.length))
        NSApp.orderFrontStandardAboutPanel(options: [.credits: t])
        NSApp.activate(ignoringOtherApps: true)
    }
    @objc func deleteServers() {
        let l = selectedAll
        guard !l.isEmpty else { return }
        let a = NSAlert()
        a.messageText = l.count == 1 ? "Delete “\(l[0].name)” from the list?" : "Delete \(l.count) servers from the list?"
        a.informativeText = "The server itself is not affected. Its saved password is removed from the keychain."
        a.addButton(withTitle: "Delete"); a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { r in if r == .alertFirstButtonReturn { self.monitor.remove(l) } }
    }
    @objc func exportServers() {
        let p = NSSavePanel()
        p.nameFieldStringValue = Assets.loc("EXPORT-NAME") + ".txt"
        p.beginSheetModal(for: window) { r in
            guard r == .OK, let u = p.url else { return }
            do { try ServerStore.exportText(self.monitor.servers.map(\.config)).write(to: u, atomically: true, encoding: .utf8) } catch { self.alert(Assets.loc("EXP-NO-SAVE-TITLE"), Assets.loc("EXP-NO-SAVE-MSG")) }
        }
    }
    @objc func importServers() { importList(merge: false) }
    @objc func mergeServers() { importList(merge: true) }
    private func importList(merge: Bool) {
        let p = NSOpenPanel()
        p.message = merge ? "Choose a list to add to the current one: a text file, or a file saved by Apple's Server Monitor." : "Choose a list: a text file, or a file saved by Apple's Server Monitor. It replaces the current one."
        p.beginSheetModal(for: window) { r in
            guard r == .OK, let u = p.url else { return }
            do {
                let d = try Data(contentsOf: u)
                let l = LegacyList.recognizes(d) ? try LegacyList.servers(d) : try ServerStore.importText(String(decoding: d, as: UTF8.self))
                DispatchQueue.main.async { self.finishImport(l, merge: merge) }
            } catch ServerStore.ImportError.wrongFormat(let n) {
                self.alert(Assets.loc("SERVER_N_WRONG_FORMAT").replacingOccurrences(of: "%d", with: "\(n)"), Assets.loc("IMP-FORMAT-TITLE"))
            } catch ServerStore.ImportError.wrongAddress(let n) {
                self.alert(Assets.loc("SERVER_N_WRONG_IP_FORMAT").replacingOccurrences(of: "%d", with: "\(n)"), "")
            } catch { self.alert(Assets.loc("IMP-NO-SAVE-TITLE"), Assets.loc("IMP-NO-SAVE-MSG")) }
        }
    }
    /// Lists never contain passwords. Servers that stay keep theirs; for the others it is asked once.
    private func finishImport(_ l: [ServerConfig], merge: Bool) {
        let known = Dictionary(monitor.servers.map { ($0.config.address.lowercased(), $0) }, uniquingKeysWith: { a, _ in a })
        let new = l.filter { known[$0.address.lowercased()] == nil }
        func go(_ typed: String) {
            if !merge {
                let keep = Set(l.map { $0.address.lowercased() })
                self.monitor.remove(self.monitor.servers.filter { !keep.contains($0.config.address.lowercased()) })
            }
            var failed = false
            for c in new where !self.monitor.contains(c.address) { if !self.monitor.add(c, password: typed) { failed = true } }
            // Servers already in the list get the notification settings of the file only when they have none.
            for c in l { if let s = known[c.address.lowercased()], s.config.notifications == nil, let n = c.notifications { self.monitor.setNotifications(n, s) } }
            if failed { self.alert(Assets.loc("KC-NO-SAVE-TITLE"), Assets.loc("KC-NO-SAVE-MSG")) }
        }
        let gone = merge ? 0 : monitor.servers.count - known.keys.filter { k in l.contains { $0.address.lowercased() == k } }.count
        if new.isEmpty, gone == 0 { go(""); return alert("All servers of the file are already in the list.", "") }
        let a = NSAlert()
        a.messageText = "\(merge ? "Add" : "Import") \(new.count) of \(l.count) servers?"
        var t = l.count > new.count ? "\(l.count - new.count) are in the list already and stay as they are. " : ""
        if gone > 0 { t += "\(gone) servers that are not in the file are removed from the list, together with their saved passwords. " }
        a.informativeText = t + "The file contains no passwords. If the new servers share one LOM password, enter it here. Otherwise leave the field empty and enter each password with Edit Server."
        let f = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 22))
        f.placeholderString = "LOM password"
        if !new.isEmpty { a.accessoryView = f; a.window.initialFirstResponder = f }
        a.addButton(withTitle: merge ? "Add" : "Import"); a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { r in if r == .alertFirstButtonReturn { go(f.stringValue) } }
    }
    private func alert(_ t: String, _ m: String) {
        let a = NSAlert(); a.messageText = t; a.informativeText = m
        DispatchQueue.main.async { a.beginSheetModal(for: self.window) }
    }
    private func passwordProblem(_ p: Monitor.PasswordProblem) {
        let a = NSAlert()
        switch p {
        case .locked:
            a.messageText = "Server Monitor could not read the LOM passwords."
            a.informativeText = "They are in one item of your keychain, “Server Monitor 2027: LOM passwords”. Try again and click Always Allow when macOS asks."
            a.addButton(withTitle: "Try Again"); a.addButton(withTitle: "Cancel")
            a.beginSheetModal(for: window) { r in if r == .alertFirstButtonReturn { self.monitor.loadPasswords() } }
        case .old(let l):
            a.messageText = l.count == 1 ? "Move the password of “\(l[0].name)”?" : "Move the passwords of \(l.count) servers into one keychain item?"
            a.informativeText = "After that macOS asks only once, not for every server.\n\nIf these servers share one LOM password, enter it here. Otherwise click Read From Keychain; macOS then asks \(l.count == 1 ? "once more" : "one last time for each server")."
            let f = NSSecureTextField(frame: NSRect(x: 0, y: 0, width: 230, height: 22))
            f.placeholderString = "LOM password"
            a.accessoryView = f; a.window.initialFirstResponder = f
            a.addButton(withTitle: "Use This Password"); a.addButton(withTitle: "Read From Keychain"); a.addButton(withTitle: "Later")
            a.beginSheetModal(for: window) { r in
                let typed = f.stringValue
                if r == .alertThirdButtonReturn { return }
                if r == .alertFirstButtonReturn, typed.isEmpty { return DispatchQueue.main.async { NSSound.beep(); self.passwordProblem(p) } }
                self.monitor.moveOldPasswords(l, typed: r == .alertFirstButtonReturn ? typed : nil) { ok in
                    if !ok { self.alert("Not all passwords could be moved.", "Servers without a password show it in the list. Enter it with Edit Server.") }
                }
            }
        }
    }
    @objc func editNotifications() { if let s = selected { present(NotificationsSheet(monitor: monitor, server: s)) } }
    @objc func editAccounts() { if let s = selected { present(AccountsSheet(monitor: monitor, server: s) { [weak self] in self?.apply($0, s) }) } }
    @objc func configureLOM() { if let s = selected { present(NetworkSheet(monitor: monitor, server: s) { [weak self] in self?.apply($0, s) }) } }
    /// Keeps the list in step with a LOM that now has another address, account name or password.
    private func apply(_ c: Credentials, _ s: ServerModel) {
        guard c.host != s.config.address || c.user != s.config.user || c.password != s.password else { return monitor.updateNow(s) }
        var n = s.config
        (n.address, n.user) = (c.host, c.user)
        if !monitor.replace(s, with: n, password: c.password) { alert(Assets.loc("KC-NO-SAVE-TITLE"), Assets.loc("KC-NO-SAVE-MSG")) }
    }
    /// The LOM of a computer that has none yet can be set up only on that computer, by the small Intel program inside this one.
    @objc func configureLocalMachine() {
        guard let u = Bundle.main.url(forResource: "Configure Lights-Out Management", withExtension: "app") else { return NSSound.beep() }
        let s = IOServiceGetMatchingService(0, IOServiceMatching("AppleKCS"))
        if s != 0 {
            IOObjectRelease(s)
            NSWorkspace.shared.openApplication(at: u, configuration: NSWorkspace.OpenConfiguration())
            return
        }
        let a = NSAlert()
        let chip = IOServiceGetMatchingService(0, IOServiceNameMatching("IPI0001"))
        if chip != 0 {
            IOObjectRelease(chip)
            a.messageText = "This version of macOS cannot reach the LOM"
            a.informativeText = "This Xserve has Lights-Out Management, but its macOS does not include Apple's driver for it (AppleKCS). Start up from an older system that includes the driver and open “Configure Lights-Out Management” there."
            a.beginSheetModal(for: window)
            return
        }
        a.messageText = "This Mac has no Lights-Out Management"
        a.informativeText = "This command works on the Xserve itself. Copy “Configure Lights-Out Management” to the Xserve and open it there. It runs on OS X 10.9 and later."
        a.addButton(withTitle: "Show in Finder"); a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { r in
            if r == .alertFirstButtonReturn { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        }
    }
    @objc func toggleDiagnostics() {
        let d = Diagnostics.shared
        if d.isEnabled { d.disable() } else {
            d.enable(directory: monitor.storeURL.deletingLastPathComponent())
            if let u = d.url { NSWorkspace.shared.activateFileViewerSelecting([u]) }
        }
    }
    func validateMenuItem(_ i: NSMenuItem) -> Bool {
        switch i.action {
        case #selector(editServer), #selector(showEvents), #selector(toggleLog):
            if i.action == #selector(toggleLog) { i.title = Assets.loc(logWindow?.window?.isVisible == true ? "HIDE-LOG" : "SHOW-LOG") }
            return selected != nil
        case #selector(deleteServers):
            i.title = Assets.loc(selectedAll.count > 1 ? "DELETE-ITEMS-TOOL" : "DELETE-ITEM-TOOL"); return !selectedAll.isEmpty
        case #selector(editAccounts), #selector(configureLOM): return selected?.isConnected == true
        case #selector(updateNowAction): return !selectedAll.isEmpty
        case #selector(exportServers): return !monitor.servers.isEmpty
        case #selector(toggleDiagnostics): i.state = Diagnostics.shared.isEnabled ? .on : .off; return true
        default: return true
        }
    }

    // MARK: Toolbar

    private static let toolImages = ["Add": "additem", "Edit": "edititem", "Delete": "deleteitem", "Export": "exportitems", "Import": "importitems", "Merge": "mergeitems"]
    private func toolImage(_ id: NSToolbarItem.Identifier) -> NSImage? { Self.toolImages[id.rawValue].flatMap { Assets.image($0 + ".png") } }
    func reloadImages() {
        Assets.forgetImages()
        window.toolbar?.items.forEach { if let i = toolImage($0.itemIdentifier) { $0.image = i } }
        refresh()
        table.reloadData(); reloadList()
    }
    /// No dialog is open and no server is in the middle of something.
    var isIdle: Bool { window.attachedSheet == nil && NSApp.modalWindow == nil && !monitor.servers.contains { $0.isFetchingReport || $0.transition != nil } }

    func toolbarAllowedItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { ["Add", "Edit", "Delete", "Export", "Import", "Merge", "Search"].map { .init($0) } + [.flexibleSpace, .space] }
    func toolbarDefaultItemIdentifiers(_ t: NSToolbar) -> [NSToolbarItem.Identifier] { [.init("Add"), .init("Edit"), .init("Delete"), .flexibleSpace, .init("Search")] }
    func toolbar(_ t: NSToolbar, itemForItemIdentifier id: NSToolbarItem.Identifier, willBeInsertedIntoToolbar f: Bool) -> NSToolbarItem? {
        let i = NSToolbarItem(itemIdentifier: id)
        let k: [String: (String, Selector)] = ["Add": ("ADD-ITEM-TOOL", #selector(addServer)), "Edit": ("EDIT-ITEM-TOOL", #selector(editServer)),
            "Delete": ("DELETE-ITEM-TOOL", #selector(deleteServers)), "Export": ("EXPORT-ITEMS-TOOL", #selector(exportServers)),
            "Import": ("IMPORT-ITEMS-TOOL", #selector(importServers)), "Merge": ("MERGE-ITEMS-TOOL", #selector(mergeServers))]
        if let (l, a) = k[id.rawValue] {
            i.label = Assets.loc(l); i.paletteLabel = i.label; i.image = toolImage(id); i.target = self; i.action = a
        } else {
            i.label = Assets.loc("SEARCH-ITEMS-TOOL"); i.paletteLabel = i.label
            search.target = self; search.action = #selector(searchChanged)
            search.sendsSearchStringImmediately = true
            search.widthAnchor.constraint(equalToConstant: 156).isActive = true
            i.view = search
        }
        return i
    }
    func validateToolbarItem(_ i: NSToolbarItem) -> Bool {
        switch i.itemIdentifier.rawValue {
        case "Edit": return selected != nil
        case "Delete": return !selectedAll.isEmpty
        case "Export": return !monitor.servers.isEmpty
        default: return true
        }
    }
    @objc private func searchChanged() { reloadList() }
    func windowWillClose(_ n: Notification) { saveState() }
    func saveState() { if !monitor.isMock { UserDefaults.standard.set(tabs.selectedTabViewItem?.identifier as? String, forKey: "TabView") } }

    /// Used by --snapshot only.
    /// A floating group row would be drawn beyond the list.
    func prepareForSnapshots() { table.floatsGroupRows = false }
    func setDetailed(_ on: Bool) { detailed.state = on ? .on : .off; reloadList() }
    func selectServer(_ i: Int) { let r = rows.indices.filter { if case .server = rows[$0] { return true }; return false }; if i < r.count { table.selectRowIndexes([r[i]], byExtendingSelection: false) } }
    func sortByStatus() { table.sortDescriptors = [NSSortDescriptor(key: "Status", ascending: true)]; reloadList() }
    var eventController: EventWindowController? { eventWindow }
    var logController: LogWindowController? { logWindow }
}
