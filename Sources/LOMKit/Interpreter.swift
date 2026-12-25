import Foundation

/// Turns raw LOM replies into a snapshot using the rules recovered from Server Monitor 1.8.
public enum Interpreter {
    public static func pollRequests(_ records: [SensorRecord]) -> [[UInt8]] {
        [[0x00, 0x01], [0x06, 0x01], [0x0A, 0x20], [0x0A, 0x48]] + records.filter(isShown).map { [0x04, 0x2D, $0.number] }
    }

    /// Temperature, voltage, current, fan and power supply sensors, like the original.
    static func isShown(_ r: SensorRecord) -> Bool {
        r.kind == .full ? (1...4).contains(r.sensorType) : r.sensorType == 8
    }

    /// The original's mask: non-recoverable limits are a failure, all other limits a warning.
    static func thresholdState(_ bits: UInt8) -> Health {
        bits & 0x24 != 0 ? .failure : bits & 0x1B != 0 ? .warning : .normal
    }

    /// Bits of the power supply status sensor: 0 presence, 1 failure, 3 input lost, 6 configuration error.
    static func powerSupplyState(_ bits: UInt8) -> [(key: String, state: Health)] {
        var k: [(key: String, state: Health)] = []
        if bits & 0x02 != 0 { k.append(("POWER-SUPPLY-FAILED", .failure)) }
        if bits & 0x08 != 0 { k.append(("POWER-SUPPLY-INPUT-MISSING", .warning)) }
        if bits & 0x40 != 0 { k.append(("POWER-SUPPLY-CONFIGURATION-ERROR", .warning)) }
        return k
    }

    public static func snapshot(records: [SensorRecord], replies: [RawReply], apple: AppleInfoCollector) throws -> Snapshot {
        var s = Snapshot()
        var byRequest: [[UInt8]: RawReply] = [:]
        for r in replies { byRequest[r.request] = r }
        // Without chassis status there is no basis for any statement about the server.
        guard let chassis = byRequest[[0x00, 0x01]]?.data, chassis.count >= 3 else { throw LOMError.malformed("no chassis status") }
        s.poweredOn = chassis[0] & 0x01 != 0
        s.intrusion = chassis[2] & 0x01 != 0
        s.locked = chassis[2] & 0x02 != 0
        s.driveFault = chassis[2] & 0x04 != 0
        s.fanFault = chassis[2] & 0x08 != 0
        s.serviceLED = chassis[2] & 0x30 != 0
        var productID = 0
        if let d = byRequest[[0x06, 0x01]]?.data, d.count >= 11 {
            s.lomVersion = "\(d[2] & 0x7F).\(d[3] >> 4).\(d[3] & 0x0F)"
            productID = Int(d[9]) | Int(d[10]) << 8
        }
        if let d = byRequest[[0x0A, 0x48]]?.data, d.count == 4 {
            s.lomClock = Date(timeIntervalSince1970: TimeInterval((0..<4).reduce(0) { $0 | Int(d[$1]) << (8 * $1) }))
        }

        func reading(_ r: SensorRecord) -> [UInt8]? {
            // Bit 5: reading unavailable. Bit 6 clear: scanning disabled (server is off).
            guard let d = byRequest[[0x04, 0x2D, r.number]]?.data, d.count >= 2, d[1] & 0x20 == 0, d[1] & 0x40 != 0 else { return nil }
            return d
        }
        let supplies = records.filter { $0.kind == .compact && $0.sensorType == 8 }
        /// Sensors of a power supply that is not installed are hidden.
        func supplyPresent(_ r: SensorRecord) -> Bool {
            guard let ps = supplies.first(where: { $0.entityID == r.entityID && $0.entityInstance == r.entityInstance }),
                  let d = reading(ps), d.count >= 3 else { return true }
            return d[2] & 1 != 0
        }
        var temperature: [SensorReading] = [], blowers: [SensorReading] = [], power: [SensorReading] = []
        for r in records.filter(isShown) {
            guard let d = reading(r) else { s.unavailable.append(r.name); continue }
            guard supplyPresent(r) else { continue }
            if r.kind == .compact {
                guard d.count >= 3, d[2] != 0 else { continue }
                let keys = powerSupplyState(d[2])
                power.append(SensorReading(record: r, value: nil, state: keys.map(\.state).max() ?? .normal, statusKeys: keys))
                continue
            }
            guard let v = r.value(raw: d[0]) else { s.unavailable.append(r.name); continue }
            let x = SensorReading(record: r, value: v, state: d.count >= 3 ? thresholdState(d[2]) : .normal, statusKeys: [])
            switch r.sensorType {
            case 1: temperature.append(x)
            case 4: blowers.append(x)
            default: power.append(x)
            }
        }
        (s.temperature, s.blowers, s.power) = (group(temperature), group(blowers), group(power))
        apple.apply(to: &s, productID: productID)
        return s
    }

    static func group(_ readings: [SensorReading]) -> [SensorGroup] {
        let byEntity: [UInt32: [SensorReading]] = Dictionary(grouping: readings) { $0.record.sortKey >> 16 }
        return byEntity.keys.sorted().map { (key: UInt32) -> SensorGroup in
            let sensors = byEntity[key]!.sorted { $0.record.sortKey < $1.record.sortKey }
            return SensorGroup(entityID: UInt8(key >> 8), instance: UInt8(key & 0x7F), sensors: sensors)
        }
    }
}
