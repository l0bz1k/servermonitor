import CryptoKit
import Foundation
import Security

/// A published version of this program.
public struct Release: Equatable {
    public let version, notes, sha256: String
    public let url: URL
}

public struct UpdateError: LocalizedError, Equatable {
    public let errorDescription: String?
    init(_ t: String) { errorDescription = t }
}

/// Finds, downloads, checks and installs a new version. Everything here blocks: call from a background queue.
public struct Updater {
    public static let gitHub = URL(string: "https://api.github.com/repos/l0bz1k/servermonitor/releases/latest")!
    let feed: URL
    /// Files instead of the network are for trying out only.
    public init(feed: URL = Updater.gitHub) { self.feed = feed }

    /// "0.10" is newer than "0.9". Anything but numbers with dots is never newer.
    public static func isNewer(_ a: String, than b: String) -> Bool {
        func numbers(_ s: String) -> [Int]? {
            let p = s.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            return p.contains { $0 == nil || $0! < 0 } ? nil : p.map { $0! }
        }
        guard var x = numbers(a), var y = numbers(b) else { return false }
        while x.count < y.count { x.append(0) }
        while y.count < x.count { y.append(0) }
        return y.lexicographicallyPrecedes(x)
    }

    public func latest() throws -> Release { try parse(fetch(feed, timeout: 20)) }

    func parse(_ d: Data) throws -> Release {
        struct Answer: Decodable {
            struct Asset: Decodable { let name: String; let browser_download_url: URL; let digest: String? }
            let tag_name: String, body: String?, assets: [Asset]
        }
        guard let a = try? JSONDecoder().decode(Answer.self, from: d) else { throw UpdateError("The list of versions could not be read.") }
        let version = a.tag_name.hasPrefix("v") ? String(a.tag_name.dropFirst()) : a.tag_name
        guard let z = a.assets.first(where: { $0.name.hasSuffix(".zip") }), let h = z.digest, h.hasPrefix("sha256:"), h.count == 71 else {
            throw UpdateError("Version \(version) has no file that this program can install.")
        }
        guard z.browser_download_url.scheme == "https" || feed.isFileURL else { throw UpdateError("The address of version \(version) is not secure.") }
        return Release(version: version, notes: a.body ?? "", sha256: String(h.dropFirst(7)).lowercased(), url: z.browser_download_url)
    }

    private func fetch(_ u: URL, timeout: TimeInterval) throws -> Data {
        let c = URLSessionConfiguration.ephemeral
        (c.timeoutIntervalForRequest, c.timeoutIntervalForResource) = (20, timeout)
        let s = URLSession(configuration: c), done = DispatchSemaphore(value: 0)
        var r: Result<Data, Error> = .failure(UpdateError("No answer."))
        s.dataTask(with: u) { d, a, e in
            if let e { r = .failure(e) } else if let h = a as? HTTPURLResponse, h.statusCode != 200 {
                r = .failure(UpdateError(h.statusCode == 404 ? "No published version was found." : "The server answered with error \(h.statusCode)."))
            } else { r = .success(d ?? Data()) }
            done.signal()
        }.resume()
        done.wait()
        s.finishTasksAndInvalidate()
        return try r.get()
    }

    /// Whether the program at this place can be replaced at all.
    public static func checkPlace(_ app: URL) throws {
        if app.path.contains("/AppTranslocation/") { throw UpdateError("Move the program to the Applications folder first, then open it from there.") }
        let f = FileManager.default
        guard app.pathExtension == "app", f.isWritableFile(atPath: app.path), f.isWritableFile(atPath: app.deletingLastPathComponent().path) else {
            throw UpdateError("This user may not change “\(app.path)”.")
        }
    }

    /// Downloads and checks the new version. The result lies in a temporary folder on the same volume as the program.
    public func prepare(_ r: Release, for app: URL) throws -> URL {
        try Self.checkPlace(app)
        let data = try fetch(r.url, timeout: 600)
        guard SHA256.hash(data: data).map({ String(format: "%02x", $0) }).joined() == r.sha256 else { throw UpdateError("The download is damaged.") }
        let f = FileManager.default
        let dir = try f.url(for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: app, create: true)
        do {
            let zip = dir.appendingPathComponent("update.zip"), out = dir.appendingPathComponent("new")
            try data.write(to: zip)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
            p.arguments = ["-x", "-k", zip.path, out.path]
            p.standardError = FileHandle.nullDevice
            try p.run(); p.waitUntilExit()
            let found = try f.contentsOfDirectory(at: out, includingPropertiesForKeys: nil).filter { $0.pathExtension == "app" }
            guard p.terminationStatus == 0, found.count == 1 else { throw UpdateError("The download does not contain the program.") }
            try Self.check(found[0], version: r.version, replaces: app)
            return found[0]
        } catch { try? f.removeItem(at: dir); throw error }
    }

    static func check(_ new: URL, version: String, replaces old: URL) throws {
        func info(_ u: URL) -> [String: Any] { NSDictionary(contentsOf: u.appendingPathComponent("Contents/Info.plist")) as? [String: Any] ?? [:] }
        let n = info(new), id = n["CFBundleIdentifier"] as? String
        guard id != nil, id == info(old)["CFBundleIdentifier"] as? String else { throw UpdateError("The download is another program.") }
        guard n["CFBundleShortVersionString"] as? String == version else { throw UpdateError("The download is not version \(version).") }
        let need = (n["LSMinimumSystemVersion"] as? String ?? "0").split(separator: ".").map { Int($0) ?? 0 } + [0, 0, 0]
        guard ProcessInfo.processInfo.isOperatingSystemAtLeast(OperatingSystemVersion(majorVersion: need[0], minorVersion: need[1], patchVersion: need[2])) else {
            throw UpdateError("Version \(version) needs macOS \(need[0]).\(need[1]) or later.")
        }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(new as CFURL, [], &code) == errSecSuccess, let code,
              SecStaticCodeCheckValidity(code, SecCSFlags(rawValue: kSecCSStrictValidate | kSecCSCheckNestedCode | kSecCSCheckAllArchitectures), nil) == errSecSuccess else {
            throw UpdateError("The signature of the download is damaged.")
        }
    }

    /// Puts the new version in the place of the old one, in one step. The old one keeps working until it quits.
    public static func install(_ new: URL, over app: URL) throws {
        _ = try FileManager.default.replaceItemAt(app, withItemAt: new, options: .usingNewMetadataOnly)
        try? FileManager.default.removeItem(at: new.deletingLastPathComponent().deletingLastPathComponent())
    }
}
