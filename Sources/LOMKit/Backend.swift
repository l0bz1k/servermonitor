import Foundation

/// Everything the application asks of a LOM. Calls block; the monitor runs them in the background.
public protocol LOMBackend: AnyObject {
    func poll(_ c: Credentials) throws -> Snapshot
    func events(_ c: Credentials) throws -> [SELEvent]
    func clearEvents(_ c: Credentials) throws
    /// Sets the LOM clock to the current time of this Mac.
    func setClock(_ c: Credentials) throws
    func setServiceLED(_ on: Bool, _ c: Credentials) throws
    func power(_ op: PowerOperation, boot: BootOption, _ c: Credentials) throws
    /// Raw requests in one session, for LOMConfigurator. The label appears in the diagnostics; the requests never do.
    func exchange(_ c: Credentials, _ requests: [[UInt8]], _ label: String) throws -> [RawReply]
    /// A request to the software on the server (LUN 2) instead of the LOM. False when nobody took it.
    func askServer(_ c: Credentials, _ request: [UInt8]) throws -> Bool
}

public final class IPMIToolBackend: LOMBackend {
    private let tool: IPMITool
    private let cacheDirectory: URL
    private var records: [SensorRecord]?
    private var sdrStamp: [UInt8]?
    private let id: String

    public init(tool: IPMITool, cacheDirectory: URL, id: String) {
        (self.tool, self.cacheDirectory, self.id) = (tool, cacheDirectory, id)
        try? FileManager.default.createDirectory(at: cacheDirectory, withIntermediateDirectories: true)
    }
    private var sdrFile: URL { cacheDirectory.appendingPathComponent("\(id).sdr") }

    private func run(_ c: Credentials, _ args: [String], label: String, timeout: TimeInterval = 30) throws -> ToolResult {
        do {
            let r = try tool.run(c, args, timeout: timeout)
            Diagnostics.shared.log(c.host, "ipmitool -I lanplus -H \(c.host) -U \(c.user) -E \(label) → exit \(r.exitCode), "
                + String(format: "%.2f s", r.duration) + (r.timedOut ? ", TIMED OUT" : ""))
            if var e = IPMITool.sessionError(r) {
                if e == .unreachable { e = try reason(c, args) }
                Diagnostics.shared.log(c.host, "communication error: \(e)")
                throw e
            }
            return r
        } catch let e as LOMError { throw e } catch { throw LOMError.command(error.localizedDescription) }
    }

    /// Without -v ipmitool reports a refused login in the same words as a silent LOM.
    private func reason(_ c: Credentials, _ args: [String]) throws -> LOMError {
        guard LOMScanner.answers(c.host) else { return .unreachable }
        if !args.contains("-v") {
            let r = try tool.run(c, ["-v", "raw", "0x06", "0x01"])
            guard let e = IPMITool.sessionError(r) else { return .unreachable }     // it works now, the next poll will do
            if e != .unreachable { return e }
        }
        return .command("the LOM answers but opens no session")
    }

    /// Sends several raw requests in one IPMI session.
    func batch(_ c: Credentials, _ requests: [[UInt8]], label: String) throws -> [RawReply] {
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("lom-\(UUID().uuidString)")
        let text = requests.map { "raw " + $0.map { String(format: "0x%02x", $0) }.joined(separator: " ") }.joined(separator: "\n") + "\n"
        // Some requests contain a new LOM password: only this user may read the file, which lives for one session.
        guard FileManager.default.createFile(atPath: f.path, contents: Data(text.utf8), attributes: [.posixPermissions: 0o600]) else { throw LOMError.command("temporary file could not be written") }
        defer { try? FileManager.default.removeItem(at: f) }
        let r = try run(c, ["-v", "exec", f.path], label: "-v exec <\(label): \(requests.count) raw requests>", timeout: 30 + 0.3 * Double(requests.count))
        let replies = try ExecTranscript.parse(r)
        guard replies.count == requests.count else {
            throw LOMError.malformed("\(replies.count) of \(requests.count) requests were answered")
        }
        let refused = replies.filter { $0.data == nil }.count
        Diagnostics.shared.log(c.host, "parsed \(replies.count) replies, \(refused) refused by the LOM")
        return replies
    }

    public func exchange(_ c: Credentials, _ requests: [[UInt8]], _ label: String) throws -> [RawReply] { try batch(c, requests, label: label) }

    public func askServer(_ c: Credentials, _ request: [UInt8]) throws -> Bool {
        let r = request.map { String(format: "0x%02x", $0) }
        // One try only: every repetition would make the server work again.
        return try run(c, ["-R", "1", "-N", "10", "-l", "2", "raw"] + r, label: "-R 1 -N 10 -l 2 raw \(r.joined(separator: " "))", timeout: 60).exitCode == 0
    }

    /// The SDR repository describes the sensors and does not change between polls, so it is read once.
    private func loadRecords(_ c: Credentials) throws -> [SensorRecord] {
        if let records { return records }
        let tmp = cacheDirectory.appendingPathComponent("\(id).sdr.new")
        try? FileManager.default.removeItem(at: tmp)
        _ = try run(c, ["sdr", "dump", tmp.path], label: "sdr dump <cache>", timeout: 60)
        guard let data = try? Data(contentsOf: tmp) else { throw LOMError.command("SDR repository could not be read") }
        let r = try SDRParser.parse(data)
        try? FileManager.default.removeItem(at: sdrFile)
        try? FileManager.default.moveItem(at: tmp, to: sdrFile)
        Diagnostics.shared.log(c.host, "parsed \(r.count) sensor records")
        records = r
        return r
    }

    public func poll(_ c: Credentials) throws -> Snapshot {
        var recs = try loadRecords(c)
        var apple = AppleInfoCollector()
        func round() throws -> [RawReply] {
            let info = apple.pending
            let base = Interpreter.pollRequests(recs)
            let replies = try batch(c, base + info.map { AppleInfoCollector.request($0.0, block: $0.1) }, label: "poll")
            apple.absorb(zip(info, replies.dropFirst(base.count)).map { ($0.0, $0.1, $1.data) })
            return Array(replies.prefix(base.count))
        }
        var replies = try round()
        // Bytes 5…12 of SDR Repository Info are the last addition and erase times.
        let stamp = replies.first { $0.request == [0x0A, 0x20] }?.data
        if let old = sdrStamp, let stamp, old != stamp {
            Diagnostics.shared.log(c.host, "SDR repository changed, reading it again")
            records = nil
            recs = try loadRecords(c)
            apple = AppleInfoCollector()
            replies = try round()
        }
        sdrStamp = stamp ?? sdrStamp
        var rounds = 0
        while !apple.pending.isEmpty, rounds < 40 {
            let info = apple.pending
            let r = try batch(c, info.map { AppleInfoCollector.request($0.0, block: $0.1) }, label: "Apple system info")
            apple.absorb(zip(info, r).map { ($0.0, $0.1, $1.data) })
            rounds += 1
        }
        let s = try Interpreter.snapshot(records: recs, replies: replies, apple: apple)
        Diagnostics.shared.log(c.host, "power \(s.poweredOn ? "on" : "off"), overall \(s.overall), \(s.unavailable.count) sensors without reading, "
            + "Apple system info \(s.hasSystemInfo ? "present" : "empty")")
        return s
    }

    public func events(_ c: Credentials) throws -> [SELEvent] {
        var args = ["-c", "sel", "elist"]
        if FileManager.default.fileExists(atPath: sdrFile.path) { args = ["-S", sdrFile.path] + args }
        let r = try run(c, args, label: "-c sel elist", timeout: 120)
        let e = SELParser.parse(r.stdout)
        Diagnostics.shared.log(c.host, "parsed \(e.count) system events")
        return e
    }

    private func send(_ c: Credentials, _ requests: [[UInt8]], label: String) throws {
        for r in try batch(c, requests, label: label) where r.data == nil {
            throw LOMError.command(r.completionCode.map { String(format: "completion code 0x%02X", $0) } ?? "no reply")
        }
    }

    public func clearEvents(_ c: Credentials) throws {
        // ipmitool takes the reservation the LOM requires. The LOM erases in the background, so the result is checked.
        let r = try run(c, ["sel", "clear"], label: "sel clear", timeout: 60)
        guard r.exitCode == 0 else { throw LOMError.command("sel clear failed") }
        for _ in 0..<10 {
            Thread.sleep(forTimeInterval: 1)
            if let d = try batch(c, [[0x0A, 0x40]], label: "SEL info").first?.data, d.count >= 3, d[1] == 0, d[2] == 0 { return }
        }
        throw LOMError.command("the log still contains events")
    }

    /// Set SEL Time: seconds since 1970, UTC, little endian. The same convention `ipmitool sel time get` uses.
    static func clockRequest(_ d: Date) -> [UInt8] {
        let t = UInt32(d.timeIntervalSince1970.rounded())
        return [0x0A, 0x49] + (0..<4).map { UInt8(truncatingIfNeeded: t >> (8 * $0)) }
    }
    public func setClock(_ c: Credentials) throws { try send(c, [Self.clockRequest(Date())], label: "set clock") }

    public func setServiceLED(_ on: Bool, _ c: Credentials) throws {
        // Chassis Identify: interval 1 with "force on", or interval 0 to switch it off.
        try send(c, [on ? [0x00, 0x04, 0x01, 0x01] : [0x00, 0x04, 0x00]], label: "chassis identify")
    }

    public func power(_ op: PowerOperation, boot: BootOption, _ c: Credentials) throws {
        // Like the original: boot options first (failures there do not stop the operation), then the operation.
        if op != .shutDown && op != .shutDownNow { _ = try batch(c, boot.commands, label: "boot option \(boot)") }
        try send(c, [op.command], label: "power \(op.rawValue)")
    }
}

/// Mock backend for UI work without hardware: replays data recorded from an Xserve. Never contacts a LOM.
public final class RecordedBackend: LOMBackend {
    private let records: [SensorRecord]
    private var replies: [RawReply]
    /// For trying out notifications: the LOM is silent.
    public var isSilent = false
    /// The recorded values move a little with every poll, so that the graphs show something.
    public var isLively = false
    private var polls = 0
    public func replace(_ request: [UInt8], _ d: [UInt8]) { replies = replies.map { $0.request == request ? RawReply(request: request, data: d, completionCode: 0) : $0 } }
    private var log: [SELEvent]
    private var clockIsSet = false
    /// Adds what hwmond would write, for the mock: the recording is from a server without it.
    public var extra: ((inout Snapshot) -> Void)?
    private var lom: SimulatedLOM?
    private var led = false
    private var on: Bool

    /// `overrides` replaces recorded reply bytes, to show warnings, failures and a server that is switched off.
    public init(directory: URL, overrides: [[UInt8]: [UInt8]] = [:], poweredOn: Bool = true) throws {
        func text(_ n: String) throws -> String { try String(contentsOf: directory.appendingPathComponent(n), encoding: .utf8) }
        records = try SDRParser.parse(Data(contentsOf: directory.appendingPathComponent("sdr.bin")))
        replies = try ExecTranscript.parse(ToolResult(stdout: text("poll.out"), stderr: text("poll.err"), exitCode: 0)).map {
            RawReply(request: $0.request, data: overrides[$0.request] ?? $0.data, completionCode: $0.completionCode)
        }
        log = SELParser.parse(try text("sel.csv"))
        on = poweredOn
    }
    public func poll(_ c: Credentials) throws -> Snapshot {
        if isSilent { throw LOMError.unreachable }
        let current = on ? replies : replies.map { r -> RawReply in
            if r.request == [0x00, 0x01] { return RawReply(request: r.request, data: [0x00, 0x00, 0x40], completionCode: 0) }
            return r.request.first == 0x04 ? RawReply(request: r.request, data: [0x00, 0x20, 0xC0], completionCode: 0) : r
        }
        polls += 1
        let moving = !isLively ? current : current.map { r -> RawReply in
            guard r.request.count == 3, r.request[0] == 0x04, var d = r.data, d.count > 1, (10...240).contains(d[0]), records.first(where: { $0.number == r.request[2] })?.eventType == 1 else { return r }
            let n = Double(r.request[2]), k = Double(polls)
            d[0] = UInt8(Double(d[0]) + (2.2 * sin(k / 5 + n) + 1.3 * sin(k / 1.7 + 2 * n)).rounded())
            return RawReply(request: r.request, data: d, completionCode: r.completionCode)
        }
        var s = try Interpreter.snapshot(records: records, replies: moving, apple: AppleInfoCollector())
        s.serviceLED = led
        if on { extra?(&s) }
        if clockIsSet { s.lomClock = Date() }
        return s
    }
    public func events(_ c: Credentials) throws -> [SELEvent] { log }
    public func clearEvents(_ c: Credentials) throws { log = [] }
    public func setClock(_ c: Credentials) throws { clockIsSet = true }
    public func setServiceLED(_ on: Bool, _ c: Credentials) throws { led = on }
    public func exchange(_ c: Credentials, _ requests: [[UInt8]], _ label: String) throws -> [RawReply] {
        if lom == nil {
            lom = SimulatedLOM(address: c.host, user: c.user, password: c.password)
            lom?.users[3] = ("operator", "12345678", 2, true)
        }
        return try lom!.exchange(c, requests, label)
    }
    public func askServer(_ c: Credentials, _ request: [UInt8]) throws -> Bool { false }
    public func power(_ op: PowerOperation, boot: BootOption, _ c: Credentials) throws { on = !(op == .shutDown || op == .shutDownNow) }
}
