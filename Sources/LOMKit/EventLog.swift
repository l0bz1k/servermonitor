import Foundation

public struct SELEvent: Equatable {
    public let id, date, time, component, event, direction, detail: String
    /// nil: the severity cannot be derived from what the LOM recorded.
    public let severity: Health?
    public var isDeasserted: Bool { direction == "Deasserted" }
}

public enum SELParser {
    /// `ipmitool -c sel elist`: id,date,time,sensor,event[,direction[,detail]]
    public static func parse(_ csv: String) -> [SELEvent] {
        csv.split(separator: "\n").compactMap { line in
            let f = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard f.count >= 5, UInt32(f[0], radix: 16) != nil else { return nil }
            let direction = f.count > 5 ? f[5] : ""
            return SELEvent(id: f[0], date: f[1], time: f[2], component: f[3], event: f[4], direction: direction,
                            detail: f.count > 6 ? f[6...].joined(separator: ", ") : "", severity: severity(f[4]))
        }
    }

    static func severity(_ e: String) -> Health? {
        let l = e.lowercased()
        if l.contains("non-recoverable") || l.contains("failure detected") || l.contains("in failed array") || l.contains("drive fault") { return .failure }
        if l.contains("non-critical") || l.contains("critical") || l.contains("ac lost") || l.contains("config") || l.contains("predictive") { return .warning }
        if l.contains("presence detected") || l.contains("drive present") { return .normal }
        return nil
    }
}
