import AppKit
import LOMKit
import UserNotifications

/// Shows the messages about one server as notifications of macOS. Mail is sent by the LOM itself.
final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    /// At most one message per server in this time; reasons that come up meanwhile go into the next one.
    static let interval: TimeInterval = 300

    static func word(_ h: Health) -> String { Assets.loc(["NORMAL", "WARNING", "FAILURE"][h.rawValue]) }

    func flush(_ s: ServerModel, isMock: Bool) {
        guard Date().timeIntervalSince(s.lastMessage) >= Self.interval else { return }
        let causes = s.pendingCauses
        s.pendingCauses = []
        guard let n = s.config.notifications, n.isActive, !causes.isEmpty else { return }
        s.lastMessage = Date()
        if isMock { return s.addLog("Notification (not shown in this mode): \(causes.joined(separator: "; "))") }
        authorize { ok in
            guard ok else { return s.addLog("macOS does not allow Server Monitor to show notifications (System Settings > Notifications)", color: .red) }
            let c = UNMutableNotificationContent()
            c.title = s.name
            c.body = causes.joined(separator: "\n")
            c.sound = .default
            UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: UUID().uuidString, content: c, trigger: nil))
        }
    }
    /// Asks for permission the first time.
    func authorize(_ done: @escaping (Bool) -> Void) {
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        c.requestAuthorization(options: [.alert, .sound]) { ok, _ in DispatchQueue.main.async { done(ok) } }
    }
    func userNotificationCenter(_ c: UNUserNotificationCenter, willPresent n: UNNotification, withCompletionHandler h: @escaping (UNNotificationPresentationOptions) -> Void) { h([.banner, .sound, .list]) }
}

/// Edit Notifications. Order and names follow EditNotifications.nib. The mail part is read from the LOM and written to it.
final class NotificationsSheet: SheetController, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private let monitor: Monitor, server: ServerModel
    /// nil until the LOM has answered.
    private var state: LOMMailState?
    private var busy = false
    private var devices: [(id: String, button: NSButton)] = []
    private var recipients: [String] = []
    private let summary = label("", NSRect(x: 104, y: 387, width: 370, height: 14)), table = NSTableView()
    private let progress = NSProgressIndicator(frame: NSRect(x: 172, y: 21, width: 16, height: 16)), status = label("", NSRect(x: 194, y: 22, width: 190, height: 14))
    private var onThisMac, byLOM, forAll, addButton, deleteButton, testButton: NSButton!
    private var from, subject, smtp: NSTextField!

    init(monitor: Monitor, server: ServerModel) {
        (self.monitor, self.server) = (monitor, server)
        super.init(size: NSSize(width: 571, height: 471))
        func l(_ t: String, _ y: CGFloat) { view.addSubview(label(t, NSRect(x: 14, y: y, width: 87, height: 14), align: .right)) }
        func head(_ t: String, _ y: CGFloat) {
            let h = label(t, NSRect(x: 17, y: y, width: 126, height: 14)); h.font = Fonts.smallBold
            let b = NSBox(frame: NSRect(x: 146, y: y + 4, width: 405, height: 5)); b.boxType = .separator
            view.addSubview(h); view.addSubview(b)
        }
        func check(_ t: String, _ y: CGFloat) -> NSButton {
            let b = NSButton(checkboxWithTitle: t, target: self, action: #selector(changed))
            b.font = Fonts.small; b.controlSize = .small
            b.frame = NSRect(x: 104, y: y, width: 450, height: 18)
            view.addSubview(b)
            return b
        }
        func small(_ y: CGFloat, _ w: CGFloat) -> NSTextField { let t = field(NSRect(x: 106, y: y, width: w, height: 22)); t.font = Fonts.small; t.delegate = self; return t }

        head("Enabled Notifications", 445)
        l("Devices:", 416)
        let kinds = StatusType.allCases.map { ($0.rawValue, Assets.badge($0), Self.name($0)) } + [(NotificationSettings.availability, Assets.image("noconnection.png"), "Availability (only on this Mac)")]
        for (i, k) in kinds.enumerated() {
            let b = NSButton(frame: NSRect(x: 104 + i * 30, y: 408, width: 29, height: 29))
            b.setButtonType(.pushOnPushOff); b.bezelStyle = .smallSquare; b.title = ""; b.image = k.1; b.imagePosition = .imageOnly; b.imageScaling = .scaleProportionallyDown
            b.toolTip = k.2; b.setAccessibilityLabel(k.2); b.target = self; b.action = #selector(changed)
            view.addSubview(b)
            devices.append((k.0, b))
        }
        view.addSubview(button("All On", NSRect(x: 480, y: 409, width: 76, height: 28), self, #selector(allOn)))
        view.addSubview(button("All Off", NSRect(x: 480, y: 381, width: 76, height: 28), self, #selector(allOff)))
        view.addSubview(summary)
        onThisMac = check("Show notifications on this Mac (while Server Monitor is running)", 361)
        head("Email Settings", 335)
        byLOM = check("The LOM of this server sends email", 311)
        l("From:", 287); from = small(283, 343)
        l("To:", 259)
        let s = NSScrollView(frame: NSRect(x: 107, y: 193, width: 343, height: 82))
        s.borderType = .bezelBorder; s.hasVerticalScroller = true
        let c = NSTableColumn(identifier: .init("To")); c.width = 320; table.addTableColumn(c)
        table.headerView = nil; table.rowHeight = 18; table.style = .plain
        table.dataSource = self; table.delegate = self
        s.documentView = table
        view.addSubview(s)
        addButton = button("Add", NSRect(x: 480, y: 249, width: 76, height: 28), self, #selector(add))
        deleteButton = button("Delete", NSRect(x: 480, y: 221, width: 76, height: 28), self, #selector(remove))
        view.addSubview(addButton); view.addSubview(deleteButton)
        l("Subject:", 167); subject = small(163, 388)
        l("SMTP Server:", 139); smtp = small(135, 228)
        let note = NSTextField(wrappingLabelWithString: "The LOM sends the mail itself, even when this program is closed or the server is off. The mail server must run on another computer than this Xserve, accept mail from the address of the LOM and must not offer it AUTH.")
        note.font = Fonts.small
        note.frame = NSRect(x: 106, y: 82, width: 445, height: 44)
        view.addSubview(note)
        let group = server.config.group
        forAll = check("Use these settings for all servers " + (group.isEmpty ? "without a group" : "in group “\(group)”"), 58)
        forAll.toolTip = "Also writes the devices, recipients and mail server to: \(others.map(\.name).joined(separator: ", ")). Each server keeps its own From and Subject."
        forAll.lineBreakMode = .byTruncatingMiddle
        forAll.isHidden = others.isEmpty
        testButton = button("Send Test Email", NSRect(x: 15, y: 15, width: 150, height: 28), self, #selector(sendTest))
        view.addSubview(testButton)
        progress.style = .spinning; progress.controlSize = .small; progress.isDisplayedWhenStopped = false
        view.addSubview(progress); view.addSubview(status)
        [from, subject, smtp].enumerated().forEach { i, f in f!.nextKeyView = [subject, smtp, from][i] }

        let n = server.config.notifications
        let on = n.map { $0.devices.isEmpty ? NotificationSettings.allDevices : $0.devices } ?? NotificationSettings.allDevices
        for d in devices { d.button.state = on.contains(d.id) ? .on : .off }
        onThisMac.state = n?.onThisMac ?? true ? .on : .off
        fill(Self.stored(server))
        begin("Fetching LOM settings…")
        monitor.configure(server, { try $0.readMail($1) }) { [weak self] r in
            guard let self else { return }
            self.end()
            switch r {
            case .success(let s):
                self.state = s
                let m = s.mail
                if m.isOn { for d in self.devices { if let t = StatusType(rawValue: d.id) { d.button.state = m.devices.contains(t) ? .on : .off } } }
                // What the LOM has stored counts. An imported list only fills an empty LOM.
                if m.isOn || !m.recipients.isEmpty || !m.smtpServer.isEmpty { self.fill(m) } else { self.fill(Self.stored(self.server)) }
            case .failure(let e): self.status.stringValue = "The LOM mail settings could not be read."; self.status.toolTip = SetupSheet.text(e)
            }
            self.changed()
        }
        changed()
    }
    /// The settings kept in the list, for example from an imported one.
    /// The other servers of the same group. Servers without a group belong together too.
    private var others: [ServerModel] { monitor.servers.filter { $0 !== server && $0.config.group == server.config.group } }
    private static func stored(_ s: ServerModel) -> LOMMail {
        var m = LOMMail()
        guard let n = s.config.notifications else { return m }
        (m.from, m.subject, m.smtpServer, m.recipients) = (n.from, n.subject, n.smtpServer, n.recipients.map(\.address))
        return m
    }
    private func fill(_ m: LOMMail) {
        byLOM.state = m.isOn ? .on : .off
        from.stringValue = m.from; smtp.stringValue = m.smtpServer; recipients = m.recipients
        subject.stringValue = m.subject.isEmpty ? String("\(server.name): \(Assets.loc("EMAIL-SUBJECT"))".prefix(LOMMail.maximumLength)) : m.subject
        table.reloadData()
    }
    private static func name(_ t: StatusType) -> String {
        let k: [StatusType: String] = [.memory: "MEMORY-NAME", .drives: "DRIVES-NAME", .power: "POWER-NAME", .network: "NETWORK-NAME", .temperature: "TEMP-NAME", .blowers: "FANS-NAME", .security: "SECURITY-NAME"]
        return Assets.loc(k[t]!)
    }
    private func begin(_ t: String) { busy = true; status.stringValue = t; progress.startAnimation(nil); changed() }
    private func end() { busy = false; status.stringValue = ""; progress.stopAnimation(nil); changed() }

    @objc private func changed() {
        let on = devices.filter { $0.button.state == .on }
        summary.stringValue = on.isEmpty ? Assets.loc("NO-DEVICES") : on.count == devices.count ? "All devices, and whether the server is on and reachable" : on.map { $0.button.toolTip ?? "" }.joined(separator: ", ")
        byLOM.isEnabled = state != nil && !busy
        let m = byLOM.isEnabled && byLOM.state == .on
        for c in [from, subject, smtp, table] as [NSControl] { c.isEnabled = m }
        addButton.isEnabled = m && recipients.count < state?.limit ?? 0
        addButton.toolTip = state.map { "The LOM can write to \($0.limit) recipients." }
        deleteButton.isEnabled = m && table.selectedRow >= 0
        testButton.isEnabled = m && state?.mail == mail
        testButton.toolTip = "Uses the settings stored in the LOM. Save changes with OK first."
        okButton.isEnabled = !busy
        forAll.isEnabled = !busy
    }
    @objc private func allOn() { devices.forEach { $0.button.state = .on }; changed() }
    @objc private func allOff() { devices.forEach { $0.button.state = .off }; changed() }

    // MARK: Recipients

    @objc private func add() {
        window.makeFirstResponder(nil)
        recipients.append("")
        table.reloadData()
        table.selectRowIndexes([recipients.count - 1], byExtendingSelection: false)
        changed()
        table.editColumn(0, row: recipients.count - 1, with: nil, select: true)
    }
    @objc private func remove() {
        let i = table.selectedRow
        guard recipients.indices.contains(i) else { return }
        window.makeFirstResponder(nil)
        recipients.remove(at: i)
        table.reloadData()
        changed()
    }
    func numberOfRows(in t: NSTableView) -> Int { recipients.count }
    func tableViewSelectionDidChange(_ n: Notification) { changed() }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row i: Int) -> NSView? {
        let f = NSTextField(string: recipients[i])
        f.isBordered = false; f.drawsBackground = false; f.font = Fonts.small; f.tag = i + 1; f.delegate = self
        f.placeholderString = "name@example.com"
        return f
    }
    func controlTextDidChange(_ n: Notification) {
        if let f = n.object as? NSTextField, recipients.indices.contains(f.tag - 1) { recipients[f.tag - 1] = f.stringValue.trimmingCharacters(in: .whitespaces) }
        changed()
    }

    // MARK: Actions

    private var mail: LOMMail {
        func t(_ f: NSTextField) -> String { f.stringValue.trimmingCharacters(in: .whitespaces) }
        var m = LOMMail()
        m.isOn = byLOM.state == .on
        (m.from, m.subject, m.smtpServer, m.recipients) = (t(from), t(subject), t(smtp), recipients.filter { !$0.isEmpty })
        m.devices = Set(devices.filter { $0.button.state == .on }.compactMap { StatusType(rawValue: $0.id) })
        return m
    }
    @objc private func sendTest() {
        guard let s = state else { return }
        begin("Sending, up to 3 minutes…")
        monitor.configure(server, { try $0.testMail($1, s) }) { [weak self] r in
            guard let self else { return }
            self.end()
            switch r {
            case .success(let e):
                let bad = zip(s.mail.recipients, e).compactMap { a, x in x.map { "\(a): \($0)" } }
                if bad.isEmpty { self.complain(Assets.loc("EMAIL_TEST_OK_MESSAGE"), "The mail server accepted the message for \(s.mail.recipients.joined(separator: ", ")).") } else {
                    if e.contains(LOMConfigurator.mailIsStuck) { return self.offerRestart() }
                    self.complain(Assets.loc("EMAIL_TEST_FAILED_MESSAGE"), bad.joined(separator: "\n"))
                }
            case .failure(let e): self.complain(Assets.loc("EMAIL_TEST_FAILED_MESSAGE"), SetupSheet.text(e))
            }
        }
    }
    private func offerRestart() {
        let a = NSAlert()
        a.messageText = "The LOM does not finish sending a message."
        a.informativeText = "Perhaps it cannot reach the mail server, or the server broke off. A LOM cannot reach a mail server that runs on its own Xserve: choose one on another computer first, otherwise this will happen again. Until this ends the LOM sends no other mail. A restart of the LOM ends it. The server keeps running; only the LOM is not reachable for about a minute. Then send the test again."
        a.addButton(withTitle: "Restart LOM"); a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { r in
            guard r == .alertFirstButtonReturn else { return }
            DispatchQueue.main.async {
                self.begin("The LOM restarts…")
                self.monitor.configure(self.server, { k, c -> LOMMailState in try k.restart(c); return try k.readMail(c) }) { [weak self] r in
                    guard let self else { return }
                    self.end()
                    switch r {
                    case .success(let s): self.state = s; self.server.addLog("LOM restarted"); self.changed(); self.complain("The LOM has restarted.", "Click Send Test Email again.")
                    case .failure(let e): self.server.addLog("LOM restart failed: \(SetupSheet.text(e))", color: .red); self.complain("The LOM could not be restarted.", SetupSheet.text(e))
                    }
                }
            }
        }
    }
    override func okAction() {
        window.makeFirstResponder(nil)
        let m = mail, wholeGroup = forAll.state == .on && !forAll.isHidden
        if m.isOn, let p = m.problem(limit: state?.limit ?? 0) { return complain("The mail settings cannot be used.", p) }
        guard m.isOn, m.smtpServer != state?.mail.smtpServer || state?.mail.isOn != true || wholeGroup else { return save(m, wholeGroup) }
        let names = ([server] + (wholeGroup ? others : [])).map(\.name)
        let a = NSAlert()
        a.alertStyle = .warning
        a.messageText = names.count == 1 ? "Does the mail server \(m.smtpServer) run on another computer than “\(names[0])”?" : "Does the mail server \(m.smtpServer) run on none of these \(names.count) servers?"
        a.informativeText = "A LOM cannot reach the Xserve it is built into. If the mail server runs there, the LOM can stop answering completely as soon as it wants to send a message." + (names.count > 1 ? "\n\n" + names.joined(separator: "\n") : "")
        a.addButton(withTitle: "Yes, Save"); a.addButton(withTitle: "Cancel")
        a.beginSheetModal(for: window) { r in if r == .alertFirstButtonReturn { DispatchQueue.main.async { self.save(m, wholeGroup) } } }
    }
    private func save(_ m: LOMMail, _ wholeGroup: Bool) {
        let shown = onThisMac.state == .on, chosen = Set(devices.filter { $0.button.state == .on }.map(\.id))
        func keep(_ s: ServerModel, _ m: LOMMail?) {
            var n = s.config.notifications ?? NotificationSettings()
            n.devices = chosen; n.onThisMac = shown
            if let m { (n.from, n.subject, n.smtpServer, n.recipients) = (m.from, m.subject, m.smtpServer, m.recipients.map { .init(address: $0) }) }
            monitor.setNotifications(n, s)
        }
        keep(server, state == nil ? nil : m)
        if shown, !monitor.isMock {
            let s = server
            monitor.notifier.authorize { ok in if !ok { s.addLog("macOS does not allow Server Monitor to show notifications (System Settings > Notifications)", color: .red) } }
        }
        let others = wholeGroup ? self.others : []
        others.forEach { keep($0, nil) }

        // Nothing is written to a LOM that does not send mail now and is not to do so.
        var jobs: [(ServerModel, (LOMConfigurator, Credentials) throws -> Void)] = []
        if let s = state, m.isOn || s.mail.isOn, m != s.mail { let name = server.name; jobs.append((server, { k, c in _ = try k.change(c, s, mail: m, name: name) })) }
        if state != nil {
            for o in others {
                let name = o.name, saved = Self.stored(o)
                jobs.append((o, { k, c in
                    let s = try k.readMail(c)
                    guard m.isOn || s.mail.isOn else { return }
                    var x = m.isOn ? m : s.mail
                    x.isOn = m.isOn
                    if m.isOn {
                        func first(_ t: String...) -> String { t.first { !$0.isEmpty } ?? "" }
                        x.from = first(s.mail.from, saved.from, m.from); x.subject = first(s.mail.subject, saved.subject, m.subject)
                    }
                    if x != s.mail { _ = try k.change(c, s, mail: x, name: name) }
                }))
            }
        }
        run(jobs, 0, [])
    }
    /// One LOM after the other. The window closes when all of them confirmed the settings.
    private func run(_ jobs: [(ServerModel, (LOMConfigurator, Credentials) throws -> Void)], _ i: Int, _ errors: [String]) {
        guard i < jobs.count else {
            if busy { end() }
            if errors.isEmpty { return close() }
            // Read again: a part may have been written.
            begin("Fetching LOM settings…")
            monitor.configure(server, { try $0.readMail($1) }) { [weak self] r in self?.end(); if case .success(let s) = r { self?.state = s; self?.changed() } }
            return complain("The mail settings could not be changed on \(errors.count) of \(jobs.count) servers.", errors.joined(separator: "\n"))
        }
        let (s, work) = jobs[i]
        begin(jobs.count > 1 ? "Writing \(i + 1) of \(jobs.count)…" : "Writing to the LOM…")
        monitor.configure(s, { try work($0, $1) }) { [weak self] r in
            var e = errors
            switch r {
            case .success: s.addLog("LOM mail settings saved")
            case .failure(let x):
                s.addLog("LOM mail settings could not be changed: \(SetupSheet.text(x))", color: .red)
                e.append("\(s.name): \(SetupSheet.text(x))")
            }
            self?.run(jobs, i + 1, e)
        }
    }
}
