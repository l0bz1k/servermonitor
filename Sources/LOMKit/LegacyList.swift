import Foundation

/// Server lists saved by the original Server Monitor: a "typedstream" archive (NSArchiver) of NKServerProxy objects.
/// Only the few value types such lists contain are read, and no object of the archive is ever instantiated.
public enum LegacyList {
    indirect enum Value {
        case null, number(Int64), text(String), object(String, [Value])
        var string: String? {
            if case .object("NSString", let f) = self, case .text(let s)? = f.first { return s }
            return nil
        }
        var int: Int64? {
            guard case .object("NSNumber", let f) = self, f.count == 2, case .number(let n) = f[1] else { return nil }
            return n
        }
        var list: [Value]? {
            guard case .object(let c, let f) = self, c == "NSArray" || c == "NSMutableArray", !f.isEmpty else { return nil }
            return Array(f.dropFirst())
        }
    }
    struct Malformed: Error {}

    struct Reader {
        private let d: [UInt8]
        private var p = 0, depth = 0
        private var bigEndian = false
        private var strings: [[UInt8]] = []
        /// Objects, classes and C strings share one numbering.
        private var objects: [Value?] = []
        private var classes: [Int: String] = [:]

        init(_ data: Data) { d = [UInt8](data) }

        private mutating func byte() throws -> UInt8 {
            guard p < d.count else { throw Malformed() }
            p += 1
            return d[p - 1]
        }
        private mutating func integer(_ head: UInt8? = nil) throws -> Int64 {
            let h = try head ?? byte()
            guard let n = [0x81: 2, 0x82: 4, 0x87: 8][Int(h)] else { return Int64(Int8(bitPattern: h)) }
            guard p + n <= d.count else { throw Malformed() }
            let b = Array(d[p..<(p + n)])
            p += n
            let v = (bigEndian ? b : b.reversed()).reduce(UInt64(0)) { $0 << 8 | UInt64($1) }
            return n == 2 ? Int64(Int16(truncatingIfNeeded: v)) : n == 4 ? Int64(Int32(truncatingIfNeeded: v)) : Int64(bitPattern: v)
        }
        private mutating func bytes() throws -> [UInt8] {
            let n = try integer()
            guard n >= 0, n <= d.count - p else { throw Malformed() }
            p += Int(n)
            return Array(d[(p - Int(n))..<p])
        }
        private mutating func sharedString() throws -> [UInt8] {
            let h = try byte()
            if h == 0x84 { let s = try bytes(); strings.append(s); return s }
            guard h >= 0x92, Int(h) - 0x92 < strings.count else { throw Malformed() }
            return strings[Int(h) - 0x92]
        }
        /// Returns the class name; superclasses are read and dropped.
        private mutating func className() throws -> String? {
            let h = try byte()
            if h == 0x85 { return nil }
            guard h == 0x84 else { guard let c = classes[Int(h) - 0x92] else { throw Malformed() }; return c }
            depth += 1; defer { depth -= 1 }
            guard depth < 50 else { throw Malformed() }
            let n = String(decoding: try sharedString(), as: UTF8.self)
            _ = try integer()
            classes[objects.count] = n
            objects.append(nil)
            _ = try className()
            return n
        }
        private mutating func object() throws -> Value {
            let h = try byte()
            if h == 0x85 { return .null }
            guard h == 0x84 else {
                guard h >= 0x92, Int(h) - 0x92 < objects.count, let o = objects[Int(h) - 0x92] else { throw Malformed() }
                return o
            }
            depth += 1; defer { depth -= 1 }
            guard depth < 50 else { throw Malformed() }
            let i = objects.count
            objects.append(nil)
            guard let c = try className() else { throw Malformed() }
            var f: [Value] = []
            while p < d.count, d[p] != 0x86 { f += try group() }
            _ = try byte()
            objects[i] = .object(c, f)
            return .object(c, f)
        }
        private mutating func group() throws -> [Value] {
            try sharedString().map { t in
                switch UInt8(t) {
                case UInt8(ascii: "@"): return try object()
                case UInt8(ascii: "+"): return .text(String(decoding: try bytes(), as: UTF8.self))
                case UInt8(ascii: "*"):
                    let h = try byte()
                    if h == 0x85 { return .null }
                    if h == 0x84 { let s = Value.text(String(decoding: try sharedString(), as: UTF8.self)); objects.append(s); return s }
                    guard h >= 0x92, Int(h) - 0x92 < objects.count, let o = objects[Int(h) - 0x92] else { throw Malformed() }
                    return o
                case let c where "cCsSiIlLqQB".utf8.contains(c): return .number(try integer())
                default: throw Malformed()
                }
            }
        }
        mutating func root() throws -> Value {
            guard try byte() == 4 else { throw Malformed() }
            switch String(decoding: try bytes(), as: UTF8.self) {
            case "streamtyped": bigEndian = false
            case "typedstream": bigEndian = true        // written on a PowerPC Mac
            default: throw Malformed()
            }
            _ = try integer()
            guard let r = try group().first else { throw Malformed() }
            return r
        }
    }

    public static func recognizes(_ d: Data) -> Bool {
        d.starts(with: [4, 11] + Array("streamtyped".utf8)) || d.starts(with: [4, 11] + Array("typedstream".utf8))
    }

    /// Fields as -[NKServerProxy encodeWithCoder:] writes them: version, address, user, last contact, frequency, sending mode,
    /// from, to, kinds (0 email, 1 pager), subject, message, priority, and since version 2 the SMTP server. No passwords.
    public static func servers(_ d: Data) throws -> [ServerConfig] {
        var r = Reader(d)
        guard let list = try r.root().list else { throw Malformed() }
        return try list.map { v in
            guard case .object("NKServerProxy", let f) = v, f.count >= 12, let a = f[1].string, IPMITool.isValidHost(a) else { throw Malformed() }
            var c = ServerConfig(address: a, user: f[2].string ?? "", frequency: f[4].int.map { max(10, min(Int($0), 86400)) } ?? 10)
            let to = (f[7].list ?? []).compactMap(\.string)
            var n = NotificationSettings()
            n.from = f[6].string ?? ""
            n.recipients = to.filter { !$0.isEmpty }.map { .init(address: $0) }
            n.subject = f[9].string ?? ""
            n.smtpServer = f.count > 12 ? f[12].string ?? "" : ""
            if !n.from.isEmpty || !n.recipients.isEmpty { c.notifications = n }
            return c
        }
    }
}
