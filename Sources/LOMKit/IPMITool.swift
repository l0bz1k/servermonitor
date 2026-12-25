import Foundation

public struct ToolResult {
    public var stdout, stderr: String
    public var exitCode: Int32
    public var duration: TimeInterval
    public var timedOut: Bool
    public init(stdout: String, stderr: String, exitCode: Int32, duration: TimeInterval = 0, timedOut: Bool = false) {
        (self.stdout, self.stderr, self.exitCode, self.duration, self.timedOut) = (stdout, stderr, exitCode, duration, timedOut)
    }
}

public struct Credentials {
    public var host, user, password: String
    public init(host: String, user: String, password: String) { (self.host, self.user, self.password) = (host, user, password) }
}

/// Runs the installed ipmitool directly, without a shell. The password travels in the child's
/// environment (IPMI_PASSWORD, option -E), so it is not visible in the process arguments.
public final class IPMITool {
    public let path: String

    public static func locate(custom: String? = nil) -> String? {
        ([custom].compactMap { $0 }.filter { !$0.isEmpty } + ["/opt/homebrew/bin/ipmitool", "/usr/local/bin/ipmitool", "/opt/local/bin/ipmitool"])
            .first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    public init(path: String) { self.path = path }

    public static func isValidHost(_ h: String) -> Bool {
        guard let f = h.unicodeScalars.first, h.count <= 253, f != "-" else { return false }
        return h.unicodeScalars.allSatisfy { $0.isASCII && (CharacterSet.alphanumerics.contains($0) || ".-:".unicodeScalars.contains($0)) }
    }

    /// Blocking. Call from a background queue.
    public func run(_ c: Credentials, _ arguments: [String], timeout: TimeInterval = 30) throws -> ToolResult {
        guard Self.isValidHost(c.host) else { throw LOMError.invalidAddress }
        guard FileManager.default.isExecutableFile(atPath: path) else { throw LOMError.toolMissing }
        let p = Process()
        p.executableURL = URL(fileURLWithPath: path)
        p.arguments = ["-I", "lanplus", "-H", c.host, "-U", c.user, "-E", "-N", "2", "-R", "3"] + arguments
        p.environment = ["IPMI_PASSWORD": c.password, "HOME": NSHomeDirectory(), "PATH": "/usr/bin:/bin", "LC_ALL": "C",
                         "TZ": TimeZone.current.identifier]
        let out = Pipe(), err = Pipe()
        (p.standardOutput, p.standardError, p.standardInput) = (out, err, FileHandle.nullDevice)
        let done = DispatchSemaphore(value: 0)
        p.terminationHandler = { _ in done.signal() }
        let start = Date()
        try p.run()
        // Both pipes are drained concurrently, otherwise a full pipe would block the child.
        var o = Data(), e = Data()
        let group = DispatchGroup()
        DispatchQueue.global().async(group: group) { o = out.fileHandleForReading.readDataToEndOfFile() }
        DispatchQueue.global().async(group: group) { e = err.fileHandleForReading.readDataToEndOfFile() }
        var timedOut = false
        if done.wait(timeout: .now() + timeout) == .timedOut {
            timedOut = true
            p.terminate()
            if done.wait(timeout: .now() + 2) == .timedOut { kill(p.processIdentifier, SIGKILL); done.wait() }
        }
        group.wait()
        let r = ToolResult(stdout: String(decoding: o, as: UTF8.self), stderr: String(decoding: e, as: UTF8.self),
                           exitCode: p.terminationStatus, duration: Date().timeIntervalSince(start), timedOut: timedOut)
        return r
    }

    /// Classifies session-level failures from ipmitool 1.8.19's messages, observed on a real Xserve.
    public static func sessionError(_ r: ToolResult) -> LOMError? {
        if r.timedOut { return .timeout }
        let e = r.stderr
        if e.contains("insufficient resources") { return .command("all sessions of the LOM are in use, it accepts a new one in a few minutes") }
        if e.contains("HMAC is invalid") || e.contains("unauthorized name") || e.contains("RAKP 2 message indicates an error") { return .authentication }
        if e.contains("Unable to establish") || e.contains("Address lookup") || e.contains("Could not open socket") { return .unreachable }
        return nil
    }
}

/// One request of an `ipmitool -v exec` batch together with its outcome.
public struct RawReply: Equatable {
    public let request: [UInt8]             // netFn, command, data…
    public let data: [UInt8]?               // nil when the LOM refused
    public let completionCode: UInt8?
}

/// In verbose mode ipmitool logs every request, reply length and error to stderr, in order,
/// and prints reply bytes to stdout, in the same order. Joining both gives an exact transcript.
public enum ExecTranscript {
    static func number(_ s: Substring, after key: String) -> Int? {
        guard let r = s.range(of: key) else { return nil }
        let t = s[r.upperBound...]
        if t.hasPrefix("0x") { return Int(t.dropFirst(2).prefix { $0.isHexDigit }, radix: 16) }
        return Int(t.prefix { $0.isNumber })
    }

    public static func parse(_ r: ToolResult) throws -> [RawReply] {
        var bytes: [UInt8] = []
        for t in r.stdout.split(whereSeparator: \.isWhitespace) {
            guard t.count == 2, let b = UInt8(t, radix: 16) else { throw LOMError.malformed("unexpected ipmitool output: \(t)") }
            bytes.append(b)
        }
        var out: [RawReply] = [], p = 0
        var request: [UInt8]?, expected = 0
        for line in r.stderr.split(separator: "\n") {
            if line.hasPrefix("RAW REQ (") {
                guard let n = number(line, after: "netfn="), let c = number(line, after: "cmd="), let l = number(line, after: "data_len=")
                else { throw LOMError.malformed("unreadable request line") }
                if let q = request { out.append(RawReply(request: q, data: nil, completionCode: nil)) }
                request = [UInt8(truncatingIfNeeded: n), UInt8(truncatingIfNeeded: c)]
                expected = l
            } else if var q = request, expected > 0, line.hasPrefix(" ") {
                let d = line.split(separator: " ").compactMap { UInt8($0, radix: 16) }
                q += d; expected -= d.count; request = q
            } else if let q = request, line.hasPrefix("RAW RSP ("), let n = number(line, after: "RAW RSP (") {
                guard p + n <= bytes.count else { throw LOMError.malformed("reply data is missing") }
                out.append(RawReply(request: q, data: Array(bytes[p..<(p + n)]), completionCode: 0))
                p += n; request = nil
            } else if let q = request, line.hasPrefix("Unable to send RAW command") {
                out.append(RawReply(request: q, data: nil, completionCode: number(line, after: "rsp=").map { UInt8(truncatingIfNeeded: $0) }))
                request = nil
            }
        }
        if let q = request { out.append(RawReply(request: q, data: nil, completionCode: nil)) }
        guard p == bytes.count else { throw LOMError.malformed("reply data does not match the transcript") }
        return out
    }
}
