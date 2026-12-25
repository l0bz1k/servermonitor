import Foundation

/// What Edit Notifications keeps for one server. The mail settings that count are the ones in the LOM (LOMMail);
/// the fields here come from imported lists and fill the window while the LOM has none.
public struct NotificationSettings: Codable, Equatable {
    public struct Recipient: Codable, Equatable {
        public var address: String
        public init(address: String) { self.address = address }
    }
    /// Raw values of StatusType, and `availability`.
    public var devices: Set<String> = []
    /// Server switched on or off without this program, LOM lost or back.
    public static let availability = "Availability"
    public static let allDevices = Set(StatusType.allCases.map(\.rawValue) + [availability])
    public var onThisMac = false
    public var from = "", subject = "", smtpServer = ""
    public var recipients: [Recipient] = []
    public init() {}
    public var isActive: Bool { !devices.isEmpty && onThisMac }

    /// Tolerant: a list saved by another version must never fail to load because of a missing field.
    public init(from d: Decoder) throws {
        let c = try d.container(keyedBy: CodingKeys.self)
        func v<T: Decodable>(_ k: CodingKeys, _ e: T) -> T { (try? c.decodeIfPresent(T.self, forKey: k)) ?? e }
        devices = v(.devices, []); onThisMac = v(.onThisMac, false)
        from = v(.from, ""); subject = v(.subject, ""); smtpServer = v(.smtpServer, ""); recipients = v(.recipients, [])
    }
}

/// Decides when a silent LOM is worth a message: one missed answer is normal, two in a row are not.
public struct AvailabilityWatch: Equatable {
    private var misses = 0
    private var reported = false
    public init() {}
    /// True when the loss has to be reported now.
    public mutating func missed() -> Bool {
        misses += 1
        guard misses >= 2, !reported else { return false }
        reported = true
        return true
    }
    /// True when a reported loss is over.
    public mutating func answered() -> Bool { defer { self = AvailabilityWatch() }; return reported }
}

public extension Snapshot {
    /// Name and state of every part of a class, in display order.
    func parts(_ t: StatusType) -> [(name: String, state: Health)] {
        func sensors(_ g: [SensorGroup]) -> [(String, Health)] { g.flatMap(\.sensors).map { ($0.record.name, $0.state) } }
        switch t {
        case .memory: return memory.enumerated().map { ($1.name ?? "Slot \($0 + 1)", $1.state) }
        case .drives: return drives.enumerated().map { ($1.location ?? $1.kind ?? "Drive \($0 + 1)", $1.state) }
        case .network: return network.enumerated().map { ($1.userName ?? $1.name ?? "Interface \($0 + 1)", $1.state) }
        case .power: return sensors(power) + ups.map { ($0.name ?? "UPS", $0.state) }
        case .temperature: return sensors(temperature)
        case .blowers: return sensors(blowers)
        case .security: return states(.security).map { ("Enclosure Intrusion", $0) }
        }
    }
    /// Parts whose state differs from `old`. A part that is new counts only when it has a problem.
    func changes(_ t: StatusType, since old: Snapshot) -> [(name: String, state: Health)] {
        let was = Dictionary(old.parts(t).map { ($0.name, $0.state) }, uniquingKeysWith: max)
        return parts(t).filter { was[$0.name] ?? .normal != $0.state }
    }
}
