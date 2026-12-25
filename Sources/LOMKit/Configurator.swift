import Foundation

public struct IPv4: Equatable, CustomStringConvertible {
    public let bytes: [UInt8]
    public init(_ b: [UInt8]) { bytes = b.count == 4 ? b : [0, 0, 0, 0] }
    public init?(_ s: String) {
        let p = s.trimmingCharacters(in: .whitespaces).split(separator: ".", omittingEmptySubsequences: false)
        let b = p.compactMap { $0.count <= 3 && $0.allSatisfy(\.isNumber) ? UInt8($0) : nil }
        guard p.count == 4, b.count == 4 else { return nil }
        bytes = b
    }
    public var value: UInt32 { bytes.reduce(0) { $0 << 8 | UInt32($1) } }
    public var description: String { bytes.map(String.init).joined(separator: ".") }
}

public struct LOMAddress: Equatable {
    public var ip, mask, router: IPv4
    public init(ip: IPv4, mask: IPv4, router: IPv4) { (self.ip, self.mask, self.router) = (ip, mask, router) }

    /// nil when a LOM can use these values, otherwise a text for the user.
    public var problem: String? {
        let a = ip.value, m = mask.value, g = router.value, host = a & ~m
        if m == 0 || ~m & (~m &+ 1) != 0 { return "The subnet mask is not valid." }
        if a >> 24 == 0 || a >> 24 == 127 || a >> 28 >= 14 || host == 0 || host == ~m { return "The IP address cannot be used for a computer." }
        if g != 0, g & m != a & m || g == a { return "The router is not in the same subnet as the IP address." }
        return nil
    }
}

public struct LOMChannel: Equatable {
    public let number: UInt8
    public var usesDHCP: Bool
    public var address: LOMAddress
    public let ethernetID: String
}

public struct LOMAccount: Equatable {
    /// Privilege levels the original offers.
    public enum Kind: UInt8, CaseIterable { case administrator = 4, user = 2, disabled = 15 }
    public let id: Int
    public var name: String
    public var level: UInt8
    /// Set only when the password is to be changed. A LOM never reveals passwords.
    public var newPassword: String?
    public init(id: Int, name: String, level: UInt8, newPassword: String? = nil) { (self.id, self.name, self.level, self.newPassword) = (id, name, level, newPassword) }
}

public struct LOMSetup: Equatable {
    public var channels: [LOMChannel] = []
    /// Index of the channel this connection uses.
    public var current = 0
    /// Ethernet port of the single channel (Xserve Early 2009). nil when it cannot be chosen.
    public var port: Int?
    /// Name of the server as the LOM stores it. hwmond writes it on Mac OS X Server, elsewhere it is empty until somebody sets it.
    public var name: String?
    public var accounts: [LOMAccount] = []
    public var maximumAccounts = 0
    /// Account 1 has no name and is never offered.
    public var freeAccountID: Int? { maximumAccounts < 2 ? nil : (2...maximumAccounts).first { i in !accounts.contains { $0.id == i } } }
}

/// Reads and changes the network settings and accounts of a LOM over the network.
/// The requests are the original's. The order differs where the original works on the Xserve itself:
/// whatever can end the connection is sent last, and every change is read back.
public struct LOMConfigurator {
    public typealias Exchange = (Credentials, [[UInt8]], String) throws -> [RawReply]
    let exchange: Exchange
    let wait: (TimeInterval) -> Void
    let answersPing: (String) -> Bool

    public init(exchange: @escaping Exchange, wait: @escaping (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) },
                answersPing: @escaping (String) -> Bool = LOMConfigurator.ping) {
        (self.exchange, self.wait, self.answersPing) = (exchange, wait, answersPing)
    }
    public init(_ b: LOMBackend) { self.init(exchange: b.exchange) }

    public static func ping(_ host: String) -> Bool {
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/sbin/ping")
        p.arguments = ["-c", "2", "-t", "3", "-o", host]
        (p.standardOutput, p.standardError) = (FileHandle.nullDevice, FileHandle.nullDevice)
        guard (try? p.run()) != nil else { return false }
        p.waitUntilExit()
        return p.terminationStatus == 0
    }

    // MARK: Reading

    public func read(_ c: Credentials) throws -> LOMSetup {
        let ids = (1...7).map { UInt8($0) }
        let first = try exchange(c, [[0x06, 0x01], [0x06, 0x42, 0x0E], [0x36, 0x20, 0x01]] + ids.map { [0x06, 0x42, $0] }, "LOM channels")
        guard let device = first[0].data, device.count >= 11, Int(device[6]) | Int(device[7]) << 8 | Int(device[8] & 0xF) << 16 == 63
        else { throw LOMError.command("this is not an Apple LOM") }
        var s = LOMSetup()
        let lan = zip(ids, first[3...]).filter { [4, 6].contains(($0.1.data.flatMap { $0.count > 1 ? $0[1] : nil } ?? 0) & 0x7F) }.map(\.0)
        guard !lan.isEmpty else { throw LOMError.command("the LOM reports no network channel") }
        if let d = first[1].data, let b = d.first { s.current = lan.firstIndex(of: b & 0xF) ?? 0 }
        if device[9] == 4, device[10] == 0, lan.count == 1 { s.port = first[2].data?.first.map(Int.init) }

        let parameters: [UInt8] = [4, 3, 6, 12, 5]
        let second = try exchange(c, lan.flatMap { ch in parameters.map { [0x0C, 0x02, ch, $0, 0, 0] } } + [[0x06, 0x44, lan[s.current], 1]], "LOM network settings")
        for (i, ch) in lan.enumerated() {
            let v = try (0..<5).map { k -> [UInt8] in
                guard let d = second[i * 5 + k].data, d.count > [1, 4, 4, 4, 6][k] else { throw LOMError.command("the LOM did not return its network settings") }
                return Array(d.dropFirst())
            }
            s.channels.append(LOMChannel(number: ch, usesDHCP: v[0][0] & 0xF == 2, address: LOMAddress(ip: IPv4(v[1]), mask: IPv4(v[2]), router: IPv4(v[3])),
                                         ethernetID: v[4].map { String(format: "%02x", $0) }.joined(separator: ":")))
        }
        s.name = try readName(c)
        guard let u = second.last?.data, u.count >= 4 else { throw LOMError.command("the LOM did not return its accounts") }
        s.maximumAccounts = min(Int(u[0] & 0x3F), 63)
        guard s.maximumAccounts > 1 else { return s }
        let users = (2...s.maximumAccounts).map { UInt8($0) }
        let third = try exchange(c, users.flatMap { [[0x06, 0x46, $0], [0x06, 0x44, lan[s.current], $0]] }, "LOM accounts")
        for (i, id) in users.enumerated() {
            guard let n = third[i * 2].data, let a = third[i * 2 + 1].data, a.count >= 4 else { continue }
            let name = String(decoding: n.prefix { $0 != 0 }, as: UTF8.self)
            if !name.isEmpty { s.accounts.append(LOMAccount(id: Int(id), name: name, level: a[3] & 0xF)) }
        }
        return s
    }

    // MARK: Name

    public static let maximumName = 64

    private func readName(_ c: Credentials) throws -> String? {
        let parameter = AppleParameter.systemName.rawValue
        var data: [UInt8] = [], total = 0
        for (i, r) in try exchange(c, (0..<3).map { [0x36, 0x02, 0x00, parameter, 0, $0] }, "server name").enumerated() {
            guard let d = r.data, d.count > (i == 0 ? 2 : 1) else { break }
            if i == 0 { total = Int(d[1]) | Int(d[2]) << 8 }
            data += d.dropFirst(i == 0 ? 3 : 1)
        }
        guard total > 0, data.count >= total else { return nil }
        return AppleRecord(Array(data.prefix(total)), size: 0, strings: 1)?.strings[0]
    }

    /// nil when the LOM can store the name.
    public static func nameProblem(_ n: String) -> String? {
        if n.utf8.count > maximumName { return "The name may have at most \(maximumName) characters. Cyrillic letters count twice." }
        return n.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x7F } ? "The name contains a character that cannot be used." : nil
    }

    /// An empty name removes it. `mailName` is what the LOM calls the server in its mail; LOMs without a mail client refuse that part.
    public func change(_ c: Credentials, name: String, mailName: String) throws {
        if let p = Self.nameProblem(name) { throw LOMError.command(p) }
        // Encoding 1 is UTF-8. The length includes the terminating zero.
        let text = Array(name.utf8) + [0]
        try send(c, AppleParameter.systemName.write([1, UInt8(text.count)] + text).map { ($0, "server name") }, "server name")
        guard try readName(c) ?? "" == name else { throw LOMError.command("the LOM reports another name than the one just written") }
        let plain = String(decoding: mailName.unicodeScalars.map { (0x20...0x7E).contains($0.value) ? UInt8($0.value) : UInt8(ascii: "?") }, as: UTF8.self)
        _ = try exchange(c, [[0x30, 0xB3, 0, 1]] + Self.mailText(1, 0, plain, used: LOMMail.maximumLength / 16) + [[0x30, 0xB3, 0, 0]], "name in LOM mail")
    }

    // MARK: Network

    private func set(_ ch: UInt8, _ parameter: UInt8, _ v: [UInt8]) -> [UInt8] { [0x0C, 0x01, ch, parameter] + v }

    /// Returns the credentials that work afterwards. The address is written last because the LOM may drop the connection then.
    public func change(_ c: Credentials, _ old: LOMSetup, channel i: Int, to new: LOMAddress) throws -> Credentials {
        guard old.channels.indices.contains(i) else { throw LOMError.command("the LOM has no such channel") }
        if let p = new.problem { throw LOMError.command(p) }
        let was = old.channels[i], ch = was.number
        guard was.address != new || was.usesDHCP else { return c }
        if was.address.ip != new.ip, answersPing(new.ip.description) { throw LOMError.command("another device already answers at \(new.ip)") }
        var q: [([UInt8], String)] = []
        if was.usesDHCP { q.append((set(ch, 4, [1]), "static address")) }
        if was.address.mask != new.mask { q.append((set(ch, 6, new.mask.bytes), "subnet mask")) }
        if was.address.router != new.router { q.append((set(ch, 12, new.router.bytes), "router")) }
        if was.address.ip != new.ip || was.usesDHCP { q.append((set(ch, 3, new.ip.bytes), "IP address")) }
        do { try send(c, q, "LOM network settings") } catch let e as LOMError where e.isConnectionLoss { /* expected when the address changes */ }

        var after = c
        if i == old.current, was.address.ip != new.ip { after.host = new.ip.description }
        var expected = old
        expected.channels[i].address = new
        expected.channels[i].usesDHCP = false
        let now = try reconnect(after, 60) { $0.channels == expected.channels }
        if let now {
            if now.channels == expected.channels { return after }
            throw LOMError.command("the LOM reports other values: \(now.channels[i].address.ip), \(now.channels[i].address.mask), router \(now.channels[i].address.router)")
        }
        if after.host != c.host, (try? read(c)) != nil { throw LOMError.command("the LOM kept its old address \(c.host)") }
        throw LOMError.command("the LOM does not answer at \(after.host). If this Mac is in another network, the settings may still be correct: check from the network of the LOM")
    }

    /// The LOM restarts itself; the server keeps running.
    public func change(_ c: Credentials, _ old: LOMSetup, port: Int) throws {
        guard let was = old.port, (1...2).contains(port) else { throw LOMError.command("the port cannot be chosen on this model") }
        if was == port { return }
        try send(c, [([0x36, 0x21, 0x01, UInt8(port)], "Ethernet port")], "LOM Ethernet port")
        do { try send(c, [([0x06, 0x02], "restart of the LOM")], "restart LOM") } catch let e as LOMError where e.isConnectionLoss { }
        wait(5)
        guard let now = try reconnect(c, 90, { $0.port == port }) else {
            throw LOMError.command("the LOM does not answer after its restart. Check that a cable is connected to Ethernet port \(port)")
        }
        if now.port != port { throw LOMError.command("the LOM still uses Ethernet port \(now.port ?? 0)") }
    }

    /// Restarts the LOM only. The server keeps running, the settings stay.
    public func restart(_ c: Credentials) throws {
        do { try send(c, [([0x06, 0x02], "restart of the LOM")], "restart LOM") } catch let e as LOMError where e.isConnectionLoss { }
        wait(5)
        guard try reconnect(c, 90, { _ in true }) != nil else { throw LOMError.command("the LOM does not answer after its restart") }
    }

    /// Reads until `good` or the time is over. Returns the last reading, nil when the LOM never answered.
    private func reconnect(_ c: Credentials, _ limit: TimeInterval, _ good: (LOMSetup) -> Bool) throws -> LOMSetup? {
        var last: LOMSetup?, passed: TimeInterval = 0, refused = false
        while passed < limit {
            do {
                let s = try read(c)
                last = s
                if good(s) { return s }
                if passed > 15 { return s }
            } catch { refused = error as? LOMError == .authentication }     // may happen while the LOM starts
            wait(3)
            passed += 3
        }
        if last == nil, refused { throw LOMError.authentication }
        return last
    }

    private func send(_ c: Credentials, _ q: [([UInt8], String)], _ label: String) throws {
        if q.isEmpty { return }
        for (r, (_, name)) in zip(try exchange(c, q.map(\.0), label), q) where r.data == nil {
            // Without a completion code the connection ended, which is not a refusal.
            guard let cc = r.completionCode else { throw LOMError.timeout }
            throw LOMError.command("the LOM refused the \(name)" + String(format: " (completion code 0x%02X)", cc))
        }
    }

    // MARK: Accounts

    static func passwordRequest(_ id: Int, _ op: UInt8, _ p: String) -> [UInt8] {
        let b = Array(p.utf8.prefix(20)), n = b.count > 16 ? 20 : 16
        return [0x06, 0x47, UInt8(id) | (n == 20 ? 0x80 : 0), op] + b + [UInt8](repeating: 0, count: n - b.count)
    }
    static func nameRequest(_ id: Int, _ s: String) -> [UInt8] {
        let b = Array(s.utf8.prefix(16))
        return [0x06, 0x45, UInt8(id)] + b + [UInt8](repeating: 0, count: 16 - b.count)
    }

    /// nil when the list can be written, otherwise title and text for the user (string keys of the original where it has them).
    public static func problem(_ new: [LOMAccount], _ old: LOMSetup, inUse user: String) -> String? {
        func plain(_ s: String) -> Bool { s.utf8.allSatisfy { (0x20...0x7E).contains($0) } }
        for a in new {
            guard (1...16).contains(a.name.utf8.count) else { return "A LOM allows user names of 1 to 16 characters." }
            if let p = a.newPassword, !(8...20).contains(p.utf8.count) { return "A LOM allows passwords of 8 to 20 characters." }
            guard plain(a.name), plain(a.newPassword ?? "") else { return "The user name and password may contain only Latin letters, digits and signs." }
            if a.newPassword == nil, !old.accounts.contains(where: { $0.id == a.id }) { return "Enter a password for “\(a.name)”." }
        }
        if Set(new.map(\.name)).count != new.count { return "Every account needs a name of its own." }
        // Otherwise this program, and maybe everybody, would lose access.
        if let mine = old.accounts.first(where: { $0.name == user }) {
            guard let n = new.first(where: { $0.id == mine.id }), n.level == mine.level else {
                return "Server Monitor uses the account “\(user)” for this LOM. It cannot be deleted, and its privilege cannot be changed here."
            }
        }
        return nil
    }

    /// Returns the credentials that work afterwards: the account in use may get a new name or password.
    public func change(_ c: Credentials, _ old: LOMSetup, accounts new: [LOMAccount]) throws -> Credentials {
        if let p = Self.problem(new, old, inUse: c.user) { throw LOMError.command(p) }
        let mine = old.accounts.first { $0.name == c.user }?.id
        var q: [([UInt8], String)] = []
        func access(_ flags: UInt8, _ id: Int, _ level: UInt8) {
            for ch in old.channels { q.append(([0x06, 0x43, 0x80 | flags | ch.number, UInt8(id), level, 0], "account privilege")) }
        }
        for a in old.accounts where !new.contains(where: { $0.id == a.id }) {
            q.append((Self.nameRequest(a.id, ""), "deletion of “\(a.name)”"))
            q.append(([0x06, 0x47, UInt8(a.id), 0], "deletion of “\(a.name)”"))
            access(0, a.id, 0x0F)
        }
        // The account in use comes last.
        for a in new.filter({ $0.id != mine }) + new.filter({ $0.id == mine }) {
            let was = old.accounts.first { $0.id == a.id }
            if was?.name != a.name { q.append((Self.nameRequest(a.id, a.name), "name “\(a.name)”")) }
            if let p = a.newPassword { q.append((Self.passwordRequest(a.id, 2, p), "password of “\(a.name)”")) }
            if was == nil { q.append(([0x06, 0x47, UInt8(a.id), 1], "activation of “\(a.name)”")) }
            if was?.level != a.level { access(0x30, a.id, a.level) }
        }
        if q.isEmpty { return c }
        try send(c, q, "LOM accounts")

        var after = c
        if let m = mine, let n = new.first(where: { $0.id == m }) { after.user = n.name; after.password = n.newPassword ?? c.password }
        let now = try read(after)
        let want = new.map { LOMAccount(id: $0.id, name: $0.name, level: $0.level) }.sorted { $0.id < $1.id }
        guard now.accounts == want else { throw LOMError.command("the LOM reports other accounts than the ones just written") }
        let changed = new.filter { $0.newPassword != nil }
        if !changed.isEmpty {
            let t = try exchange(after, changed.map { Self.passwordRequest($0.id, 3, $0.newPassword!) }, "LOM password check")
            for (r, a) in zip(t, changed) where r.completionCode == 0x80 || r.completionCode == 0x81 { throw LOMError.command("the LOM did not take the password of “\(a.name)”") }
        }
        return after
    }
}

extension LOMError {
    /// The LOM stopped answering, as opposed to refusing a request.
    var isConnectionLoss: Bool {
        switch self {
        case .unreachable, .timeout, .malformed: return true
        default: return false
        }
    }
}

/// A LOM in memory for the mock and the tests. It drops the connection when its address changes, like a real one.
public final class SimulatedLOM {
    public var address: LOMAddress, dhcp = false, port = 1
    public var users: [UInt8: (name: String, password: String, level: UInt8, enabled: Bool)]
    public var channels: [UInt8] = [2]
    /// Requests (netFn, command) that change something, in order.
    public private(set) var written: [[UInt8]] = []
    public var refuse: [UInt8]?
    private var pendingPort: Int?, silent = 0
    /// Mail client: 64 bytes by parameter and recipient, event filters (20 bytes), alert policies and destinations.
    public var mail: [[UInt8]: [UInt8]] = [:]
    public var filters: [[UInt8]] = [0x01, 0x02, 0x04, 0x05, 0x0C, 0x0D, 0x1B, 0x08].map { [0x40, 1, 1, 0, 0xFF, 0xFF, $0, 0xFF] + [UInt8](repeating: 0, count: 12) } + [[UInt8](repeating: 0, count: 20)]
    public var policyCount = 16
    public var policies: [UInt8: [UInt8]] = [:], destinations: [[UInt8]: [UInt8]] = [:]
    public private(set) var mailLocked = false
    /// Requests without a reply after the start of a test alert, and a repeated request that meets its own alert.
    public var silentWhileMailing = 0, repeatsAlert = false
    /// A message the LOM does not finish. `clears`: the clear request ends it, otherwise only a restart.
    public var stuck: (Bool, clears: Bool) = (false, true)
    /// System info by parameter and set, as it was written.
    public var info: [[UInt8]: [UInt8]] = [:]
    private var infoSize: [[UInt8]: Int] = [:]

    public init(address: String, user: String, password: String) {
        self.address = LOMAddress(ip: IPv4(address) ?? IPv4([10, 0, 0, 1]), mask: IPv4([255, 255, 255, 0]), router: IPv4([10, 0, 0, 254]))
        users = [1: ("", "", 15, false), 2: (user, password, 4, true)]
    }

    public func exchange(_ c: Credentials, _ q: [[UInt8]], _ label: String) throws -> [RawReply] {
        if silent > 0 { silent -= 1; throw LOMError.unreachable }
        guard c.host == address.ip.description else { throw LOMError.unreachable }
        guard users.values.contains(where: { $0.name == c.user && $0.password == c.password && $0.enabled && $0.level != 15 }) else { throw LOMError.authentication }
        var out: [RawReply] = []
        for r in q {
            if let (cc, d) = answer(r) { out.append(RawReply(request: r, data: cc == 0 ? d : nil, completionCode: cc)) } else {
                out.append(RawReply(request: r, data: nil, completionCode: nil))
            }
            if c.host != address.ip.description { throw LOMError.malformed("connection lost") }
        }
        return out
    }
    private func answer(_ r: [UInt8]) -> (UInt8, [UInt8])? {
        let d = Array(r.dropFirst(2)), changes: [[UInt8]] = [[0x0C, 1], [6, 0x45], [6, 0x43], [6, 2], [0x36, 0x21]]
        if changes.contains(Array(r.prefix(2))) || (r[0] == 6 && r[1] == 0x47 && d[1] != 3) { written.append(r) }
        if let f = refuse, r.starts(with: f) { return (0xD4, []) }
        switch (r[0], r[1]) {
        case (0x30, 0xB2):
            if d[1] == 2 { return (0, [0x11, 4, 1]) }
            let b = Int(d[3])
            guard (1...4).contains(b), d[2] < 4 else { return (0xCC, []) }
            return (0, [0x11] + (mail[[d[1], d[2]]] ?? [UInt8](repeating: 0, count: 64))[((b - 1) * 16)..<(b * 16)])
        case (0x30, 0xB3):
            if d[0] == 0 { mailLocked = d[1] == 1; return (0, []) }
            guard mailLocked else { return (0x81, []) }
            if d[0] == 6 { return (0, []) }
            let b = Int(d[2])
            guard (1...4).contains(b), d[1] < 4, d.count == 19 else { return (0xCC, []) }
            mail[[d[0], d[1]], default: [UInt8](repeating: 0, count: 64)].replaceSubrange(((b - 1) * 16)..<(b * 16), with: d[3...])
            return (0, [])
        case (4, 0x10): return (0, [0x51, 0x3F, UInt8(filters.count)])
        case (4, 0x13) where d[0] == 8: return (0, [0x11, UInt8(policyCount)])
        case (4, 0x13) where d[0] == 9: return (1...policyCount).contains(Int(d[1])) ? (0, [0x11, d[1]] + (policies[d[1]] ?? [0, 0, 0])) : (0xCC, [])
        case (4, 0x13): return d[0] == 6 && (1...filters.count).contains(Int(d[1])) ? (0, [0x11, d[1]] + filters[Int(d[1]) - 1]) : (0xCC, [])
        case (4, 0x12):
            switch (d[0], d.count) {
            case (6, 22): filters[Int(d[1]) - 1] = Array(d[2...])
            case (7, 3): filters[Int(d[1]) - 1][0] = d[2]
            case (9, 5) where !(1...policyCount).contains(Int(d[1])): return (0xCC, [])
            case (9, 5): policies[d[1]] = Array(d[2...])
            default: return (0xC7, [])
            }
            return (0, [])
        case (4, 0x16):
            switch d[1] >> 6 {
            case 0:
                if silentWhileMailing > 0 { silent = silentWhileMailing; return nil }
                return stuck.0 || repeatsAlert ? (0x81, []) : (0, [])
            case 1: return (0, [stuck.0 ? 0xFF : 1])
            default: if stuck.clears { stuck.0 = false }; return (0, [])
            }
        case (0x36, 1):
            let k = [d[0], d[1]]
            if d[2] == 0 {
                let n = Int(d[3]) | Int(d[4]) << 8
                guard d.count == 5 + min(n, 30) else { return (0xC7, []) }
                info[k] = Array(d[5...]); infoSize[k] = n
            } else {
                guard let n = infoSize[k], let v = info[k], v.count == 30 + (Int(d[2]) - 1) * 32, d.count == 3 + min(n - v.count, 32) else { return (0xC7, []) }
                info[k] = v + d[3...]
            }
            return (0, [])
        case (0x36, 2):
            let v = info[[d[1], 0]] ?? [], i = Int(d[2]) * 256 + Int(d[3]), p = i == 0 ? 0 : 30 + (i - 1) * 32
            guard p < max(v.count, 1) else { return (0xCC, []) }
            let part = Array(v[p..<min(p + (i == 0 ? 30 : 32), v.count)])
            return (0, [0x11] + (i == 0 ? [UInt8(v.count & 0xFF), UInt8(v.count >> 8)] : []) + part)
        case (6, 1): return (0, [0x20, 1, 1, 0x19, 2, 0xBF, 63, 0, 0, 4, 0, 0, 0, 0, 0])
        case (6, 0x42):
            let ch = d[0] == 0x0E ? channels[0] : d[0]
            return channels.contains(ch) ? (0, [ch, 4, 1, 0x81, 0xF2, 0x1B, 0, 0xFF, 0xFF]) : (0xCC, [])
        case (0x36, 0x20): return (0, [UInt8(port)])
        case (0x36, 0x21): pendingPort = Int(d[1]); return (0, [])
        case (6, 2): port = pendingPort ?? port; silent = 3; stuck.0 = false; return nil
        case (0x0C, 2):
            if d[1] == 0x12 || d[1] == 0x13 { return (0, [0x11, d[2]] + (destinations[[d[1], d[2]]] ?? [UInt8](repeating: 0, count: d[1] == 0x12 ? 3 : 12))) }
            let v: [UInt8: [UInt8]] = [4: [dhcp ? 2 : 1], 3: address.ip.bytes, 6: address.mask.bytes, 12: address.router.bytes, 5: [0, 0x24, 0x36, 0, 0, d[0]]]
            return v[d[1]].map { (0, [0x11] + $0) } ?? (0x80, [])
        case (0x0C, 1):
            let v = Array(d.dropFirst(2))
            switch d[1] {
            case 3: address.ip = IPv4(v)
            case 4: dhcp = v[0] == 2
            case 6: address.mask = IPv4(v)
            case 12: address.router = IPv4(v)
            case 0x12, 0x13: destinations[[d[1], v[0]]] = Array(v[1...])
            case 0xC4: break
            default: return (0x80, [])
            }
            return (0, [])
        case (6, 0x44): let u = users[d[1]]; return (0, [15, (u?.enabled ?? false) ? 0x41 : 0x81, 1, 0x30 | (u?.level ?? 15)])
        case (6, 0x46): let n = Array((users[d[0]]?.name ?? "").utf8); return (0, n + [UInt8](repeating: 0, count: 16 - n.count))
        case (6, 0x45): users[d[0], default: ("", "", 15, false)].name = String(decoding: d.dropFirst().prefix { $0 != 0 }, as: UTF8.self); return (0, [])
        case (6, 0x43): users[d[1], default: ("", "", 15, false)].level = d[2] & 0xF; return (0, [])
        case (6, 0x47):
            let id = d[0] & 0x3F, p = String(decoding: d.dropFirst(2).prefix { $0 != 0 }, as: UTF8.self)
            switch d[1] {
            case 0: users[id]?.enabled = false
            case 1: users[id]?.enabled = true
            case 2: users[id, default: ("", "", 15, false)].password = p
            default: return (users[id]?.password == p ? 0 : 0x80, [])
            }
            return (0, [])
        default: return (0xC1, [])
        }
    }
}
