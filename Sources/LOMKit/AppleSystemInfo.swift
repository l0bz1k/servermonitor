import Foundation

/// Apple's private "System Info" area of the LOM (netFn 0x36). The hwmond daemon on the server fills it.
/// Get request: 00 <parameter> <set> <block>.
/// Reply to block 0: revision, length (LE16), data. Later blocks: revision, data.
public enum AppleParameter: UInt8, CaseIterable {
    case firmwareVersion = 0x01, systemName = 0x02, currentOS = 0x04
    case processor = 0xC0, miscellaneous = 0xC1, memory = 0xC2, driveStatic = 0xC3, networkStatic = 0xC4
    case driveDynamic = 0xC5, networkDynamic = 0xC6, upTime = 0xC7, memoryDynamic = 0xC9, powerSource = 0xCA

    var isIndexed: Bool {
        switch self {
        case .memory, .driveStatic, .networkStatic, .driveDynamic, .networkDynamic, .memoryDynamic, .powerSource: return true
        default: return false
        }
    }
}

struct AppleRecord {
    let fixed: [UInt8]
    let strings: [String?]

    /// `size` bytes, then (when there are strings) an encoding byte and length-prefixed strings.
    init?(_ d: [UInt8], size: Int, strings count: Int) {
        guard d.count >= size else { return nil }
        fixed = Array(d[0..<size])
        var out: [String?] = []
        if count > 0 {
            guard d.count > size else { return nil }
            let encoding: String.Encoding
            switch d[size] {
            case 0: encoding = .ascii
            case 1: encoding = .utf8
            case 2: encoding = .utf16
            default: return nil
            }
            var p = size + 1
            for _ in 0..<count {
                guard p < d.count else { out.append(nil); continue }
                let n = Int(d[p])
                p += 1
                guard p + n <= d.count else { return nil }
                // The length includes the terminating zero and often one more byte, which is not text.
                // The original drops the last byte, and the one before it when it is zero.
                let s = d[p..<(p + (n >= 2 && d[p + n - 2] == 0 ? n - 2 : max(n - 1, 0)))]
                p += n
                let text = String(bytes: s, encoding: encoding)?.trimmingCharacters(in: .whitespacesAndNewlines)
                out.append(text?.isEmpty == false ? text : nil)
            }
        }
        strings = out
    }
    func u32(_ i: Int) -> UInt32 { (0..<4).reduce(0) { $0 | UInt32(fixed[i + $1]) << (8 * UInt32($1)) } }
    func u64(_ i: Int) -> UInt64 { UInt64(u32(i)) | UInt64(u32(i + 4)) << 32 }
}

public struct AppleKey: Hashable {
    public let parameter: AppleParameter
    public let set: UInt8
    public init(_ p: AppleParameter, _ s: UInt8 = 0) { parameter = p; set = s }
}

/// Collects blocks over several rounds until every parameter is complete.
public struct AppleInfoCollector {
    private struct Partial { var total: Int; var data: [UInt8]; var next: UInt8 }
    private var partial: [AppleKey: Partial] = [:]
    public private(set) var complete: [AppleKey: [UInt8]] = [:]
    public private(set) var pending: [(AppleKey, UInt8)]
    static let maxSets: UInt8 = 32

    public init() { pending = AppleParameter.allCases.map { (AppleKey($0), 0) } }

    public static func request(_ k: AppleKey, block: UInt8) -> [UInt8] {
        [0x36, 0x02, 0x00, k.parameter.rawValue, k.set, block]
    }

    public mutating func absorb(_ replies: [(AppleKey, UInt8, [UInt8]?)]) {
        pending = []
        for (k, block, reply) in replies {
            guard let r = reply, r.count >= (block == 0 ? 3 : 2) else { continue }
            var p: Partial
            if block == 0 {
                let total = Int(r[1]) | Int(r[2]) << 8
                if total == 0 { continue }          // The server has written nothing here.
                p = Partial(total: total, data: Array(r[3...]), next: 1)
            } else {
                guard let old = partial[k] else { continue }
                p = Partial(total: old.total, data: old.data + r[1...], next: block &+ 1)
            }
            if p.data.count >= p.total {
                complete[k] = Array(p.data.prefix(p.total))
                partial[k] = nil
                if k.parameter.isIndexed, k.set + 1 < Self.maxSets { pending.append((AppleKey(k.parameter, k.set + 1), 0)) }
            } else if p.next > 0 {
                partial[k] = p
                pending.append((k, p.next))
            }
        }
    }

    private func health(_ v: UInt32) -> Health { v == 0 ? .normal : v == 1 ? .warning : .failure }

    public func apply(to s: inout Snapshot, productID: Int) {
        // The name alone can come from this program.
        s.hasSystemInfo = complete.keys.contains { $0.parameter != .systemName }
        func rec(_ p: AppleParameter, _ set: UInt8, _ size: Int, _ n: Int) -> AppleRecord? {
            complete[AppleKey(p, set)].flatMap { AppleRecord($0, size: size, strings: n) }
        }
        s.identity.bootROM = rec(.firmwareVersion, 0, 0, 1)?.strings[0]
        s.identity.name = rec(.systemName, 0, 0, 1)?.strings[0]
        if let r = rec(.currentOS, 0, 0, 3) {
            (s.identity.osName, s.identity.osVersion, s.identity.osBuild) = (r.strings[0], r.strings[1], r.strings[2])
        }
        if let r = rec(.processor, 0, 12, 1) {
            (s.identity.cpuCount, s.identity.cpuMHz, s.identity.cpuType) = (Int(r.u32(0)), Int(r.u32(4)), r.strings[0])
        }
        if let r = rec(.miscellaneous, 0, 4, 2) {
            (s.identity.ramMB, s.identity.model, s.identity.serial) = (Int(r.u32(0)), r.strings[0], r.strings[1])
        }
        if let r = rec(.upTime, 0, 4, 0) { s.identity.uptime = Int(r.u32(0)) }
        for i in 0..<Self.maxSets {
            guard let r = rec(.memory, i, 6, 3) else { break }
            let status = r.fixed[0]
            // Newer Xserves (product ID above 3) report 0xFF for an empty slot, older ones any nonzero value.
            if productID > 3 ? status == 0xFF : status != 0 { continue }
            // State, error count, then optionally a reset baseline and time (both marked by the top bit), then an encoding byte.
            let dynSize = (complete[AppleKey(.memoryDynamic, i)]?.count ?? 1) - 1
            let dyn = dynSize >= 8 ? rec(.memoryDynamic, i, dynSize, 0) : nil
            var ecc: Int?, raw: UInt32?
            if r.fixed[1] == 2, let dyn {
                let mark = dynSize >= 12 ? dyn.u32(8) : 0
                raw = dyn.u32(4)
                let count = Int(dyn.u32(4)), baseline = mark & 0x8000_0000 != 0 ? Int(mark & 0x7FFF_FFFF) : 0
                ecc = count >= baseline ? count - baseline : count
            }
            let size = (0..<4).reduce(0) { $0 | Int(r.fixed[2 + $1]) << (8 * $1) }
            s.memory.append(MemorySlot(name: r.strings[0], speed: r.strings[1], type: r.strings[2], sizeMB: size,
                                       configuration: Int(r.fixed[1]),
                                       state: health(status != 0 ? UInt32(status) : dyn?.u32(0) ?? 0), eccErrors: ecc, set: i, eccCount: raw))
        }
        for i in 0..<Self.maxSets {
            guard let r = rec(.driveStatic, i, 8, 5), let d = rec(.driveDynamic, i, 0x24, 2) else { break }
            let raid = d.u32(24)
            s.drives.append(Drive(kind: r.strings[0], manufacturer: r.strings[1], model: r.strings[2], bus: r.strings[3],
                                  location: r.strings[4], smartMessage: d.strings[0], raidLevel: d.strings[1],
                                  capacityMB: r.u64(0), bytesRead: d.u64(0), bytesWritten: d.u64(8),
                                  raidStatus: raid & 0x8000_0000 != 0 ? Int(raid & 0x7FFF_FFFF) : nil,
                                  rebuildProgress: Int(d.u32(28)), state: health(d.u32(32))))
        }
        for i in 0..<Self.maxSets {
            guard let r = rec(.networkStatic, i, 0, 3), let d = rec(.networkDynamic, i, 0x14, 5) else { break }
            s.network.append(NetworkInterface(address: d.strings[0], mask: d.strings[1], hardwareAddress: r.strings[0],
                                              link: d.strings[2], mbps: d.strings[3], duplex: d.strings[4],
                                              name: r.strings[2], userName: r.strings[1], state: health(d.u32(16))))
        }
        for i in 0..<Self.maxSets {
            guard let r = rec(.powerSource, i, 0x3C, 3) else { break }
            let flags = r.u32(8)
            func known(_ k: Int) -> Int? { r.u32(k) == 0 ? nil : Int(r.u32(k)) }
            s.ups.append(UPS(name: r.strings[0], connection: r.strings[1], firmware: r.strings[2], isBattery: r.u32(4) == 1, inUse: flags & 0x8000_0000 != 0,
                             minutesToEmpty: known(12), minutesToFull: known(16), capacity: Int(r.u32(20)), milliamps: known(24), millivolts: known(28), state: health(r.u32(0))))
        }
    }
}

extension AppleParameter {
    /// The original's framing: 30 bytes after the length in block 0, then 32 per block.
    func write(_ data: [UInt8], set: UInt8 = 0) -> [[UInt8]] {
        var q = [[0x36, 0x01, rawValue, set, 0, UInt8(data.count & 0xFF), UInt8(data.count >> 8)] + data.prefix(30)], p = 30
        while p < data.count {
            q.append([0x36, 0x01, rawValue, set, UInt8(q.count)] + data[p..<min(p + 32, data.count)])
            p += 32
        }
        return q
    }
}

/// Requests that write to the system info area or ask the server's operating system to do so.
public extension LOMBackend {
    /// The LOM stores the present count as the new zero. Byte for byte the original's request.
    func resetECC(_ c: Credentials, _ m: MemorySlot) throws {
        guard let n = m.eccCount else { throw LOMError.command("this memory module has no error counter") }
        let base = n & 0x7FFF_FFFF | 0x8000_0000
        let data: [UInt8] = [UInt8](repeating: 0, count: 8) + (0..<4).map { UInt8(truncatingIfNeeded: base >> (8 * $0)) } + [1]
        let r = try exchange(c, [[0x36, 0x01, AppleParameter.memoryDynamic.rawValue, m.set, 0, UInt8(data.count), 0] + data], "reset ECC error count")
        if r[0].data == nil { throw LOMError.command(r[0].completionCode.map { String(format: "completion code 0x%02X", $0) } ?? "no reply") }
    }

    /// The report the server left in the LOM, nil when there is none. Set and block count on: 256 blocks fill a set.
    func storedReport(_ c: Credentials) throws -> String? {
        func request(_ i: Int) -> [UInt8] { [0x36, 0x02, 0x00, 0xC8, UInt8(i >> 8), UInt8(i & 0xFF)] }
        guard let first = try exchange(c, [request(0)], "Apple System Profiler report")[0].data, first.count > 3 else { return nil }
        let total = Int(first[1]) | Int(first[2]) << 8
        var text = Array(first[3...]), next = 1
        while text.count < total, next < 1 << 16 {
            let size = max(first.count - 1, 1), left = min((total - text.count + size - 1) / size, 128)
            for r in try exchange(c, (0..<left).map { request(next + $0) }, "Apple System Profiler report") {
                guard let d = r.data, d.count > 1 else { throw LOMError.malformed("the report is incomplete") }
                text += d.dropFirst()
            }
            next += left
        }
        guard total > 0 else { return nil }
        return String(decoding: text.prefix(total).prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Asks hwmond on the server for a new report and waits for it. `isNew` is false when only an earlier one is there.
    func profilerReport(_ c: Credentials, wait: (TimeInterval) -> Void = { Thread.sleep(forTimeInterval: $0) }) throws -> (text: String, isNew: Bool) {
        let old = try storedReport(c)
        // LUN 2 is the queue for software on the server. When the LOM refuses it, the original sends the same message to the system interface.
        var accepted = try askServer(c, [0x36, 0x03])
        if !accepted { accepted = try exchange(c, [[0x06, 0x34, 0x0F, 0x20, 0xD8, 0x00, 0x81, 0x00, 0x03, 0x00, 0x00]], "request to the server")[0].data != nil }
        if accepted {
            for _ in 0..<12 {
                wait(5)
                if let t = try storedReport(c), t != old { return (t, true) }
            }
        }
        if let old { return (old, false) }
        throw LOMError.command(accepted ? "the server did not write a report" : "the LOM did not take the request")
    }
}
