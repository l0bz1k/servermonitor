import Foundation

/// The mail client inside the LOM. It works without this program and without any software on the server.
public struct LOMMail: Equatable {
    /// The LOM mails events itself. When off, the texts stay stored in it.
    public var isOn = false
    public var from = "", subject = "", smtpServer = ""
    public var recipients: [String] = []
    /// Kinds of devices whose events are mailed.
    public var devices: Set<StatusType> = []
    public init() {}

    public static let maximumLength = 64

    /// nil when the LOM can store and use these settings.
    public func problem(limit: Int) -> String? {
        for (n, t) in [("From", from), ("Subject", subject), ("SMTP Server", smtpServer)] + recipients.map({ ("To", $0) }) {
            if t.utf8.count > Self.maximumLength { return "\(n): the LOM stores at most \(Self.maximumLength) characters." }
            if !t.utf8.allSatisfy({ (0x20...0x7E).contains($0) }) { return "\(n): the LOM accepts only Latin letters, digits and signs." }
        }
        if let bad = ([from] + recipients).first(where: { !$0.isEmpty && !Self.isValidAddress($0) }) { return "“\(bad)” is not a valid email address." }
        if recipients.count > limit { return "The LOM can write to at most \(limit) recipients." }
        if !smtpServer.isEmpty, smtpServer.contains(":") || !IPMITool.isValidHost(smtpServer) { return "The SMTP server must be a name or an IP address. The LOM cannot use a port number." }
        guard isOn else { return nil }
        if from.isEmpty { return "Enter an address in the From field." }
        if recipients.isEmpty { return "Click Add and enter the address of a recipient." }
        if smtpServer.isEmpty { return "Enter the name or address of your mail server." }
        if devices.isEmpty { return "Choose at least one kind of device." }
        return nil
    }
    public static func isValidAddress(_ a: String) -> Bool {
        let p = a.split(separator: "@", omittingEmptySubsequences: false)
        return p.count == 2 && !p[0].isEmpty && !p[1].isEmpty && a.utf8.allSatisfy { $0 > 0x20 && $0 < 0x7F && !"<>\"\\,;:()[]".utf8.contains($0) }
    }
}

/// A reading of the LOM, with what is needed to write it back.
public struct LOMMailState: Equatable {
    struct Filter: Equatable { let number, config, sensorType: UInt8 }
    public var mail = LOMMail()
    /// Recipients the LOM can write to.
    public var limit: Int { min(sets, 4, policyEntries.count) }
    /// Places for recipients in the LOM.
    var sets = 0
    var channel: UInt8 = 0
    var filters: [Filter] = []
    /// Entries in the table of alert policies. It differs between LOMs; nil when the LOM does not tell.
    var policyCount: Int?
    var policies: [UInt8: [UInt8]] = [:]
    /// Entry for each recipient. The original always takes 2, 4, 6, 8 and clears the odd ones, whether the LOM has them or not.
    var policyEntries: [UInt8] { Array([2, 4, 6, 8, 3, 5, 7, 9, 1].filter { Int($0) <= policyCount ?? 9 }.prefix(4)) }
    /// Blocks in use, by parameter and set: a shorter text must not leave the end of the old one.
    var used: [[UInt8]: Int] = [:]
}

private extension StatusType {
    /// IPMI sensor type of an event filter → kind of device, as in the original.
    init?(sensorType: UInt8) {
        let k: [UInt8: StatusType] = [0x01: .temperature, 0x02: .power, 0x04: .blowers, 0x05: .security, 0x08: .power, 0x0C: .memory, 0x0D: .drives, 0x1B: .network]
        guard let t = k[sensorType] else { return nil }
        self = t
    }
}

/// The requests and their order are the original's (netFn 0x30, 0xB2/0xB3, and the event filters and alert destinations of IPMI).
/// This program adds the reading before and after, and the check of every reply.
public extension LOMConfigurator {
    private static let destinations = 4

    func readMail(_ c: Credentials) throws -> LOMMailState {
        var s = LOMMailState()
        let ids = (1...7).map { UInt8($0) }
        let a = try exchange(c, [[0x06, 0x01], [0x30, 0xB2, 0, 2, 0, 0], [0x04, 0x10], [0x04, 0x13, 8, 0, 0]] + ids.map { [0x06, 0x42, $0] }, "LOM mail")
        guard let d = a[0].data, d.count >= 9, Int(d[6]) | Int(d[7]) << 8 | Int(d[8] & 0xF) << 16 == 63 else { throw LOMError.command("this is not an Apple LOM") }
        guard let n = a[1].data, n.count >= 2, n[1] > 0 else { throw LOMError.command("this LOM cannot send mail") }
        guard let lan = zip(ids, a[4...]).first(where: { [4, 6].contains(($0.1.data.flatMap { $0.count > 1 ? $0[1] : nil } ?? 0) & 0x7F) })?.0 else { throw LOMError.command("the LOM reports no network channel") }
        s.channel = lan
        s.sets = min(Int(n[1]), 16)
        let filters = a[2].data.flatMap { $0.count > 2 ? Int($0[2] & 0x7F) : nil } ?? 0

        s.policyCount = a[3].data.flatMap { $0.count > 1 ? Int($0[1] & 0x7F) : nil }.flatMap { $0 > 0 ? $0 : nil }

        var keys: [[UInt8]] = [[3, 0], [5, 0], [7, 0]]
        for i in 0..<s.sets { keys.append([4, UInt8(i)]) }
        let blocks = LOMMail.maximumLength / 16
        let texts: [[UInt8]] = keys.flatMap { (k: [UInt8]) -> [[UInt8]] in (1...blocks).map { (b: Int) -> [UInt8] in [0x30, 0xB2, 0, k[0], k[1], UInt8(b)] } }
        let events: [[UInt8]] = filters > 0 ? (1...filters).map { [0x04, 0x13, 6, UInt8($0), 0] } : []
        let destination: [UInt8] = [0x0C, 0x02, lan, 0x12, 1, 0]
        let numbers = (1...UInt8(min(s.policyCount ?? 9, 9))).map { $0 }
        let policies: [[UInt8]] = numbers.map { [0x04, 0x13, 9, $0, 0] }
        let b = try exchange(c, texts + events + policies + [destination], "LOM mail settings")
        for (n, r) in zip(numbers, b[(texts.count + events.count)...]) { if let x = r.data, x.count >= 5, x[1] & 0x7F == n { s.policies[n] = Array(x[2...4]) } }

        var text: [[UInt8]: String] = [:]
        for (i, k) in keys.enumerated() {
            var t: [UInt8] = []
            for r in b[(i * blocks)..<((i + 1) * blocks)] {
                guard let x = r.data?.dropFirst(), let f = x.first, f != 0 else { break }
                t += x
                s.used[k, default: 0] += 1
                if x.count < 16 { break }
            }
            text[k] = String(decoding: t.prefix { $0 != 0 }, as: UTF8.self)
        }
        s.mail.from = text[[3, 0]] ?? ""; s.mail.subject = text[[5, 0]] ?? ""; s.mail.smtpServer = text[[7, 0]] ?? ""
        s.mail.recipients = keys.dropFirst(3).compactMap { text[$0] }.filter { !$0.isEmpty }
        for (i, r) in b[texts.count..<(texts.count + events.count)].enumerated() {
            // revision, number, configuration, action, policy, severity, generator (2), sensor type, …
            guard let x = r.data, x.count >= 10, Int(x[1] & 0x7F) == i + 1 else { continue }
            s.filters.append(.init(number: UInt8(i + 1), config: x[2], sensorType: x[8]))
            if x[2] & 0xC0 == 0xC0, let t = StatusType(sensorType: x[8]) { s.mail.devices.insert(t) }
        }
        if let x = b.last?.data, x.count >= 3 { s.mail.isOn = x[2] & 7 == 6 } else { throw LOMError.command("the LOM did not return its alert settings") }
        return s
    }

    static func mailText(_ parameter: UInt8, _ set: UInt8, _ t: String, used: Int = 0) -> [[UInt8]] {
        let b = Array(t.utf8.prefix(LOMMail.maximumLength)), n = (b.count + 15) / 16
        guard max(n, used) > 0 else { return [] }
        return (0..<max(n, used)).map { i in
            let part = Array(b.dropFirst(i * 16).prefix(16))
            return [0x30, 0xB3, parameter, set, UInt8(i + 1)] + part + [UInt8](repeating: 0, count: 16 - part.count)
        }
    }

    /// `name` is what the LOM calls the server in its messages. `address` is that of the mail server; the LOM does not ask a DNS server.
    internal func mailRequests(_ old: LOMMailState, _ m: LOMMail, name: String, address: IPv4) -> [([UInt8], String)] {
        var q: [([UInt8], String)] = []
        func text(_ p: UInt8, _ set: Int, _ t: String, _ what: String) {
            q += Self.mailText(p, UInt8(set), t, used: old.used[[p, UInt8(set)]] ?? 0).map { ($0, what) }
        }
        let plain = String(decoding: name.utf8.map { (0x20...0x7E).contains($0) ? $0 : UInt8(ascii: "?") }, as: UTF8.self)
        q += Self.mailText(1, 0, plain, used: LOMMail.maximumLength / 16).map { ($0, "name of the server") }
        for (i, r) in m.recipients.enumerated() {
            text(4, i, r, "recipient")
            text(3, i, m.from, "sender")
            text(5, i, m.subject, "subject")
            if !m.smtpServer.isEmpty {
                q.append(([0x30, 0xB3, 6, UInt8(i), 1], "mail server"))
                text(7, i, m.smtpServer, "mail server")
            }
        }
        let count = m.recipients.count
        // Without a recipient the other texts are still kept in the first set.
        if count == 0 { text(4, 0, "", "recipient"); text(3, 0, m.from, "sender"); text(5, 0, m.subject, "subject"); text(7, 0, m.smtpServer, "mail server") }
        for i in max(count, 1)..<max(old.sets, max(count, 1)) {
            for p: UInt8 in [4, 3, 5, 7] { for b in 1...UInt8(LOMMail.maximumLength / 16) { q.append(([0x30, 0xB3, p, UInt8(i), b] + [UInt8](repeating: 0, count: 16), "unused recipient")) } }
        }
        let ch = old.channel
        let entries = old.policyEntries
        func policy(_ n: UInt8, _ d: UInt8?) { q.append(([0x04, 0x12, 9, n, d == nil ? 0 : 0x18, d.map { ch << 4 | $0 } ?? 0, 0], "alert policy \(n)")) }
        for i in 1...Self.destinations {
            let on = m.isOn && i <= count, d = UInt8(i)
            if on { policy(entries[i - 1], d) }
            q.append(([0x0C, 0x01, ch, 0x12, d, on ? 6 : 0, 0, 0], "alert destination"))
            q.append(([0x0C, 0x01, ch, 0x13, d, 0, 0] + (on ? address.bytes : [0, 0, 0, 0]) + [0, 0, 0, 0, 0, 0], "alert destination"))
        }
        let taken = m.isOn ? entries.prefix(count) : []
        // Entry 1 is not the original's; it is touched only where a short table makes this program use it.
        for n: UInt8 in 1...9 where Int(n) <= old.policyCount ?? 9 && !taken.contains(n) && (n > 1 || entries.contains(1)) { policy(n, nil) }
        for i: UInt8 in 0..<4 { q.append(([0x0C, 0x01, ch, 0xC4, i + 1, i], "alert destination")) }
        var supply = false
        for f in old.filters where f.config & 0x40 != 0 {
            if f.sensorType == 8 { supply = true }
            if let t = StatusType(sensorType: f.sensorType) { q.append(([0x04, 0x12, 7, f.number, m.devices.contains(t) ? 0xC0 : 0x40], "event filter")) }
        }
        // Older LOMs have no ready-made filter for power supplies. The original puts one of its own into a free place.
        if !supply, m.devices.contains(.power), let f = old.filters.first(where: { $0.config & 0xC0 == 0 }) {
            q.append(([0x04, 0x12, 6, f.number, 0xC0, 1, 1, 0, 0xFF, 0xFF, 8, 0xFF, 0x6F, 0x7E, 0] + [UInt8](repeating: 0, count: 9), "event filter"))
        }
        return q
    }

    /// Writes the settings and returns what the LOM reports afterwards.
    @discardableResult
    func change(_ c: Credentials, _ old: LOMMailState, mail m: LOMMail, name: String, resolve: (String) -> IPv4? = LOMConfigurator.resolve) throws -> LOMMailState {
        if let p = m.problem(limit: old.limit) { throw LOMError.command(p) }
        var address = IPv4([0, 0, 0, 0])
        if m.isOn {
            guard let a = IPv4(m.smtpServer) ?? resolve(m.smtpServer) else { throw LOMError.command("the address of the mail server “\(m.smtpServer)” could not be found") }
            address = a
        }
        let work = mailRequests(old, m, name: name, address: address)
        // One session, as in the original: lock, settings, unlock.
        let r = try exchange(c, [[0x30, 0xB3, 0, 1]] + work.map(\.0) + [[0x30, 0xB3, 0, 0]], "LOM mail settings")
        if r[0].data == nil { throw LOMError.command("another program is changing the mail settings of this LOM. Try again in a minute") }
        for (x, (q, what)) in zip(r.dropFirst(), work) where x.data == nil {
            // Clearing goes on until the LOM says that there is no such block.
            if q[0] == 0x30, q.count == 21, q.dropFirst(5).allSatisfy({ $0 == 0 }), x.completionCode != nil { continue }
            guard let cc = x.completionCode else { throw LOMError.timeout }
            // Switching off what this LOM does not have, and the order of the destinations. The original does not look at any of these replies.
            if (q[0] == 0x04 && q[2] == 9 && q[4] == 0) || (q[0] == 0x0C && (q[3] == 0xC4 || q.dropFirst(5).allSatisfy { $0 == 0 })) { continue }
            throw LOMError.command("the LOM refused the \(what)" + String(format: " (completion code 0x%02X, request ", cc) + q.map { String(format: "%02X", $0) }.joined(separator: " ") + ")")
        }
        let now = try readMail(c)
        if m.isOn, !now.policies.isEmpty, let i = m.recipients.indices.first(where: { now.policies[old.policyEntries[$0]].map { $0[0] & 8 == 0 } ?? true }) {
            throw LOMError.command("the LOM did not switch on the alert policy for \(m.recipients[i])")
        }
        var want = m
        // Kinds without a filter in this LOM cannot be reported.
        want.devices = want.devices.filter { t in now.filters.contains { StatusType(sensorType: $0.sensorType) == t && $0.config & 0x40 != 0 } }
        guard now.mail == want else { throw LOMError.command("the LOM reports other mail settings than the ones just written") }
        return now
    }

    /// Asks the LOM for a test alert to every recipient (IPMI "Alert Immediate") and waits for its result.
    /// Returns an error text by recipient, nil for a message the mail server took.
    func testMail(_ c: Credentials, _ s: LOMMailState) throws -> [String?] {
        guard s.mail.isOn, !s.mail.recipients.isEmpty else { throw LOMError.command("the LOM does not send mail") }
        // The status belongs to the channel, not to a recipient. A LOM may stop answering while it talks to the mail server,
        // so a missing reply is no error here: nil.
        func ask(_ operation: UInt8) throws -> RawReply? {
            do {
                let r = try exchange(c, [[0x04, 0x16, s.channel, operation, 0]], "test alert")[0]
                return r.completionCode == nil ? nil : r
            } catch let e as LOMError {
                switch e {
                case .authentication, .toolMissing, .invalidAddress, .malformed: throw e
                default: return nil
                }
            }
        }
        enum End { case status(UInt8), running, silent }
        func finish() throws -> End {
            let limit = Date().addingTimeInterval(150)
            var end = End.silent, empty = 0
            for _ in 0..<40 where Date() < limit {
                wait(3)
                guard let r = try ask(0x40) else { continue }
                guard let x = r.data?.first else { throw LOMError.command("the LOM does not report the result of the test") }
                if x == 0xFF { end = .running; continue }
                // "No status" right after the start only means that nothing is known yet.
                empty += 1
                if x != 0 || empty == 4 { return .status(x) }
            }
            return end
        }
        return try (1...s.mail.recipients.count).map { i in
            // An earlier message may still occupy the LOM, for example one the mail server broke off.
            if let x = try ask(0x40)?.data?.first, x != 0xFF {} else { _ = try finish() }
            _ = try ask(0x80)
            let r = try ask(UInt8(i))
            // ipmitool repeats a request that is not answered in time. 0x81, "already in progress", can therefore mean this very message.
            switch r?.completionCode {
            case nil, 0?, 0x81?: break
            case 0x82?: return "the LOM sends no test while another program is connected to it"
            case let cc?: return String(format: "the LOM refused the test (completion code 0x%02X)", cc)
            }
            let end = try finish()
            _ = try ask(0x80)
            switch end {
            case .status(1): return nil
            case .status(2), .status(3): return "the mail server \(s.mail.smtpServer) did not take the message"
            case .status(0) where r?.completionCode != 0x81: return "the LOM reports no result. Look into the mailbox and the log of \(s.mail.smtpServer)"
            case .status(0), .running: return Self.mailIsStuck
            case .status(let x): return String(format: "the LOM reports status 0x%02X", x)
            case .silent: return "the LOM has not answered since the test began. It probably cannot reach \(s.mail.smtpServer). A mail server on its own Xserve is never reachable for a LOM"
            }
        }
    }
    /// Result of a test when the LOM does not get rid of a message. Only a restart of the LOM helps then.
    static let mailIsStuck = "the LOM does not finish sending a message"

    static func resolve(_ host: String) -> IPv4? {
        var hints = addrinfo(), res: UnsafeMutablePointer<addrinfo>?
        hints.ai_family = AF_INET; hints.ai_socktype = SOCK_STREAM
        guard getaddrinfo(host, nil, &hints, &res) == 0, let r = res else { return nil }
        defer { freeaddrinfo(res) }
        return r.pointee.ai_addr.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { p in withUnsafeBytes(of: p.pointee.sin_addr.s_addr) { IPv4(Array($0)) } }
    }
}
