import AppKit
import LOMKit

/// State of one monitored server. Used on the main thread only.
final class ServerModel {
    enum State { case waiting, connected, failed(LOMError) }

    var config: ServerConfig
    var password: String
    let backend: LOMBackend?
    var hostName: String?
    var state: State = .waiting
    var snapshot: Snapshot?
    var lastContact: Date?
    var events: [SELEvent]?
    var history: [String: [Double]] = [:]
    let log = NSMutableAttributedString()
    /// After a power operation the LOM itself is unreachable for 20–40 seconds (measured on an Xserve3,1).
    /// During that time the operation is shown instead of a connection error. Holds a string key and a deadline.
    var transition: (key: String, until: Date)?
    fileprivate var isPolling = false
    fileprivate var nextPoll = Date.distantPast
    fileprivate var contacted = false
    fileprivate var reportedFlags: [String] = []
    fileprivate var watch = AvailabilityWatch()
    /// Until then a change of the power state was asked for here and is no news.
    fileprivate var powerExpected = Date.distantPast
    var isFetchingReport = false
    /// Reasons collected for the next message.
    var pendingCauses: [String] = []
    var lastMessage = Date.distantPast
    /// Serial: requests for one server never overlap.
    fileprivate let queue = DispatchQueue(label: "server")

    init(config: ServerConfig, password: String, backend: LOMBackend?) {
        (self.config, self.password, self.backend) = (config, password, backend)
    }
    var credentials: Credentials { Credentials(host: config.address, user: config.user, password: password) }
    var isConnected: Bool { if case .connected = state { return true }; return false }
    var name: String { snapshot?.identity.name ?? hostName ?? config.address }

    /// nil when there is no current data. Old readings are never presented as current state.
    var health: Health? { isConnected ? snapshot?.overall : nil }

    /// Order of the first column: running (green, amber, red), switched off (the same), not reachable.
    var availability: Int {
        guard let h = health, let n = snapshot else { return 6 }
        return h.rawValue + (n.poweredOn ? 0 : 3)
    }

    var problemText: String {
        guard case .failed(let e) = state else { return Assets.loc("WAIT-RESPONSE") }
        if let t = transition, t.until > Date(), e == .unreachable || e == .timeout { return Assets.loc(t.key) }
        switch e {
        case .authentication: return Assets.loc("CONNECT-AUTH")
        case .toolMissing: return "ipmitool not found (install it with: brew install ipmitool)"
        case .invalidAddress: return Assets.loc("IP-NOT-VALID").replacingOccurrences(of: "%@", with: config.address)
        case .malformed: return Assets.loc("INCOMPREHENSIBLE")
        case .command(let t): return t.prefix(1).uppercased() + t.dropFirst()
        case .timeout, .unreachable:
            if let d = lastContact { return Assets.loc("NO-RESPONSE-SINCE").replacingOccurrences(of: "%@", with: Assets.dateFormatter.string(from: d)) }
            return Assets.loc("CONNECT-FAIL")
        }
    }

    func addLog(_ t: String, color: NSColor = .black) {
        let line = "\(Assets.dateFormatter.string(from: Date())): \(t)\n"
        log.append(NSAttributedString(string: line, attributes: [.font: NSFont.userFont(ofSize: 12) ?? .systemFont(ofSize: 12), .foregroundColor: color]))
        if log.length > 400_000 { log.deleteCharacters(in: NSRange(location: 0, length: 100_000)) }
        NotificationCenter.default.post(name: .serverLogChanged, object: self)
    }

    static func historyKey(_ t: StatusType, _ r: SensorRecord) -> String { "\(t.rawValue) \(r.number)" }
}

extension Notification.Name {
    static let serverChanged = Notification.Name("ServerChanged")
    static let serverListChanged = Notification.Name("ServerListChanged")
    static let serverLogChanged = Notification.Name("ServerLogChanged")
}

/// Owns the server list and schedules polling.
final class Monitor {
    private(set) var servers: [ServerModel] = []
    let storeURL: URL
    /// Also set for --live: nothing is written to disk or to the keychain.
    let isMock: Bool
    var resolvesNames = false
    private let makeBackend: (ServerConfig) -> LOMBackend?
    /// At most eight LOMs are queried at the same time: with an interval of 10 seconds dozens of servers have to fit in.
    private let slots = DispatchSemaphore(value: 8)
    private var timer: Timer?
    private var activity: NSObjectProtocol?
    let notifier = Notifier()
    private let vault = PasswordVault()
    /// Servers whose password still lies in an item of version 0.2.
    private var oldItems: Set<UUID> = []
    /// Nothing is asked of a LOM before the passwords are there.
    private var isReady = false
    enum PasswordProblem { case locked, old([ServerModel]) }
    /// Tells the user interface that passwords are missing.
    var onPasswordProblem: ((PasswordProblem) -> Void)?

    init(directory: URL, isMock: Bool, makeBackend: @escaping (ServerConfig) -> LOMBackend?) {
        storeURL = directory.appendingPathComponent("servers.json")
        (self.isMock, self.makeBackend) = (isMock, makeBackend)
    }

    func start() {
        if isMock { isReady = true } else { ServerStore.load(storeURL).forEach { insert($0, password: "") } }
        NotificationCenter.default.post(name: .serverListChanged, object: self)
        let t = Timer(timeInterval: 1, repeats: true) { [weak self] _ in self?.tick() }
        RunLoop.main.add(t, forMode: .common)
        timer = t
        // Without this macOS slows the timers of an application whose windows are hidden.
        activity = ProcessInfo.processInfo.beginActivity(options: .userInitiatedAllowingIdleSystemSleep, reason: "Monitoring servers")
        if isMock { tick() } else { loadPasswords() }
    }

    /// In the background, because macOS may ask the user and the window should be there meanwhile.
    func loadPasswords() {
        DispatchQueue.global(qos: .userInitiated).async { [vault] in
            let ok = vault.load(), old = vault.oldItems()
            DispatchQueue.main.async {
                self.oldItems = old
                for s in self.servers where s.password.isEmpty { s.password = vault.password(s.config.id) ?? ""; s.nextPoll = .distantPast }
                self.isReady = true
                self.tick()
                let waiting = self.servers.filter { $0.password.isEmpty && $0.config.savePassword && old.contains($0.config.id) }
                if !ok { self.onPasswordProblem?(.locked) } else if !waiting.isEmpty { self.onPasswordProblem?(.old(waiting)) }
            }
        }
    }
    /// Moves passwords of version 0.2 into the common item. With `typed` nil they are read from the old items, and macOS asks for each.
    /// The old items go away once a server has accepted the password.
    func moveOldPasswords(_ list: [ServerModel], typed: String?, _ done: @escaping (Bool) -> Void) {
        let ids = list.map(\.config.id)
        DispatchQueue.global(qos: .userInitiated).async { [vault] in
            var p: [UUID: String?] = [:]
            for i in ids { if let x = typed ?? vault.oldPassword(i), !x.isEmpty { p[i] = x } }
            let ok = vault.set(p) && p.count == ids.count
            DispatchQueue.main.async {
                for s in list { if let x = p[s.config.id], let x { s.password = x; s.nextPoll = .distantPast } }
                self.tick()
                done(ok)
            }
        }
    }

    private func insert(_ c: ServerConfig, password: String) {
        let m = ServerModel(config: c, password: password, backend: makeBackend(c))
        servers.append(m)
        m.addLog(Assets.loc("STARTING").replacingOccurrences(of: "%@", with: c.address))
        m.addLog(Assets.loc("FREQ-IS").replacingOccurrences(of: "%@", with: "\(c.frequency)"))
        guard !isMock || resolvesNames else { m.hostName = c.group.isEmpty ? nil : "xserve-\(servers.count)-lom.example"; return }
        DispatchQueue.global(qos: .utility).async {
            let n = Self.reverseLookup(c.address)
            DispatchQueue.main.async { m.hostName = n; NotificationCenter.default.post(name: .serverChanged, object: m) }
        }
    }

    static func reverseLookup(_ host: String) -> String? {
        var hints = addrinfo(), res: UnsafeMutablePointer<addrinfo>?
        hints.ai_socktype = SOCK_DGRAM
        guard getaddrinfo(host, nil, &hints, &res) == 0, let r = res else { return nil }
        defer { freeaddrinfo(res) }
        var buf = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(r.pointee.ai_addr, r.pointee.ai_addrlen, &buf, socklen_t(buf.count), nil, 0, NI_NAMEREQD) == 0 else { return nil }
        return String(cString: buf)
    }

    func save() {
        guard !isMock else { return }
        do { try ServerStore.save(servers.map(\.config), to: storeURL) } catch { NSApp.presentError(error) }
    }
    func contains(_ address: String, except: ServerModel? = nil) -> Bool {
        servers.contains { $0 !== except && $0.config.address.caseInsensitiveCompare(address) == .orderedSame }
    }
    /// Returns false if the password could not be stored in the keychain.
    @discardableResult
    func add(_ c: ServerConfig, password: String) -> Bool {
        insert(c, password: password)
        let ok = store(password, c)
        save()
        NotificationCenter.default.post(name: .serverListChanged, object: self)
        tick()
        return ok
    }
    private func store(_ password: String, _ c: ServerConfig) -> Bool {
        if isMock { return true }
        return vault.set([c.id: c.savePassword ? password : nil])
    }
    @discardableResult
    func replace(_ old: ServerModel, with c: ServerConfig, password: String) -> Bool {
        guard let i = servers.firstIndex(where: { $0 === old }) else { return true }
        servers.remove(at: i)
        insert(c, password: password)
        servers.insert(servers.removeLast(), at: i)
        let ok = store(password, c)
        save()
        NotificationCenter.default.post(name: .serverListChanged, object: self)
        tick()
        return ok
    }
    func add(_ list: [ServerConfig], password: String) -> Bool { list.map { add($0, password: password) }.allSatisfy { $0 } }
    func remove(_ list: [ServerModel]) {
        servers.removeAll { s in list.contains { $0 === s } }
        if !isMock {
            vault.set(Dictionary(uniqueKeysWithValues: list.map { ($0.config.id, nil) }))
            for s in list where oldItems.contains(s.config.id) { vault.deleteOld(s.config.id); oldItems.remove(s.config.id) }
        }
        save()
        NotificationCenter.default.post(name: .serverListChanged, object: self)
    }
    func setFrequency(_ s: ServerModel, _ seconds: Int) {
        s.config.frequency = seconds
        s.nextPoll = min(s.nextPoll, Date().addingTimeInterval(TimeInterval(seconds)))
        s.addLog(Assets.loc("FREQ-CHANGED").replacingOccurrences(of: "%@", with: "\(seconds)"))
        save()
    }

    private func tick() {
        guard isReady else { return }
        let now = Date()
        for s in servers where !s.isPolling && s.nextPoll <= now { poll(s) }
        for s in servers where !s.pendingCauses.isEmpty { notifier.flush(s, isMock: isMock) }
    }

    /// Notes a reason for a message if the user wants to hear about this kind of device.
    private func note(_ device: String, _ cause: String, _ s: ServerModel) {
        if let n = s.config.notifications, n.isActive, n.devices.contains(device) { s.pendingCauses.append(cause) }
    }
    func setNotifications(_ n: NotificationSettings?, _ s: ServerModel) {
        s.config.notifications = n
        save()
    }
    func updateNow(_ s: ServerModel) { if !s.isPolling { poll(s) } }

    private func background<T>(_ s: ServerModel, _ work: @escaping (LOMBackend, Credentials) throws -> T, _ done: @escaping (Result<T, LOMError>) -> Void) {
        let c = s.credentials
        guard let b = s.backend else { return DispatchQueue.main.async { done(.failure(.toolMissing)) } }
        // Servers that are switched off or in another network must not keep the others waiting: this check needs no slot.
        let check = !isMock && !s.isConnected
        s.queue.async { [slots] in
            if check, !LOMScanner.answers(c.host) { return DispatchQueue.main.async { done(.failure(.unreachable)) } }
            slots.wait()
            let r: Result<T, LOMError>
            do { r = .success(try work(b, c)) } catch { r = .failure(error as? LOMError ?? .command(error.localizedDescription)) }
            slots.signal()
            DispatchQueue.main.async { done(r) }
        }
    }

    private func poll(_ s: ServerModel) {
        if s.password.isEmpty, !isMock {
            // An empty password would only count as a failed login.
            s.state = .failed(.command("No password: enter it with Edit Server"))
            s.nextPoll = .distantFuture
            return NotificationCenter.default.post(name: .serverChanged, object: s)
        }
        s.isPolling = true
        background(s, { try $0.poll($1) }) { [weak self, weak s] r in
            guard let self, let s, self.servers.contains(where: { $0 === s }) else { return }
            s.isPolling = false
            s.nextPoll = Date().addingTimeInterval(TimeInterval(s.config.frequency))
            switch r {
            case .success(let n): self.received(n, s)
            case .failure(let e): self.failed(e, s)
            }
            NotificationCenter.default.post(name: .serverChanged, object: s)
        }
    }

    private func received(_ n: Snapshot, _ s: ServerModel) {
        if !s.contacted { s.addLog(Assets.loc("CONNECT-OKAY")); s.contacted = true }
        if !isMock, oldItems.contains(s.config.id), !s.config.savePassword || vault.password(s.config.id) == s.password { vault.deleteOld(s.config.id); oldItems.remove(s.config.id) }
        if !s.isConnected { s.addLog(Assets.loc("CONNECTED")) }
        if s.watch.answered() { note(NotificationSettings.availability, Assets.loc("CONNECTED"), s) }
        if let old = s.snapshot, old.poweredOn != n.poweredOn, s.powerExpected < Date() {
            s.addLog(n.poweredOn ? "The server was switched on" : "The server was switched off", color: .red)
            note(NotificationSettings.availability, n.poweredOn ? "The server was switched on" : "The server was switched off", s)
        }
        if let old = s.snapshot, n.poweredOn, old.poweredOn {
            for t in StatusType.allCases {
                let c = n.changes(t, since: old)
                if !c.isEmpty {
                    let names = c.prefix(6).map { "\(Assets.response($0.name)): \(Notifier.word($0.state))" }.joined(separator: ", ") + (c.count > 6 ? ", …" : "")
                    note(t.rawValue, "\(t.changeMessage.map(Assets.loc) ?? "Memory status changed") (\(names))", s)
                }
                if let m = t.changeMessage, old.states(t) != n.states(t), !old.states(t).isEmpty {
                    let worse = (n.states(t).max() ?? .normal) > (old.states(t).max() ?? .normal)
                    s.addLog("\(Assets.loc(m)) \(Assets.loc(worse ? "COND-WORSENED" : "COND-IMPROVED"))", color: .red)
                }
            }
        }
        // Flags the original read but never showed.
        var flags: [String] = []
        if n.poweredOn, n.fanFault { flags.append("The LOM reports a cooling/fan fault flag (chassis status)" + (n.blowers.allSatisfy { $0.state == .normal } ? ", but all blowers are within limits now. On the Xserve3,1 this flag can appear at power-on and stay set" : "")) }
        if n.poweredOn, n.driveFault { flags.append("The LOM reports a drive fault flag (chassis status)") }
        for f in flags where !s.reportedFlags.contains(f) { s.addLog(f, color: .red) }
        if n.poweredOn, n.driveFault, s.snapshot?.driveFault == false { note(StatusType.drives.rawValue, "The LOM reports a drive fault", s) }
        if !s.reportedFlags.isEmpty, flags.isEmpty { s.addLog("The LOM no longer reports chassis fault flags") }
        s.reportedFlags = flags

        func record(_ t: StatusType, _ g: [SensorGroup]) {
            for r in g.flatMap(\.sensors) {
                guard let v = r.value else { continue }
                let k = ServerModel.historyKey(t, r.record)
                s.history[k, default: []].append(v)
                if s.history[k]!.count > 100 { s.history[k]!.removeFirst(50) }
            }
        }
        record(.temperature, n.temperature); record(.blowers, n.blowers); record(.power, n.power)
        s.snapshot = n
        s.lastContact = n.date
        s.state = .connected
        s.transition = nil
    }

    private func failed(_ e: LOMError, _ s: ServerModel) {
        if let t = s.transition, t.until > Date(), e == .unreachable || e == .timeout {
            s.state = .failed(e)
            s.nextPoll = Date().addingTimeInterval(5)
            return
        }
        s.transition = nil
        if s.isConnected { s.addLog(Assets.loc("DISCONNECTED"), color: .red) }
        s.state = .failed(e)
        s.addLog(s.problemText)
        if e == .unreachable || e == .timeout, s.contacted {
            // One lost answer is normal: ask again soon before anybody is alarmed.
            if s.watch.missed() { note(NotificationSettings.availability, Assets.loc("DISCONNECTED"), s) } else { s.nextPoll = min(s.nextPoll, Date().addingTimeInterval(20)) }
        }
        // Retrying a wrong password is pointless. Editing the server or "Update Now" tries again.
        if e == .authentication { s.nextPoll = .distantFuture; s.addLog(Assets.loc("UPDATE-DISABLED")) }
    }

    func setServiceLED(_ s: ServerModel, _ on: Bool) {
        s.addLog(Assets.loc("CONFIG-REQUESTED"))
        background(s, { try $0.setServiceLED(on, $1) }) { r in
            if case .success = r { s.snapshot?.serviceLED = on; s.addLog(Assets.loc("CONFIG-SUCCESS")) } else { s.addLog(Assets.loc("CONFIG-FAILED"), color: .red) }
            NotificationCenter.default.post(name: .serverChanged, object: s)
        }
    }

    func power(_ s: ServerModel, _ op: PowerOperation, boot: BootOption, user: String, password: String) {
        let requested: [PowerOperation: String] = [.shutDown: "SHUTDWN-REQUESTED", .restart: "RESTART-REQUESTED", .powerOn: "POWERON-REQUESTED",
                                                   .shutDownNow: "SHUTDWN-IMMEDIATE-REQUESTED", .restartNow: "RESTART-IMMEDIATE-REQUESTED"]
        let success: [PowerOperation: String] = [.shutDown: "SHUTDWN-SUCCESS", .restart: "RESTART-SUCCESS", .powerOn: "POWERON-SUCCESS",
                                                 .shutDownNow: "SHUTDWN-IMMEDIATE-SUCCESS", .restartNow: "RESTART-SUCCESS"]
        s.addLog(Assets.loc(requested[op]!))
        s.powerExpected = Date().addingTimeInterval(900)
        let c = Credentials(host: s.config.address, user: user, password: password)
        background(s, { b, _ in try b.power(op, boot: boot, c) }) { r in
            switch r {
            case .success:
                if op.isGraceful {
                    // The LOM only accepts the request; whether the OS acts on it shows in the next updates.
                    s.addLog("Request accepted by the LOM. The server's operating system has to carry it out.")
                } else { s.addLog(Assets.loc(success[op]!)) }
                if !op.isGraceful { s.transition = (op == .shutDownNow ? "SHUTDWN-SUCCESS" : success[op]!, Date().addingTimeInterval(120)) }
                s.nextPoll = Date().addingTimeInterval(5)
            case .failure(let e):
                s.addLog(e == .authentication ? Assets.loc("CONNECT-AUTH") : "\(Assets.loc("CONFIG-FAILED")) (\(e))", color: .red)
            }
            NotificationCenter.default.post(name: .serverChanged, object: s)
        }
    }

    /// Runs in the server's queue, so polling pauses meanwhile.
    func configure<T>(_ s: ServerModel, _ work: @escaping (LOMConfigurator, Credentials) throws -> T, _ done: @escaping (Result<T, LOMError>) -> Void) {
        background(s, { try work(LOMConfigurator($0), $1) }, done)
    }

    func setClock(_ s: ServerModel, _ done: @escaping (LOMError?) -> Void) {
        background(s, { try $0.setClock($1) }) { [weak self] r in
            switch r {
            case .success: s.addLog("LOM clock set to the time of this Mac"); self?.updateNow(s); done(nil)
            case .failure(let e): s.addLog("LOM clock could not be set (\(e))", color: .red); done(e)
            }
        }
    }
    func clearEvents(_ s: ServerModel, _ done: @escaping (LOMError?) -> Void) {
        background(s, { try $0.clearEvents($1) }) { r in
            switch r {
            case .success: s.events = []; s.addLog("System event log cleared"); done(nil)
            case .failure(let e): s.addLog("System event log could not be cleared (\(e))", color: .red); done(e)
            }
        }
    }

    func resetECC(_ s: ServerModel, _ m: MemorySlot, _ done: @escaping () -> Void) {
        background(s, { try $0.resetECC($1, m) }) { [weak self] r in
            switch r {
            case .success: s.addLog("ECC error count of \(m.name.map(Assets.response) ?? "slot \(m.set + 1)") reset"); self?.updateNow(s)
            case .failure(let e): s.addLog("ECC error count could not be reset (\(SetupSheet.text(e)))", color: .red)
            }
            done()
        }
    }
    /// As in the original, the report goes to the log.
    func profilerReport(_ s: ServerModel) {
        guard !s.isFetchingReport else { return }
        s.isFetchingReport = true
        s.addLog(Assets.loc("PROFILE-REQUESTED"))
        background(s, { try $0.profilerReport($1) }) { r in
            s.isFetchingReport = false
            switch r {
            case .success(let p):
                s.log.append(NSAttributedString(string: p.text + "\n", attributes: [.font: NSFont.userFixedPitchFont(ofSize: 11) ?? .systemFont(ofSize: 11), .foregroundColor: NSColor.black]))
                s.addLog(p.isNew ? Assets.loc("PROFILE-RECEIVED") : "The server did not write a new report. The one above was stored in the LOM earlier.")
            case .failure(let e): s.addLog("\(Assets.loc("PROFILE-FAILED")) (\(SetupSheet.text(e)))", color: .red)
            }
            NotificationCenter.default.post(name: .serverChanged, object: s)
        }
    }

    func loadEvents(_ s: ServerModel, _ done: @escaping (LOMError?) -> Void) {
        background(s, { try $0.events($1) }) { r in
            switch r {
            case .success(let e): s.events = e; done(nil)
            case .failure(let e): done(e)
            }
        }
    }
}
