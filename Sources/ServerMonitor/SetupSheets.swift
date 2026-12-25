import AppKit
import LOMKit

/// A sheet that first reads the setup of a LOM and later writes to it. It stays open until the LOM confirmed the change.
class SetupSheet: SheetController {
    let monitor: Monitor, server: ServerModel
    let done: (Credentials) -> Void
    var setup: LOMSetup?
    private let progress = NSProgressIndicator()
    let status = label("", .zero)
    private(set) var busy = false

    init(monitor: Monitor, server: ServerModel, size: NSSize, done: @escaping (Credentials) -> Void) {
        (self.monitor, self.server, self.done) = (monitor, server, done)
        super.init(size: size)
        okButton.title = "Apply"
        progress.style = .spinning
        progress.controlSize = .small
        progress.isDisplayedWhenStopped = false
        view.addSubview(progress)
        view.addSubview(status)
        build()
        begin("Fetching LOM settings…")
        monitor.configure(server, { try $0.read($1) }) { [weak self] r in
            guard let self else { return }
            self.end()
            switch r {
            case .success(let s): self.setup = s; self.show(s); self.enable()
            case .failure(let e): self.enable(); self.complain("The LOM settings could not be read.", Self.text(e))
            }
        }
    }
    func placeStatus(x: CGFloat, y: CGFloat, width: CGFloat) {
        progress.frame = NSRect(x: x, y: y, width: 16, height: 16)
        status.frame = NSRect(x: x + 22, y: y + 1, width: width - 22, height: 14)
    }
    func build() {}
    func show(_ s: LOMSetup) {}
    var controls: [NSControl] { [] }
    func enable() {
        let on = setup != nil && !busy
        controls.forEach { $0.isEnabled = on }
        okButton.isEnabled = on
        cancelButton.isEnabled = !busy || setup == nil
    }
    func begin(_ t: String) { busy = true; status.stringValue = t; progress.startAnimation(nil); enable() }
    func end() { busy = false; status.stringValue = ""; progress.stopAnimation(nil) }

    static func text(_ e: LOMError) -> String {
        switch e {
        case .command(let t): return t.prefix(1).uppercased() + t.dropFirst() + (t.hasSuffix(".") ? "" : ".")
        case .authentication: return Assets.loc("CONNECT-AUTH")
        case .malformed: return "The LOM sent an incomplete reply."
        default: return "The LOM does not answer."
        }
    }
    /// `after` runs only when `work` succeeded. A failure reads the LOM again, because a part may have been written.
    func write(_ t: String, _ work: @escaping (LOMConfigurator, Credentials) throws -> Credentials) {
        begin(t)
        monitor.configure(server, work) { [weak self] r in
            guard let self else { return }
            self.end()
            switch r {
            case .success(let c):
                self.server.addLog("LOM settings changed")
                self.close()
                self.done(c)
            case .failure(let e):
                self.server.addLog("LOM settings could not be changed: \(Self.text(e))", color: .red)
                self.enable()
                self.complain("The LOM settings could not be changed.", Self.text(e))
                self.begin("Fetching LOM settings…")
                self.monitor.configure(self.server, { try $0.read($1) }) { r in
                    self.end()
                    if case .success(let s) = r { self.setup = s }
                    self.enable()
                }
            }
        }
    }
}

/// Network settings of a LOM that already answers. The original could change them only on the Xserve itself.
final class NetworkSheet: SetupSheet, NSTextFieldDelegate {
    private var name, ip, mask, router, mac: NSTextField!, port, channel: NSPopUpButton!, portLabel, channelLabel: NSTextField!

    init(monitor: Monitor, server: ServerModel, done: @escaping (Credentials) -> Void) {
        super.init(monitor: monitor, server: server, size: NSSize(width: 440, height: 336), done: done)
    }
    override func build() {
        func l(_ t: String, _ y: CGFloat) -> NSTextField { let f = label(t, NSRect(x: 20, y: y, width: 145, height: 17), size: 13, align: .right); view.addSubview(f); return f }
        _ = l("Server Name:", 268)
        name = field(NSRect(x: 170, y: 266, width: 250, height: 22))
        name.toolTip = "Stored in the LOM, so every Mac sees it. Leave it empty to show the name from DNS."
        channelLabel = l("Network:", 300)
        channel = popup(NSRect(x: 167, y: 294, width: 130, height: 26), self, #selector(channelChanged), size: 13)
        channel.addItems(withTitles: ["Network 1", "Network 2"])
        view.addSubview(channel)
        _ = l("IP Address:", 236); _ = l("Subnet Mask:", 206); _ = l("Router:", 176); _ = l("Ethernet ID:", 149)
        ip = field(NSRect(x: 170, y: 234, width: 150, height: 22))
        mask = field(NSRect(x: 170, y: 204, width: 150, height: 22))
        router = field(NSRect(x: 170, y: 174, width: 150, height: 22))
        ip.delegate = self
        mac = label("", NSRect(x: 170, y: 149, width: 200, height: 17), size: 13)
        mac.isSelectable = true
        view.addSubview(mac)
        portLabel = l("LOM uses Ethernet:", 119)
        port = popup(NSRect(x: 167, y: 113, width: 100, height: 26), nil, nil, size: 13)
        port.addItems(withTitles: ["Port 1", "Port 2"])
        view.addSubview(port)
        let note = NSTextField(wrappingLabelWithString: "The LOM keeps running and so does the server. If the new settings do not fit the network, the LOM can no longer be reached from here and must be set up on the Xserve itself.")
        note.font = Fonts.small
        note.frame = NSRect(x: 20, y: 56, width: 400, height: 44)
        view.addSubview(note)
        placeStatus(x: 18, y: 21, width: 235)
        [name, ip, mask, router].enumerated().forEach { i, f in f!.nextKeyView = [ip, mask, router, name][i] }
        window.initialFirstResponder = name
    }
    override var controls: [NSControl] { [name, ip, mask, router, port, channel] }
    override func show(_ s: LOMSetup) {
        for x in [channel, channelLabel] as [NSView] { x.isHidden = s.channels.count < 2 }
        for x in [port, portLabel] as [NSView] { x.isHidden = s.port == nil }
        channel.selectItem(at: s.current)
        port.selectItem(at: (s.port ?? 1) - 1)
        name.stringValue = s.name ?? ""
        name.placeholderString = server.hostName ?? server.config.address
        fill()
    }
    private func fill() {
        guard let s = setup, s.channels.indices.contains(channel.indexOfSelectedItem) else { return }
        let c = s.channels[channel.indexOfSelectedItem]
        ip.stringValue = c.address.ip.description; mask.stringValue = c.address.mask.description; router.stringValue = c.address.router.description
        mac.stringValue = c.ethernetID
    }
    @objc private func channelChanged() { fill() }
    /// "192.168.1.5/24" also fills the subnet mask, as in the original.
    func control(_ c: NSControl, textShouldEndEditing t: NSText) -> Bool {
        let p = t.string.split(separator: "/")
        if p.count == 2, let n = Int(p[1]), (1...30).contains(n) {
            let m = UInt32.max << UInt32(32 - n)
            mask.stringValue = IPv4([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: m >> $0) }).description
            t.string = String(p[0])
        }
        return true
    }
    override func okAction() {
        window.makeFirstResponder(nil)
        guard let s = setup else { return }
        let r = router.stringValue.trimmingCharacters(in: .whitespaces)
        guard let a = IPv4(ip.stringValue), let m = IPv4(mask.stringValue), let g = IPv4(r.isEmpty ? "0.0.0.0" : r) else {
            return complain(Assets.loc("INVALID_FORMATTED_IP"), Assets.loc("INVALID_FORMATTED_IP_INSTRUCT"))
        }
        let i = channel.indexOfSelectedItem, new = LOMAddress(ip: a, mask: m, router: g), old = s.channels[i]
        let newPort = s.port != nil && port.indexOfSelectedItem + 1 != s.port ? port.indexOfSelectedItem + 1 : nil
        let changed = new != old.address || old.usesDHCP
        let text = name.stringValue.trimmingCharacters(in: .whitespaces), newName = text != s.name ?? "" ? text : nil
        guard changed || newPort != nil || newName != nil else { return close() }
        if let n = newName, let p = LOMConfigurator.nameProblem(n) { return complain("The name cannot be used.", p) }
        if changed, let p = new.problem { return complain("The settings cannot be used.", p) }
        if a != old.address.ip, monitor.contains(a.description, except: server) { return complain(Assets.loc("ITEM-DUP-TITLE"), Assets.loc("ITEM-DUP-MSG")) }

        var lines: [String] = []
        if let n = newName {
            lines.append("Server name: \(s.name ?? "none") → \(n.isEmpty ? "none, the name from DNS is shown" : n)")
            if server.snapshot?.hasSystemInfo == true { lines.append("Mac OS X Server on this Xserve writes its own name into the LOM and may replace this one.") }
        }
        if old.usesDHCP { lines.append("Address: from DHCP to static") }
        if a != old.address.ip { lines.append("IP address: \(old.address.ip) → \(a)") }
        if m != old.address.mask { lines.append("Subnet mask: \(old.address.mask) → \(m)") }
        if g != old.address.router { lines.append("Router: \(old.address.router) → \(g)") }
        if let q = newPort { lines.append("Ethernet port: \(s.port ?? 0) → \(q). The LOM restarts; the server does not. A cable must be connected to port \(q).") }
        let q = NSAlert()
        q.messageText = "Change the LOM of “\(server.name)”?"
        q.informativeText = lines.joined(separator: "\n")
        q.addButton(withTitle: "Change"); q.addButton(withTitle: "Cancel")
        let dns = server.hostName ?? server.config.address
        q.beginSheetModal(for: window) { r in
            guard r == .alertFirstButtonReturn else { return }
            DispatchQueue.main.async {
                self.write("Changing the LOM settings…") { k, c in
                    if let n = newName { try k.change(c, name: n, mailName: n.isEmpty ? dns : n) }
                    let after = changed ? try k.change(c, s, channel: i, to: new) : c
                    if let p = newPort { try k.change(after, s, port: p) }
                    return after
                }
            }
        }
    }
}

/// Edit Accounts. Frames follow EditIPMIUsers.nib.
final class AccountsSheet: SetupSheet, NSTableViewDataSource, NSTableViewDelegate, NSTextFieldDelegate {
    private struct Row { var account: LOMAccount; var password = "", verify = "" }
    private var rows: [Row] = []
    private let table = NSTableView()
    private var name, password, verify: NSTextField!, kind: NSPopUpButton!, addButton, removeButton: NSButton!
    private static let kinds: [(LOMAccount.Kind, String)] = [(.administrator, "ADMIN_ACCOUNT_TYPE"), (.user, "USER_ACCOUNT_TYPE"), (.disabled, "DISABLED_ACCOUNT_TYPE")]

    init(monitor: Monitor, server: ServerModel, done: @escaping (Credentials) -> Void) {
        super.init(monitor: monitor, server: server, size: NSSize(width: 591, height: 358), done: done)
    }
    override func build() {
        for (t, v, y) in [("Name:", server.name, 324.0), ("IP address:", server.config.address, 302)] {
            view.addSubview(label(t, NSRect(x: 17, y: y, width: 64, height: 14), align: .right))
            view.addSubview(label(v, NSRect(x: 84, y: y, width: 437, height: 14)))
        }
        let line = NSBox(frame: NSRect(x: 20, y: 286, width: 551, height: 5)); line.boxType = .separator
        view.addSubview(line)
        let s = NSScrollView(frame: NSRect(x: 20, y: 48, width: 188, height: 218))
        s.borderType = .bezelBorder
        s.hasVerticalScroller = true
        let c = NSTableColumn(identifier: .init("UserName")); c.title = "Accounts"; c.width = 165
        table.addTableColumn(c)
        table.rowHeight = 34
        table.style = .plain
        table.dataSource = self; table.delegate = self
        table.allowsEmptySelection = true
        s.documentView = table
        view.addSubview(s)
        func small(_ t: String, _ x: CGFloat, _ a: Selector) -> NSButton {
            let b = NSButton(title: t, target: self, action: a)
            b.bezelStyle = .smallSquare
            b.frame = NSRect(x: x, y: 19, width: 23, height: 22)
            view.addSubview(b)
            return b
        }
        addButton = small("+", 20, #selector(add)); removeButton = small("−", 42, #selector(remove))
        let box = NSBox(frame: NSRect(x: 223, y: 108, width: 351, height: 172)); box.titlePosition = .noTitle
        view.addSubview(box)
        for (t, y) in [("User Name:", 229.0), ("Privilege:", 197), ("Password:", 163), ("Verify Password:", 129)] {
            view.addSubview(label(t, NSRect(x: 235, y: y, width: 114, height: 17), size: 13, align: .right))
        }
        name = field(NSRect(x: 354, y: 227, width: 204, height: 22))
        kind = popup(NSRect(x: 351, y: 191, width: 148, height: 26), self, #selector(kindChanged), size: 13)
        for (k, t) in Self.kinds { kind.addItem(withTitle: Assets.loc(t)); kind.lastItem?.tag = Int(k.rawValue) }
        view.addSubview(kind)
        password = field(NSRect(x: 354, y: 161, width: 204, height: 22), secure: true)
        verify = field(NSRect(x: 354, y: 127, width: 204, height: 22), secure: true)
        [name, password, verify].enumerated().forEach { i, f in f!.nextKeyView = [password, verify, name][i]; f!.delegate = self }
        let note = NSTextField(wrappingLabelWithString: "Leave the password fields empty to keep the current password. These accounts belong to the LOM, not to the server's operating system.")
        note.font = Fonts.small
        note.frame = NSRect(x: 223, y: 58, width: 351, height: 42)
        view.addSubview(note)
        placeStatus(x: 84, y: 22, width: 300)
    }
    override func show(_ s: LOMSetup) {
        rows = s.accounts.map { Row(account: $0) }
        table.reloadData()
        if !rows.isEmpty { table.selectRowIndexes([0], byExtendingSelection: false) }
        fill()
    }
    override var controls: [NSControl] { [table] }
    override func enable() {
        super.enable()
        let on = setup != nil && !busy, i = table.selectedRow, mine = rows.indices.contains(i) && isMine(rows[i])
        [name, password, verify].forEach { $0!.isEnabled = on && i >= 0 }
        kind.isEnabled = on && i >= 0 && !mine
        addButton.isEnabled = on && nextID != nil
        removeButton.isEnabled = on && i >= 0 && !mine
        kind.toolTip = mine ? "Server Monitor uses this account." : nil
    }
    private func isMine(_ r: Row) -> Bool { setup?.accounts.first { $0.id == r.account.id }?.name == server.config.user }
    private var nextID: Int? {
        guard let m = setup?.maximumAccounts, m > 1 else { return nil }
        return (2...m).first { i in !rows.contains { $0.account.id == i } }
    }
    private func fill() {
        let i = table.selectedRow, r = rows.indices.contains(i) ? rows[i] : nil
        name.stringValue = r?.account.name ?? ""; password.stringValue = r?.password ?? ""; verify.stringValue = r?.verify ?? ""
        // A level the original does not know (callback, operator, OEM) is shown as it is and kept unless another one is chosen.
        while kind.numberOfItems > Self.kinds.count { kind.removeItem(at: Self.kinds.count) }
        if let l = r?.account.level, kind.indexOfItem(withTag: Int(l)) < 0 { kind.addItem(withTitle: "Level \(l)"); kind.lastItem?.tag = Int(l) }
        kind.selectItem(withTag: Int(r?.account.level ?? 4))
        enable()
    }
    func controlTextDidChange(_ n: Notification) {
        let i = table.selectedRow
        guard rows.indices.contains(i) else { return }
        rows[i].account.name = name.stringValue; rows[i].password = password.stringValue; rows[i].verify = verify.stringValue
        table.reloadData(forRowIndexes: [i], columnIndexes: [0])
    }
    @objc private func kindChanged() {
        let i = table.selectedRow
        guard rows.indices.contains(i) else { return }
        rows[i].account.level = UInt8(kind.selectedTag())
        table.reloadData(forRowIndexes: [i], columnIndexes: [0])
    }
    @objc private func add() {
        guard let id = nextID else { return }
        rows.append(Row(account: LOMAccount(id: id, name: "", level: 4)))
        table.reloadData()
        table.selectRowIndexes([rows.count - 1], byExtendingSelection: false)
        window.makeFirstResponder(name)
    }
    @objc private func remove() {
        let i = table.selectedRow
        guard rows.indices.contains(i), !isMine(rows[i]) else { return }
        rows.remove(at: i)
        table.reloadData()
        table.selectRowIndexes(rows.isEmpty ? [] : [min(i, rows.count - 1)], byExtendingSelection: false)
        fill()
    }
    func numberOfRows(in t: NSTableView) -> Int { rows.count }
    func tableViewSelectionDidChange(_ n: Notification) { fill() }
    func tableView(_ t: NSTableView, viewFor c: NSTableColumn?, row i: Int) -> NSView? {
        let a = rows[i].account, v = NSTableCellView()
        let n = label(a.name.isEmpty ? "New account" : a.name, NSRect(x: 4, y: 16, width: 155, height: 16), size: 12)
        let type = LOMAccount.Kind(rawValue: a.level).flatMap { k in Self.kinds.first { $0.0 == k } }.map { Assets.loc($0.1) } ?? "Level \(a.level)"
        let k = label(type, NSRect(x: 4, y: 2, width: 155, height: 13), size: 10)
        k.textColor = .secondaryLabelColor
        v.addSubview(n); v.addSubview(k)
        return v
    }
    override func okAction() {
        window.makeFirstResponder(nil)
        guard let s = setup else { return }
        for (i, r) in rows.enumerated() where r.password != r.verify {
            table.selectRowIndexes([i], byExtendingSelection: false)
            return complain(Assets.loc("PASSWORDS_DONT_MATCH"), Assets.loc("PASSWORDS_DONT_MATCH_INSTRUCT"))
        }
        let new = rows.map { r -> LOMAccount in var a = r.account; a.newPassword = r.password.isEmpty ? nil : r.password; return a }
        guard new != s.accounts else { return close() }
        if let p = LOMConfigurator.problem(new, s, inUse: server.config.user) { return complain("The accounts cannot be used.", p) }
        let go = { self.write("Changing the LOM accounts…") { try $0.change($1, s, accounts: new) } }
        let gone = s.accounts.filter { a in !new.contains { $0.id == a.id } }
        if gone.isEmpty { return go() }
        let q = NSAlert()
        q.messageText = "Delete \(gone.map { "“\($0.name)”" }.joined(separator: ", ")) from the LOM of “\(server.name)”?"
        q.informativeText = "Programs and people that use the account lose access to this LOM."
        q.addButton(withTitle: "Delete").hasDestructiveAction = true
        q.addButton(withTitle: "Cancel")
        q.beginSheetModal(for: window) { r in if r == .alertFirstButtonReturn { DispatchQueue.main.async(execute: go) } }
    }
}
