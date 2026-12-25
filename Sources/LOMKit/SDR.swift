import Foundation

/// Sensor Data Record as stored in the Xserve LOM. Parsed from `ipmitool sdr dump`.
public struct SensorRecord {
    public enum Kind { case full, compact }
    public let kind: Kind
    public let number, entityID, entityInstance, sensorType, eventType: UInt8
    public let name: String
    // The rest is meaningful for full (analog) records only.
    public let unit: UInt8
    let analogFormat, linearization: UInt8
    let m, b, rExp, bExp: Int
    public let nominal, upperCritical, upperNonCritical, lowerCritical, lowerNonCritical: Double?

    /// The original sorts by entity, then instance, then sensor number.
    public var sortKey: UInt32 {
        UInt32(entityID) << 24 | UInt32(entityInstance & 0x7F) << 16 | UInt32(number)
    }

    static func convert(_ raw: UInt8, format: UInt8, lin: UInt8, m: Int, b: Int, rExp: Int, bExp: Int) -> Double? {
        let x: Double
        switch format {
        case 0: x = Double(raw)
        case 1: x = raw & 0x80 != 0 ? -Double(~raw) : Double(raw)   // one's complement
        case 2: x = Double(Int8(bitPattern: raw))                   // two's complement
        default: return nil                                         // no analog reading
        }
        // Only linear sensors exist on the Xserve; refuse to guess at anything else.
        guard lin & 0x7F == 0 else { return nil }
        return (Double(m) * x + Double(b) * pow(10, Double(bExp))) * pow(10, Double(rExp))
    }

    public func value(raw: UInt8) -> Double? {
        kind == .full ? Self.convert(raw, format: analogFormat, lin: linearization, m: m, b: b, rExp: rExp, bExp: bExp) : nil
    }
}

public enum SDRParser {
    static func signed(_ v: Int, bits: Int) -> Int { v >= 1 << (bits - 1) ? v - (1 << bits) : v }

    static func string(_ d: [UInt8], at i: Int) -> String? {
        guard i < d.count, d[i] >> 6 == 3 else { return nil }       // Apple uses 8-bit ASCII only
        let len = Int(d[i] & 0x1F)
        guard i + 1 + len <= d.count else { return nil }
        return String(decoding: d[(i + 1)..<(i + 1 + len)].prefix { $0 != 0 }, as: UTF8.self)
    }

    /// Record layout: ID(2) version(1) type(1) length(1) body(length).
    public static func parse(_ data: Data) throws -> [SensorRecord] {
        let bytes = [UInt8](data)
        var out: [SensorRecord] = []
        var p = 0
        while p + 5 <= bytes.count {
            let len = Int(bytes[p + 4])
            guard p + 5 + len <= bytes.count else { throw LOMError.malformed("SDR repository is truncated at offset \(p)") }
            let r = Array(bytes[p..<(p + 5 + len)])
            p += 5 + len
            if r[3] == 0x01, r.count >= 48, let name = string(r, at: 47) {
                let m = signed(Int(r[24]) | Int(r[25] & 0xC0) << 2, bits: 10)
                let b = signed(Int(r[26]) | Int(r[27] & 0xC0) << 2, bits: 10)
                let rx = signed(Int(r[29] >> 4), bits: 4), bx = signed(Int(r[29] & 0x0F), bits: 4)
                let fmt = r[20] >> 6, lin = r[23], readable = r[18]
                func conv(_ i: Int) -> Double? {
                    SensorRecord.convert(r[i], format: fmt, lin: lin, m: m, b: b, rExp: rx, bExp: bx)
                }
                func threshold(_ bit: UInt8, _ i: Int) -> Double? { readable & bit != 0 ? conv(i) : nil }
                out.append(SensorRecord(kind: .full, number: r[7], entityID: r[8], entityInstance: r[9], sensorType: r[12],
                                        eventType: r[13], name: name, unit: r[21], analogFormat: fmt, linearization: lin,
                                        m: m, b: b, rExp: rx, bExp: bx, nominal: r[30] & 1 != 0 ? conv(31) : nil,
                                        upperCritical: threshold(0x10, 37), upperNonCritical: threshold(0x08, 38),
                                        lowerCritical: threshold(0x02, 40), lowerNonCritical: threshold(0x01, 41)))
            } else if r[3] == 0x02, r.count >= 32, let name = string(r, at: 31) {
                out.append(SensorRecord(kind: .compact, number: r[7], entityID: r[8], entityInstance: r[9], sensorType: r[12],
                                        eventType: r[13], name: name, unit: 0, analogFormat: 3, linearization: 0,
                                        m: 0, b: 0, rExp: 0, bExp: 0, nominal: nil, upperCritical: nil,
                                        upperNonCritical: nil, lowerCritical: nil, lowerNonCritical: nil))
            }
        }
        guard !out.isEmpty else { throw LOMError.malformed("SDR repository contains no sensors") }
        return out
    }
}
