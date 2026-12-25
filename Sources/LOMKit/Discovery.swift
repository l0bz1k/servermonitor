import Foundation

/// Addresses to search, as the user types them: 192.168.10.0/24, 192.168.10.30-60, 10.0.0.1-10.0.1.254, single addresses, several separated by commas.
public struct AddressRange: Equatable {
    public struct Invalid: Error, Equatable, CustomStringConvertible { public let description: String }
    public static let maximum = 65536
    public let first, last: UInt32
    public var count: Int { Int(last - first) + 1 }

    static func dotted(_ v: UInt32) -> IPv4 { IPv4([24, 16, 8, 0].map { UInt8(truncatingIfNeeded: v >> $0) }) }

    public static func parse(_ s: String) throws -> [AddressRange] {
        let parts = s.split(whereSeparator: { ",;".contains($0) || $0.isWhitespace }).map(String.init)
        guard !parts.isEmpty else { throw Invalid(description: "Enter a subnet, for example 192.168.10.0/24.") }
        let r = try parts.map(one)
        guard r.reduce(0, { $0 + $1.count }) <= maximum else { throw Invalid(description: "This is more than \(maximum) addresses. Enter a smaller subnet, /16 at most.") }
        return r
    }
    private static func one(_ s: String) throws -> AddressRange {
        let bad = Invalid(description: "“\(s)” is not a subnet. Examples: 192.168.10.0/24, 192.168.10.30-60.")
        if let i = s.firstIndex(of: "/") {
            guard let a = IPv4(String(s[..<i])) else { throw bad }
            let m = String(s[s.index(after: i)...])
            let mask: UInt32
            if let n = Int(m), (1...32).contains(n) { mask = UInt32.max << UInt32(32 - n) } else if let v = IPv4(m)?.value, v != 0, ~v & (~v &+ 1) == 0 { mask = v } else { throw bad }
            let low = a.value & mask, high = low | ~mask
            // Network and broadcast address are no computers. /31 and /32 have none.
            return high - low >= 3 ? AddressRange(first: low + 1, last: high - 1) : AddressRange(first: low, last: high)
        }
        if let i = s.firstIndex(of: "-") {
            guard let a = IPv4(String(s[..<i])) else { throw bad }
            let e = String(s[s.index(after: i)...])
            guard let b = IPv4(e)?.value ?? UInt8(e).map({ a.value & ~0xFF | UInt32($0) }), b >= a.value else { throw bad }
            return AddressRange(first: a.value, last: b)
        }
        guard let a = IPv4(s) else { throw bad }
        return AddressRange(first: a.value, last: a.value)
    }

    /// Subnets this Mac is in, without loopback, link-local and point-to-point interfaces.
    public static func own() -> [String] {
        var list: UnsafeMutablePointer<ifaddrs>?
        guard getifaddrs(&list) == 0 else { return [] }
        defer { freeifaddrs(list) }
        var out: [String] = []
        for p in sequence(first: list, next: { $0?.pointee.ifa_next }) {
            guard let i = p?.pointee, let a = i.ifa_addr, a.pointee.sa_family == sa_family_t(AF_INET), let n = i.ifa_netmask,
                  Int32(i.ifa_flags) & (IFF_LOOPBACK | IFF_POINTOPOINT) == 0, Int32(i.ifa_flags) & IFF_UP != 0 else { continue }
            func v(_ q: UnsafeMutablePointer<sockaddr>) -> UInt32 { q.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { UInt32(bigEndian: $0.pointee.sin_addr.s_addr) } }
            let ip = v(a), mask = v(n)
            if ip >> 16 == 0xA9FE || mask == 0 || mask == .max { continue }
            let t = "\(dotted(ip & mask))/\(mask.nonzeroBitCount)"
            if !out.contains(t) { out.append(t) }
        }
        return out
    }
}

/// Finds LOMs by asking every address "Get Channel Authentication Capabilities" on UDP port 623.
/// The question needs no account, sends no password and changes nothing. Any device with IPMI answers, not only an Xserve.
public final class LOMScanner {
    public struct Failure: Error, Equatable, CustomStringConvertible { public let description: String }
    private let lock = NSLock()
    private var stopped = false
    public init() {}
    public func stop() { lock.lock(); stopped = true; lock.unlock() }
    private var isStopped: Bool { lock.lock(); defer { lock.unlock() }; return stopped }

    static let question: [UInt8] = {
        let m: [UInt8] = [0x81, 0x00, 0x38, 0x8E, 0x04]
        let sum = 0 &- m.reduce(0, &+)
        // RMCP header, IPMI 1.5 session header without authentication, message to the BMC.
        return [0x06, 0x00, 0xFF, 0x07, 0x00, 0, 0, 0, 0, 0, 0, 0, 0, 9, 0x20, 0x18, 0xC8] + m + [sum]
    }()
    static func isAnswer(_ d: [UInt8]) -> Bool {
        d.count >= 22 && d[0] == 6 && d[3] & 0x1F == 7 && d[4] == 0 && d[15] >> 2 == 7 && d[19] == 0x38 && d[20] == 0
    }

    /// Whether a LOM answers at all, within three seconds. ipmitool needs 12 to 20 seconds to find that out.
    /// True also when the address cannot be checked; ipmitool then tells the reason.
    public static func answers(_ host: String, port: UInt16 = 623) -> Bool {
        guard let ip = IPv4(host) ?? LOMConfigurator.resolve(host) else { return true }
        let s = LOMScanner()
        var ok = false
        do { try s.scan([AddressRange(first: ip.value, last: ip.value)], port: port, wait: 1, rounds: 3, found: { _ in ok = true; s.stop() }) } catch { return false }
        return ok
    }

    /// Blocking. `found` and `progress` (0…1) are called on the calling thread.
    public func scan(_ ranges: [AddressRange], port: UInt16 = 623, wait: TimeInterval = 2, rounds: Int = 2, found: (IPv4) -> Void, progress: (Double) -> Void = { _ in }) throws {
        let s = socket(AF_INET, SOCK_DGRAM, 0)
        guard s >= 0 else { throw Failure(description: String(cString: strerror(errno))) }
        defer { close(s) }
        _ = fcntl(s, F_SETFL, O_NONBLOCK)
        var room: Int32 = 1 << 20
        setsockopt(s, SOL_SOCKET, SO_RCVBUF, &room, socklen_t(MemoryLayout<Int32>.size))
        var seen = Set<UInt32>(), sent = 0, lastError: Int32 = 0
        func receive(_ ms: Int32) {
            var p = pollfd(fd: s, events: Int16(POLLIN), revents: 0)
            guard poll(&p, 1, ms) > 0 else { return }
            while true {
                var a = sockaddr_in(), n = socklen_t(MemoryLayout<sockaddr_in>.size), b = [UInt8](repeating: 0, count: 512)
                let k = withUnsafeMutablePointer(to: &a) { q in q.withMemoryRebound(to: sockaddr.self, capacity: 1) { recvfrom(s, &b, b.count, 0, $0, &n) } }
                if k < 0 { return }
                let ip = UInt32(bigEndian: a.sin_addr.s_addr)
                if Self.isAnswer(Array(b.prefix(k))), ranges.contains(where: { ($0.first...$0.last).contains(ip) }), seen.insert(ip).inserted { found(AddressRange.dotted(ip)) }
            }
        }
        let total = Double(ranges.reduce(0) { $0 + $1.count } * rounds)
        var done = 0.0
        // Two rounds: the first question to a sleeping network often only wakes up ARP.
        for _ in 0..<rounds {
            for r in ranges {
                for ip in r.first...r.last {
                    if isStopped { return }
                    done += 1
                    if seen.contains(ip) { continue }
                    var a = sockaddr_in()
                    a.sin_family = sa_family_t(AF_INET); a.sin_port = port.bigEndian; a.sin_addr.s_addr = ip.bigEndian
                    for _ in 0..<20 {
                        let k = withUnsafePointer(to: &a) { q in q.withMemoryRebound(to: sockaddr.self, capacity: 1) { sendto(s, Self.question, Self.question.count, 0, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
                        if k > 0 { sent += 1; break }
                        lastError = errno
                        guard errno == ENOBUFS || errno == EAGAIN else { break }
                        receive(10)
                    }
                    receive(1)          // also keeps the pace below 1000 packets a second
                    if Int(done) % 64 == 0 { progress(done / total) }
                }
            }
            let end = Date().addingTimeInterval(wait)
            while Date() < end, !isStopped { receive(100) }
        }
        progress(1)
        if sent == 0, lastError != 0 {
            let t = String(cString: strerror(lastError))
            throw Failure(description: lastError == EHOSTUNREACH || lastError == ENETUNREACH ? "\(t). Check the network and System Settings > Privacy & Security > Local Network." : t)
        }
    }
}
