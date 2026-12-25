import Foundation
import Security

public struct ServerConfig: Codable, Equatable {
    public var id: UUID
    public var address, user, group: String
    public var frequency: Int           // seconds
    public var savePassword: Bool
    public var notifications: NotificationSettings?
    public init(id: UUID = UUID(), address: String, user: String, group: String = "", frequency: Int = 10, savePassword: Bool = true) {
        (self.id, self.address, self.user, self.group, self.frequency, self.savePassword) = (id, address, user, group, frequency, savePassword)
    }
}

public enum ServerStore {
    public static func load(_ url: URL) -> [ServerConfig] {
        (try? Data(contentsOf: url)).flatMap { try? JSONDecoder().decode([ServerConfig].self, from: $0) } ?? []
    }
    public static func save(_ s: [ServerConfig], to url: URL) throws {
        let e = JSONEncoder(); e.outputFormatting = [.prettyPrinted, .sortedKeys]
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try e.encode(s).write(to: url, options: .atomic)
    }

    /// The original's exchange format: "Server IP, User Name, Update Frequency". Passwords are never exported.
    public static func exportText(_ s: [ServerConfig]) -> String { s.map { "\($0.address), \($0.user), \($0.frequency)\n" }.joined() }

    public enum ImportError: Error { case wrongFormat(line: Int), wrongAddress(line: Int) }
    public static func importText(_ t: String) throws -> [ServerConfig] {
        var out: [ServerConfig] = []
        for (i, line) in t.split(whereSeparator: \.isNewline).enumerated() {
            let f = line.split(separator: ",", omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
            guard f.count == 3, let q = Int(f[2]), q > 0 else { throw ImportError.wrongFormat(line: i + 1) }
            guard IPMITool.isValidHost(f[0]) else { throw ImportError.wrongAddress(line: i + 1) }
            out.append(ServerConfig(address: f[0], user: f[1], frequency: q))
        }
        return out
    }
}

/// The passwords of all servers in one keychain item. macOS asks for permission per item, so one question is enough for any number of servers.
/// Version 0.2 and older kept one item per server; those are only read and removed here.
public final class PasswordVault {
    public static let service = "Server Monitor 2027"
    private static let account = "All LOM passwords"
    private let service: String
    private let lock = NSRecursiveLock()
    /// nil until the item was read. It is never written before that: it would lose the other passwords.
    private var passwords: [String: String]?
    public init(service: String = PasswordVault.service) { self.service = service }

    private func query(_ account: String) -> [CFString: Any] { [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: account] }
    private func data(_ account: String) -> (OSStatus, Data?) {
        var q = query(account); q[kSecReturnData] = true
        var r: CFTypeRef?
        let s = SecItemCopyMatching(q as CFDictionary, &r)
        return (s, r as? Data)
    }

    /// Blocks while macOS asks the user. False when the item exists and could not be read.
    @discardableResult
    public func load() -> Bool {
        lock.lock(); defer { lock.unlock() }
        if passwords != nil { return true }
        let (s, d) = data(Self.account)
        if s == errSecItemNotFound { passwords = [:]; return true }
        guard s == errSecSuccess, let d, let p = try? JSONDecoder().decode([String: String].self, from: d) else { return false }
        passwords = p
        return true
    }
    public func password(_ id: UUID) -> String? { lock.lock(); defer { lock.unlock() }; return passwords?[id.uuidString] }

    /// nil removes a password. False when the keychain did not take the change.
    @discardableResult
    public func set(_ new: [UUID: String?]) -> Bool {
        lock.lock(); defer { lock.unlock() }
        guard load(), var p = passwords else { return false }
        for (k, v) in new { p[k.uuidString] = v }
        if p == passwords { return true }
        guard let d = try? JSONEncoder().encode(p) else { return false }
        let v: [CFString: Any] = [kSecValueData: d, kSecAttrLabel: "Server Monitor 2027: LOM passwords"]
        var s = SecItemUpdate(query(Self.account) as CFDictionary, v as CFDictionary)
        if s == errSecItemNotFound { s = SecItemAdd(query(Self.account).merging(v) { $1 } as CFDictionary, nil) }
        guard s == errSecSuccess else { return false }
        passwords = p
        return true
    }

    // MARK: Items of older versions

    /// Servers that still have an item of their own. Does not read passwords, so macOS asks nothing.
    public func oldItems() -> Set<UUID> {
        let q: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecMatchLimit: kSecMatchLimitAll, kSecReturnAttributes: true]
        var r: CFTypeRef?
        guard SecItemCopyMatching(q as CFDictionary, &r) == errSecSuccess, let l = r as? [[CFString: Any]] else { return [] }
        return Set(l.compactMap { ($0[kSecAttrAccount] as? String).flatMap(UUID.init) })
    }
    /// macOS asks the user when another build of the program wrote the item.
    public func oldPassword(_ id: UUID) -> String? { lock.lock(); defer { lock.unlock() }; return data(id.uuidString).1.flatMap { String(data: $0, encoding: .utf8) } }
    /// Never asks the user. An item of another build cannot be deleted without a question, but it can be overwritten:
    /// then the password is gone and the renamed item is ignored from now on.
    public func deleteOld(_ id: UUID) {
        lock.lock(); defer { lock.unlock() }
        SecKeychainSetUserInteractionAllowed(false)
        defer { SecKeychainSetUserInteractionAllowed(true) }
        let q = query(id.uuidString) as CFDictionary
        if SecItemDelete(q) == errSecSuccess { return }
        guard SecItemUpdate(q, [kSecValueData: Data("moved".utf8)] as CFDictionary) == errSecSuccess else { return }
        SecItemUpdate(q, [kSecAttrService: "\(service) (unused)", kSecAttrLabel: "\(service) (unused)"] as CFDictionary)
    }
}
