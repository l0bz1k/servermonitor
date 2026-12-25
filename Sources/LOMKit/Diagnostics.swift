import Foundation

/// Diagnostic mode: commands (no passwords), durations, exit codes, parsing results and errors.
public final class Diagnostics {
    public static let shared = Diagnostics()
    private let queue = DispatchQueue(label: "diagnostics")
    private var handle: FileHandle?
    public private(set) var url: URL?

    public func enable(directory: URL) {
        queue.sync {
            guard handle == nil else { return }
            try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            let u = directory.appendingPathComponent("diagnostics.log")
            if !FileManager.default.fileExists(atPath: u.path) {
                FileManager.default.createFile(atPath: u.path, contents: nil, attributes: [.posixPermissions: 0o600])
            }
            handle = try? FileHandle(forWritingTo: u)
            _ = try? handle?.seekToEnd()
            url = u
        }
    }
    public func disable() { queue.sync { try? handle?.close(); handle = nil } }
    public var isEnabled: Bool { queue.sync { handle != nil } }

    public func log(_ host: String, _ text: String) {
        let d = Date()
        queue.async { [self] in
            guard let handle else { return }
            let t = ISO8601DateFormatter().string(from: d)
            try? handle.write(contentsOf: Data("\(t) [\(host)] \(text)\n".utf8))
        }
    }
}
