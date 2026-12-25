import Foundation

public enum LOMError: Error, Equatable {
    case toolMissing, authentication, unreachable, timeout
    case malformed(String)
    case command(String)
    case invalidAddress
}

/// Raw values match the original application's internal states.
public enum Health: Int, Comparable {
    case normal = 0, warning = 1, failure = 2
    public static func < (a: Health, b: Health) -> Bool { a.rawValue < b.rawValue }
}

public struct SensorReading {
    public let record: SensorRecord
    public let value: Double?
    public let state: Health
    /// Keys into the original Responses.strings (power supply status sensors only).
    public let statusKeys: [(key: String, state: Health)]
}

public struct SensorGroup {
    public let entityID, instance: UInt8
    public let sensors: [SensorReading]
    public var state: Health { sensors.map(\.state).max() ?? .normal }
}

public struct Identity: Equatable {
    public var name, model, serial, osName, osVersion, osBuild, cpuType, bootROM: String?
    public var cpuCount, cpuMHz, ramMB, uptime: Int?
    public init() {}
}

public struct MemorySlot {
    public init(name: String?, speed: String?, type: String?, sizeMB: Int, configuration: Int, state: Health, eccErrors: Int?, set: UInt8 = 0, eccCount: UInt32? = nil) {
        (self.name, self.speed, self.type, self.sizeMB, self.configuration, self.state) = (name, speed, type, sizeMB, configuration, state)
        (self.eccErrors, self.set, self.eccCount) = (eccErrors, set, eccCount)
    }
    public var name, speed, type: String?
    public var sizeMB, configuration: Int
    public var state: Health
    public var eccErrors: Int?
    /// Place in the LOM and the count without the baseline, for Reset ECC Error Count.
    public var set: UInt8 = 0
    public var eccCount: UInt32?
}

/// A UPS or battery the server's operating system knows about.
public struct UPS {
    public var name, connection, firmware: String?
    public var isBattery, inUse: Bool
    public var minutesToEmpty, minutesToFull: Int?
    public var capacity: Int
    public var milliamps, millivolts: Int?
    public var state: Health
    public init(name: String?, connection: String?, firmware: String?, isBattery: Bool, inUse: Bool, minutesToEmpty: Int?, minutesToFull: Int?, capacity: Int, milliamps: Int?, millivolts: Int?, state: Health) {
        (self.name, self.connection, self.firmware, self.isBattery, self.inUse, self.minutesToEmpty) = (name, connection, firmware, isBattery, inUse, minutesToEmpty)
        (self.minutesToFull, self.capacity, self.milliamps, self.millivolts, self.state) = (minutesToFull, capacity, milliamps, millivolts, state)
    }
}

public struct Drive {
    public init(kind: String?, manufacturer: String?, model: String?, bus: String?, location: String?, smartMessage: String?, raidLevel: String?,
                capacityMB: UInt64, bytesRead: UInt64, bytesWritten: UInt64, raidStatus: Int?, rebuildProgress: Int?, state: Health) {
        (self.kind, self.manufacturer, self.model, self.bus, self.location, self.smartMessage, self.raidLevel) = (kind, manufacturer, model, bus, location, smartMessage, raidLevel)
        (self.capacityMB, self.bytesRead, self.bytesWritten, self.raidStatus, self.rebuildProgress, self.state) = (capacityMB, bytesRead, bytesWritten, raidStatus, rebuildProgress, state)
    }
    public var kind, manufacturer, model, bus, location, smartMessage, raidLevel: String?
    public var capacityMB, bytesRead, bytesWritten: UInt64
    public var raidStatus, rebuildProgress: Int?
    public var state: Health
}

public struct NetworkInterface {
    public init(address: String?, mask: String?, hardwareAddress: String?, link: String?, mbps: String?, duplex: String?, name: String?, userName: String?, state: Health) {
        (self.address, self.mask, self.hardwareAddress, self.link, self.mbps) = (address, mask, hardwareAddress, link, mbps)
        (self.duplex, self.name, self.userName, self.state) = (duplex, name, userName, state)
    }
    public var address, mask, hardwareAddress, link, mbps, duplex, name, userName: String?
    public var state: Health
}

public struct Snapshot {
    public var date = Date()
    public var poweredOn = false, serviceLED = false, intrusion = false, locked = false
    /// Chassis fault flags. The original never showed them; this application reports them in the log.
    public var driveFault = false, fanFault = false
    public var temperature: [SensorGroup] = [], blowers: [SensorGroup] = [], power: [SensorGroup] = []
    public var memory: [MemorySlot] = [], drives: [Drive] = [], network: [NetworkInterface] = [], ups: [UPS] = []
    public var identity = Identity()
    /// False when the server's OS (hwmond) has written nothing to the LOM.
    public var hasSystemInfo = false
    public var lomVersion: String?
    public var lomClock: Date?
    /// Sensors the LOM lists but gives no reading for. They are never shown as healthy.
    public var unavailable: [String] = []
    public init() {}

    public func states(_ t: StatusType) -> [Health] {
        switch t {
        case .memory: return memory.map(\.state)
        case .drives: return drives.map(\.state)
        case .power: return power.map(\.state) + ups.map(\.state)
        case .network: return network.map(\.state)
        case .temperature: return temperature.map(\.state)
        case .blowers: return blowers.map(\.state)
        case .security: return poweredOn ? [intrusion ? .warning : .normal] : []
        }
    }
    public var overall: Health { StatusType.allCases.flatMap { states($0) }.max() ?? .normal }
}

/// Order of the icons in the Status Summary column, as in the original.
/// Raw values are the original tab identifiers.
public enum StatusType: String, CaseIterable {
    case memory = "Memory", drives = "Drives", power = "Power", network = "Connectivity"
    case temperature = "Temperature", blowers = "Blowers", security = "Security"
}

public enum PowerOperation: String {
    case shutDown, restart, powerOn, shutDownNow, restartNow

    /// netFn, command, data. The graceful operations use Apple's netFn 0x36, command 0x04,
    /// and are carried out by the server's operating system.
    public var command: [UInt8] {
        switch self {
        case .shutDown: return [0x36, 0x04, 0x01]
        case .restart: return [0x36, 0x04, 0x02]
        case .powerOn: return [0x00, 0x02, 0x01]
        case .shutDownNow: return [0x00, 0x02, 0x00]
        case .restartNow: return [0x00, 0x02, 0x03]
        }
    }
    public var isGraceful: Bool { self == .shutDown || self == .restart }
}

/// Entries of the original "On next restart:" menu, in the original order.
public enum BootOption: Int, CaseIterable {
    case normal = 0, opticalDrive, netBoot, firstInternalDrive, skipCurrentDisk, targetDiskMode, resetNVRAM, netBootDiagnostics

    /// Set System Boot Options requests, byte for byte what the original sends.
    public var commands: [[UInt8]] {
        var device: UInt8 = 0
        var mailbox: [UInt8]?
        switch self {
        case .normal: mailbox = [0, 0]
        case .opticalDrive: device = 0x14
        case .netBoot: device = 0x04
        case .firstInternalDrive: device = 0x08
        case .netBootDiagnostics: device = 0x10
        case .resetNVRAM: mailbox = [1, 2]
        case .targetDiskMode: mailbox = [1, 3]
        case .skipCurrentDisk: mailbox = [1, 4]
        }
        var c: [[UInt8]] = [[0x00, 0x08, 0x04, 0xFF, 0xFF]]
        if let mailbox { c.append([0x00, 0x08, 0x07] + mailbox) }
        c.append([0x00, 0x08, 0x05, 0x80, device, 0, 0, 0])
        return c
    }
}
