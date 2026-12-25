import Security
import XCTest
@testable import LOMKit

/// Fixtures were recorded from a running Xserve3,1 (LOM firmware 1.19).
final class LOMKitTests: XCTestCase {
    let dir = Bundle.module.resourceURL!.appendingPathComponent("Fixtures")
    func text(_ n: String) throws -> String { try String(contentsOf: dir.appendingPathComponent(n), encoding: .utf8) }
    func records() throws -> [SensorRecord] { try SDRParser.parse(Data(contentsOf: dir.appendingPathComponent("sdr.bin"))) }
    func replies() throws -> [RawReply] { try ExecTranscript.parse(ToolResult(stdout: text("poll.out"), stderr: text("poll.err"), exitCode: 0)) }
    func snapshot(_ change: (inout [RawReply]) -> Void = { _ in }) throws -> Snapshot {
        var r = try replies(); change(&r)
        return try Interpreter.snapshot(records: records(), replies: r, apple: AppleInfoCollector())
    }
    func set(_ r: inout [RawReply], _ q: [UInt8], _ d: [UInt8]?) {
        r.removeAll { $0.request == q }; r.append(RawReply(request: q, data: d, completionCode: d == nil ? 0xCB : 0))
    }

    func testVersions() {
        for (a, b) in [("0.10", "0.9"), ("1", "0.99"), ("0.10.1", "0.10"), ("1.0", "0.11")] { XCTAssertTrue(Updater.isNewer(a, than: b)); XCTAssertFalse(Updater.isNewer(b, than: a)) }
        for (a, b) in [("0.10", "0.10"), ("0.10.0", "0.10"), ("1.0-beta", "0.9"), ("", "0.9"), ("9..1", "0.9")] { XCTAssertFalse(Updater.isNewer(a, than: b), a) }
    }
    func testReleaseOfGitHub() throws {
        func answer(_ url: String, _ digest: String) -> Data { Data(#"{"tag_name":"v0.12","body":"News","assets":[{"name":"a.txt","browser_download_url":"https://x/a"},{"name":"S.zip","browser_download_url":"\#(url)","digest":\#(digest)}]}"#.utf8) }
        let h = String(repeating: "ab", count: 32), u = Updater()
        XCTAssertEqual(try u.parse(answer("https://x/S.zip", "\"sha256:\(h)\"")), Release(version: "0.12", notes: "News", sha256: h, url: URL(string: "https://x/S.zip")!))
        XCTAssertThrowsError(try u.parse(answer("http://x/S.zip", "\"sha256:\(h)\"")))
        XCTAssertThrowsError(try u.parse(answer("https://x/S.zip", "null")))
        XCTAssertThrowsError(try u.parse(Data("{}".utf8)))
    }
    /// The whole way with a small program that is made here, and the ways it must fail.
    func testUpdateReplacesProgram() throws {
        let f = FileManager.default, dir = f.temporaryDirectory.appendingPathComponent("update-\(UUID().uuidString)")
        defer { try? f.removeItem(at: dir) }
        func sh(_ c: String) throws { let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/sh"); p.arguments = ["-ec", c]; p.currentDirectoryURL = dir; p.standardError = FileHandle.nullDevice; try p.run(); p.waitUntilExit(); XCTAssertEqual(p.terminationStatus, 0, c) }
        func make(_ path: String, _ version: String, id: String = "x.y", system: String = "11.0") throws {
            let c = dir.appendingPathComponent(path + "/Contents")
            try f.createDirectory(at: c.appendingPathComponent("MacOS"), withIntermediateDirectories: true)
            try f.copyItem(atPath: "/usr/bin/true", toPath: c.path + "/MacOS/t")
            NSDictionary(dictionary: ["CFBundleIdentifier": id, "CFBundleExecutable": "t", "CFBundlePackageType": "APPL", "CFBundleShortVersionString": version, "LSMinimumSystemVersion": system]).write(to: c.appendingPathComponent("Info.plist"), atomically: true)
            try sh("codesign --force --sign - '\(path)'")
        }
        func offer(_ version: String, _ change: String = ":", id: String = "x.y", system: String = "11.0", hash: String? = nil) throws -> (Updater, Release) {
            try sh("rm -rf n S.zip"); try make("n/A.app", version, id: id, system: system)
            try sh("\(change); ditto -c -k --keepParent n/A.app S.zip; shasum -a 256 S.zip | cut -c1-64 > hash")
            let h = try hash ?? String(contentsOf: dir.appendingPathComponent("hash"), encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), feed = dir.appendingPathComponent("feed")
            try Data(#"{"tag_name":"v2.0","assets":[{"name":"S.zip","browser_download_url":"\#(dir.appendingPathComponent("S.zip").absoluteString)","digest":"sha256:\#(h)"}]}"#.utf8).write(to: feed)
            let u = Updater(feed: feed)
            return (u, try u.latest())
        }
        try f.createDirectory(at: dir, withIntermediateDirectories: true)
        try make("My Name.app", "1.0")
        let app = dir.appendingPathComponent("My Name.app")
        func version() -> String? { NSDictionary(contentsOf: app.appendingPathComponent("Contents/Info.plist"))?["CFBundleShortVersionString"] as? String }
        for (what, o) in [("damaged", try offer("2.0", hash: String(repeating: "00", count: 32)))] { XCTAssertThrowsError(try o.0.prepare(o.1, for: app), what) { XCTAssertTrue($0.localizedDescription.contains("damaged")) } }
        for (part, make) in [("another program", { try offer("2.0", id: "x.z") }), ("not version", { try offer("1.5") }), ("needs macOS", { try offer("2.0", system: "99.0") }),
                             ("signature", { try offer("2.0", "echo x >> n/A.app/Contents/MacOS/t") }), ("signature", { try offer("2.0", "codesign --remove-signature n/A.app") })] as [(String, () throws -> (Updater, Release))] {
            let (u, r) = try make()
            XCTAssertThrowsError(try u.prepare(r, for: app), part) { XCTAssertTrue($0.localizedDescription.contains(part), "\(part): \($0.localizedDescription)") }
            XCTAssertEqual(version(), "1.0")
        }
        let (u, r) = try offer("2.0")
        let new = try u.prepare(r, for: app)
        XCTAssertEqual(version(), "1.0")
        try Updater.install(new, over: app)
        XCTAssertEqual(version(), "2.0")
        XCTAssertFalse(f.fileExists(atPath: new.path))
        try sh("codesign --verify --strict 'My Name.app'")
        try sh("chmod a-w 'My Name.app'")
        XCTAssertThrowsError(try Updater.checkPlace(app))
        try sh("chmod u+w 'My Name.app'")
        XCTAssertThrowsError(try Updater.checkPlace(URL(fileURLWithPath: "/private/var/folders/x/AppTranslocation/y/d/A.app")))
    }

    func testThresholdsMatchIpmitool() throws {
        // sensor.txt: `ipmitool sensor` of the same machine. Columns 7 and 8 are lower and upper non-critical.
        let recs = try records()
        var checked = 0
        for line in try text("sensor.txt").split(separator: "\n") {
            let f = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
            guard f.count == 10, let r = recs.first(where: { $0.name == f[0] && $0.kind == .full }) else { continue }
            for (v, t) in [(r.lowerNonCritical, f[6]), (r.upperNonCritical, f[7])] {
                if t == "na" { XCTAssertNil(v, f[0]) } else { XCTAssertEqual(try XCTUnwrap(v, f[0]), Double(t)!, accuracy: 0.0006, f[0]); checked += 1 }
            }
        }
        XCTAssertGreaterThan(checked, 60)
    }
    func testHealthyServer() throws {
        let s = try snapshot()
        XCTAssertTrue(s.poweredOn)
        XCTAssertEqual(s.overall, .normal)
        XCTAssertEqual(s.lomVersion, "1.1.9")
        XCTAssertFalse(s.hasSystemInfo)
        XCTAssertEqual(s.power.filter { $0.entityID == 10 }.count, 2)
        XCTAssertEqual(s.blowers.flatMap(\.sensors).count, 18)
    }
    func testMissingReadingIsNeverHealthy() throws {
        let s = try snapshot()
        XCTAssertTrue(s.unavailable.contains("CPU B HS"))
        XCTAssertFalse(s.temperature.flatMap(\.sensors).contains { $0.record.name == "CPU B HS" })
        let t = try snapshot { self.set(&$0, [0x04, 0x2D, 0x38], nil) }
        XCTAssertTrue(t.unavailable.contains("CPU A HS"))
    }
    func testThresholdStates() throws {
        let w = try snapshot { self.set(&$0, [0x04, 0x2D, 0x10], [0x05, 0xC0, 0xC1]) }
        XCTAssertEqual(w.overall, .warning)
        XCTAssertEqual(Interpreter.thresholdState(0xC4), .failure)
        XCTAssertEqual(Interpreter.thresholdState(0xE0), .failure)
        XCTAssertEqual(Interpreter.thresholdState(0xD0), .warning)
        XCTAssertEqual(Interpreter.thresholdState(0xC0), .normal)
    }
    func testPowerSupply() throws {
        let lost = try snapshot { self.set(&$0, [0x04, 0x2D, 0x72], [0, 0xC0, 0x09, 0x80]) }
        XCTAssertEqual(lost.power.first { $0.entityID == 10 && $0.instance == 2 }?.state, .warning)
        let failed = try snapshot { self.set(&$0, [0x04, 0x2D, 0x72], [0, 0xC0, 0x03, 0x80]) }
        XCTAssertEqual(failed.overall, .failure)
        let absent = try snapshot { self.set(&$0, [0x04, 0x2D, 0x72], [0, 0xC0, 0x00, 0x80]) }
        XCTAssertFalse(absent.temperature.contains { $0.entityID == 10 && $0.instance == 2 })
    }
    func testServerOff() throws {
        let s = try snapshot { r in
            self.set(&r, [0x00, 0x01], [0x00, 0x00, 0x40])
            r = r.map { $0.request.first == 0x04 ? RawReply(request: $0.request, data: [0, 0x20, 0xC0], completionCode: 0) : $0 }
        }
        XCTAssertFalse(s.poweredOn)
        XCTAssertTrue(s.temperature.isEmpty && s.blowers.isEmpty && s.power.isEmpty)
        XCTAssertTrue(s.states(.security).isEmpty)
    }
    func testNoChassisStatusIsAnError() { XCTAssertThrowsError(try snapshot { self.set(&$0, [0x00, 0x01], nil) }) }

    func testTranscriptRejectsMismatch() {
        let e = "RAW REQ (channel=0x0 netfn=0x0 lun=0x0 cmd=0x1 data_len=0)\nRAW RSP (3 bytes)\n"
        XCTAssertEqual(try ExecTranscript.parse(ToolResult(stdout: " 21 01 40\n", stderr: e, exitCode: 0)), [RawReply(request: [0, 1], data: [0x21, 1, 0x40], completionCode: 0)])
        XCTAssertThrowsError(try ExecTranscript.parse(ToolResult(stdout: " 21 01\n", stderr: e, exitCode: 0)))
        XCTAssertThrowsError(try ExecTranscript.parse(ToolResult(stdout: " 21 01 40 00\n", stderr: e, exitCode: 0)))
        XCTAssertThrowsError(try ExecTranscript.parse(ToolResult(stdout: "hello\n", stderr: e, exitCode: 0)))
    }
    func testSessionErrors() {
        func e(_ s: String) -> LOMError? { IPMITool.sessionError(ToolResult(stdout: "", stderr: s, exitCode: 1)) }
        XCTAssertEqual(e("> RAKP 2 HMAC is invalid\nError: Unable to establish IPMI v2 / RMCP+ session"), .authentication)
        XCTAssertEqual(e("RAKP 2 message indicates an error : unauthorized name\nError: Unable to establish IPMI v2 / RMCP+ session"), .authentication)
        XCTAssertEqual(e("Error: Unable to establish IPMI v2 / RMCP+ session"), .unreachable)
        XCTAssertEqual(e("RAKP 2 message indicates an error : insufficient resources for session\nError: Unable to establish IPMI v2 / RMCP+ session"), .command("all sessions of the LOM are in use, it accepts a new one in a few minutes"))
        XCTAssertNil(e("Get HPM.x Capabilities request failed, compcode = d4"))
    }
    func testEventLog() throws {
        let l = SELParser.parse(try text("sel.csv"))
        XCTAssertGreaterThan(l.count, 100)
        XCTAssertTrue(l.contains { $0.component.contains("PSU2 12V") && $0.severity == .warning && $0.detail.hasPrefix("Reading") })
        XCTAssertNil(SELParser.parse("1,01/01/20,00:00:00,Something,Unheard of,Asserted")[0].severity)
    }
    /// Layout comes from disassembly; no Xserve with hwmond was available. Synthetic data, not a recording.
    func testAppleSystemInfoBlocks() {
        var c = AppleInfoCollector()
        let name = AppleKey(.systemName), text = Array("averylongservername.example.com".utf8)
        let payload: [UInt8] = [1, UInt8(text.count + 1)] + text + [0]
        let first = [0x11, UInt8(payload.count), 0] + payload.prefix(20)
        c.absorb([(name, 0, first), (AppleKey(.memory), 0, [0x11, 0, 0] + [UInt8](repeating: 0, count: 30))])
        XCTAssertEqual(c.pending.count, 1)
        c.absorb([(name, 1, [0x11] + payload.dropFirst(20))])
        var s = Snapshot(); c.apply(to: &s, productID: 4)
        XCTAssertEqual(s.identity.name, "averylongservername.example.com")
        XCTAssertTrue(c.pending.isEmpty && s.memory.isEmpty)
    }
    func testPowerCommands() {
        XCTAssertEqual(PowerOperation.shutDown.command, [0x36, 4, 1])
        XCTAssertEqual(PowerOperation.shutDownNow.command, [0, 2, 0])
        XCTAssertEqual(PowerOperation.restartNow.command, [0, 2, 3])
        XCTAssertEqual(BootOption.netBoot.commands, [[0, 8, 4, 0xFF, 0xFF], [0, 8, 5, 0x80, 4, 0, 0, 0]])
        XCTAssertEqual(BootOption.resetNVRAM.commands[1], [0, 8, 7, 1, 2])
    }
    func testHostAndImport() throws {
        XCTAssertTrue(IPMITool.isValidHost("10.0.0.33")); XCTAssertTrue(IPMITool.isValidHost("xserve-lom.example.com"))
        for h in ["", "-oops", "a b", "a;rm", "$(x)"] { XCTAssertFalse(IPMITool.isValidHost(h), h) }
        let l = try ServerStore.importText("10.0.0.1, admin, 30\n10.0.0.2, admin, 60\n")
        XCTAssertEqual(l.map(\.frequency), [30, 60])
        XCTAssertThrowsError(try ServerStore.importText("10.0.0.1, admin"))
        XCTAssertFalse(ServerStore.exportText(l).contains("password"))
    }
    /// Works with items of its own service only and removes them.
    func testPasswordVault() throws {
        let service = "Server Monitor 2027 test \(UUID().uuidString)", a = UUID(), b = UUID(), old = UUID()
        let all: [CFString: Any] = [kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecMatchLimit: kSecMatchLimitAll]
        defer { while SecItemDelete(all.filter { $0.key != kSecMatchLimit } as CFDictionary) == errSecSuccess {} }
        func count() -> Int { var q = all; q[kSecReturnAttributes] = true; var r: CFTypeRef?; _ = SecItemCopyMatching(q as CFDictionary, &r); return (r as? [Any])?.count ?? 0 }
        let v = PasswordVault(service: service)
        guard v.set([a: "first", b: "sécond"]) else { throw XCTSkip("keychain is not available") }
        XCTAssertEqual(count(), 1)                                      // one item for all servers
        XCTAssertTrue(v.set([a: "changed"]))
        let again = PasswordVault(service: service)
        XCTAssertNil(again.password(a)); XCTAssertTrue(again.load())
        XCTAssertEqual([again.password(a), again.password(b)], ["changed", "sécond"])
        XCTAssertTrue(again.set([a: nil])); XCTAssertNil(again.password(a)); XCTAssertEqual(again.password(b), "sécond")

        // An item of version 0.2.
        SecItemAdd([kSecClass: kSecClassGenericPassword, kSecAttrService: service, kSecAttrAccount: old.uuidString, kSecValueData: Data("old".utf8)] as CFDictionary, nil)
        XCTAssertEqual(v.oldItems(), [old]); XCTAssertEqual(v.oldPassword(old), "old")
        v.deleteOld(old)
        XCTAssertTrue(v.oldItems().isEmpty); XCTAssertEqual(count(), 1)

        // An unreadable item is never overwritten.
        SecItemUpdate([kSecClass: kSecClassGenericPassword, kSecAttrService: service] as CFDictionary, [kSecValueData: Data("x".utf8)] as CFDictionary)
        let broken = PasswordVault(service: service)
        XCTAssertFalse(broken.load()); XCTAssertFalse(broken.set([a: "x"]))
    }
    func testTimeoutAndPasswordHandling() throws {
        // A stand-in for ipmitool that prints its arguments and environment, then hangs.
        let f = FileManager.default.temporaryDirectory.appendingPathComponent("fake-\(UUID().uuidString)")
        try "#!/bin/sh\necho \"$@\"\necho \"$IPMI_PASSWORD\" >&2\nexec sleep 30\n".write(to: f, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: f.path)
        defer { try? FileManager.default.removeItem(at: f) }
        let r = try IPMITool(path: f.path).run(Credentials(host: "10.0.0.1", user: "u", password: "s3cret; $(id)"), ["raw", "0x00"], timeout: 3)
        XCTAssertTrue(r.timedOut)
        XCTAssertLessThan(r.duration, 8)
        XCTAssertFalse(r.stdout.contains("s3cret"))
        XCTAssertTrue(r.stderr.contains("s3cret; $(id)"))
        XCTAssertEqual(IPMITool.sessionError(r), .timeout)
    }
    func testClockRequest() {
        // 24 Dec 2026 17:09:12 UTC
        XCTAssertEqual(IPMIToolBackend.clockRequest(Date(timeIntervalSince1970: 1_798_132_152)), [0x0A, 0x49, 0xB8, 0x51, 0x2D, 0x6B])
    }
    /// Records in the form a Mac OS X Server 10.6.8 machine writes them: a stray byte follows the zero of many strings.
    func testAppleRecordsFromServer() {
        func str(_ t: String, _ stray: UInt8?) -> [UInt8] {
            var b = [UInt8](t.utf8)
            b.append(0)
            if let stray { b.append(stray) }
            b.insert(UInt8(b.count), at: 0)
            return b
        }
        func le(_ v: UInt64, _ n: Int) -> [UInt8] { (0..<n).map { UInt8(truncatingIfNeeded: v >> (8 * UInt64($0))) } }
        var c = AppleInfoCollector()
        func put(_ p: AppleParameter, _ set: UInt8, _ parts: [UInt8]...) {
            let d: [UInt8] = Array(parts.joined())
            let head: [UInt8] = [0x11, UInt8(d.count), 0]
            c.absorb([(AppleKey(p, set), 0, head + d)])
        }
        put(.currentOS, 0, [1], str("Mac OS X Server", 0), str("10.6.8", 0x83), str("10K549", 0))
        put(.memory, 0, [0, 2, 0, 8, 0, 0, 1], str("CPUA/A4", 0x03), str("1066 MHz", 0), str("DDR3", 0xF7))
        put(.memoryDynamic, 0, le(0, 4), le(3, 4), [1])
        put(.memory, 1, [0, 2, 0, 4, 0, 0, 1], str("CPUA/A1", 0), str("1066 MHz", nil), str("DDR3", 0xC6))
        put(.memoryDynamic, 1, le(0, 4), le(9, 4), le(0x8000_0007, 4), [1])
        put(.driveStatic, 0, le(152_627, 8), [1], str("disk0", 0x2E), str("Western Digital", 0), str("WD1602ABJS   ", 0x9A), str("SAS", 0xC4), str("Internal (Bay 1)", 0))
        put(.driveDynamic, 0, le(64, 8), le(32, 8), le(0, 8), le(0x8000_0007, 4), le(0, 8), [1], str("No Warnings", 0x74), str("Mirror", 0x3A))
        put(.networkStatic, 0, [1], str("00:11:22:33:44:55", 0), str("Ethernet 1", 0), str("en0", 0xA5))
        put(.networkDynamic, 0, le(0, 20), [1], str("10.0.0.2", 0), str("255.255.254.0", 0), str("active", 0xF7), str("1000baseT", 0x2D), str("full-duplex", 0x21))
        var s = Snapshot(); c.apply(to: &s, productID: 4)
        XCTAssertEqual([s.identity.osName, s.identity.osVersion, s.identity.osBuild], ["Mac OS X Server", "10.6.8", "10K549"])
        XCTAssertEqual(s.memory.map(\.name), ["CPUA/A4", "CPUA/A1"])
        XCTAssertEqual(s.memory.map(\.type), ["DDR3", "DDR3"])
        XCTAssertEqual(s.memory.map(\.speed), ["1066 MHz", "1066 MHz"])
        XCTAssertEqual(s.memory.map(\.eccErrors), [3, 2])
        let d = s.drives.first
        XCTAssertEqual([d?.model, d?.bus, d?.location, d?.smartMessage, d?.raidLevel], ["WD1602ABJS", "SAS", "Internal (Bay 1)", "No Warnings", "Mirror"])
        XCTAssertEqual(d?.raidStatus, 7)
        let n = s.network.first
        XCTAssertEqual([n?.link, n?.mbps, n?.duplex, n?.name], ["active", "1000baseT", "full-duplex", "en0"])
        XCTAssertEqual(s.overall, .normal)
    }

    // MARK: LOM setup against a simulated LOM

    private func lab(_ occupied: String = "") -> (SimulatedLOM, LOMConfigurator, Credentials) {
        let l = SimulatedLOM(address: "10.0.0.5", user: "admin", password: "password1")
        return (l, LOMConfigurator(exchange: l.exchange, wait: { _ in }, answersPing: { $0 == occupied }), Credentials(host: "10.0.0.5", user: "admin", password: "password1"))
    }
    private func address(_ ip: String, _ mask: String = "255.255.255.0", _ router: String = "10.0.0.254") -> LOMAddress { LOMAddress(ip: IPv4(ip)!, mask: IPv4(mask)!, router: IPv4(router)!) }

    func testReadSetup() throws {
        let (_, k, c) = lab(), s = try k.read(c)
        XCTAssertEqual(s.channels.map(\.number), [2])
        XCTAssertEqual(s.channels[0].address, address("10.0.0.5"))
        XCTAssertEqual(s.port, 1)
        XCTAssertEqual(s.accounts, [LOMAccount(id: 2, name: "admin", level: 4)])
        XCTAssertEqual([s.maximumAccounts, s.freeAccountID ?? 0], [15, 3])
    }
    func testAddressIsWrittenLastAndVerified() throws {
        let (l, k, c) = lab(), s = try k.read(c)
        let after = try k.change(c, s, channel: 0, to: address("10.0.1.7", "255.255.254.0", "10.0.0.1"))
        XCTAssertEqual(after.host, "10.0.1.7")
        XCTAssertEqual(l.written.map { $0[3] }, [6, 12, 3])     // mask, router, address
        XCTAssertEqual(l.address, address("10.0.1.7", "255.255.254.0", "10.0.0.1"))
        XCTAssertEqual(try k.change(after, k.read(after), channel: 0, to: l.address).host, after.host)
        XCTAssertEqual(l.written.count, 3)                      // nothing changed, nothing sent
    }
    func testAddressProblems() throws {
        XCTAssertNotNil(address("10.0.0.0").problem)
        XCTAssertNotNil(address("10.0.0.255").problem)
        XCTAssertNotNil(address("10.0.0.5", "255.0.255.0").problem)
        XCTAssertNotNil(address("10.0.0.5", "255.255.255.0", "10.0.1.1").problem)
        XCTAssertNil(address("10.0.0.5", "255.255.255.0", "0.0.0.0").problem)
        XCTAssertNil(IPv4("10.0.0.256")); XCTAssertNil(IPv4("10.0.0")); XCTAssertNil(IPv4("10.0.0.+1"))
        let (l, k, c) = lab("10.0.0.9"), s = try k.read(c)
        XCTAssertThrowsError(try k.change(c, s, channel: 0, to: address("10.0.0.9")))   // in use by another device
        l.refuse = [0x0C, 1, 2, 3]
        XCTAssertThrowsError(try k.change(c, s, channel: 0, to: address("10.0.0.8")))
        XCTAssertEqual(l.address, address("10.0.0.5"))
    }
    func testPortChangeSurvivesRestart() throws {
        let (l, k, c) = lab(), s = try k.read(c)
        try k.change(c, s, port: 2)
        XCTAssertEqual(l.port, 2)
        XCTAssertEqual(l.written.map { Array($0.prefix(2)) }, [[0x36, 0x21], [6, 2]])
    }
    func testAccounts() throws {
        let (l, k, c) = lab()
        var s = try k.read(c)
        // Add one, and give the account in use a new name and a 20 character password.
        var a = s.accounts
        a[0].name = "chief"; a[0].newPassword = "12345678901234567890"
        a.append(LOMAccount(id: s.freeAccountID!, name: "guest", level: 2, newPassword: "guestpass"))
        let after = try k.change(c, s, accounts: a)
        XCTAssertEqual([after.user, after.password], ["chief", "12345678901234567890"])
        XCTAssertEqual(l.users[3]?.name, "guest"); XCTAssertEqual(l.users[3]?.level, 2); XCTAssertEqual(l.users[3]?.enabled, true)
        XCTAssertThrowsError(try k.read(c)) { XCTAssertEqual($0 as? LOMError, .authentication) }
        // Delete it again.
        s = try k.read(after)
        _ = try k.change(after, s, accounts: s.accounts.filter { $0.name != "guest" })
        XCTAssertEqual(l.users[3]?.name, ""); XCTAssertEqual(l.users[3]?.level, 15); XCTAssertEqual(l.users[3]?.enabled, false)
    }
    func testAccountInUseIsProtected() throws {
        let (l, k, c) = lab(), s = try k.read(c)
        XCTAssertThrowsError(try k.change(c, s, accounts: []))
        XCTAssertThrowsError(try k.change(c, s, accounts: [LOMAccount(id: 2, name: "admin", level: 2)]))
        XCTAssertThrowsError(try k.change(c, s, accounts: s.accounts + [LOMAccount(id: 3, name: "x", level: 2)]))                          // no password
        XCTAssertThrowsError(try k.change(c, s, accounts: s.accounts + [LOMAccount(id: 3, name: "x", level: 2, newPassword: "short")]))
        XCTAssertThrowsError(try k.change(c, s, accounts: s.accounts + [LOMAccount(id: 3, name: "admin", level: 2, newPassword: "password1")]))
        XCTAssertTrue(l.written.isEmpty)
    }

    // MARK: Lists of the original, mail and notifications

    func testLegacyList() throws {
        let d = Data(base64Encoded: "BAtzdHJlYW10eXBlZIHoA4QBQISEhA5OU011dGFibGVBcnJheQCEhAdOU0FycmF5AISECE5TT2JqZWN0AIWEAWkCkoSEhA1OS1NlcnZlclByb3h5AISEDlBITVNlcnZlclByb3h5AJWShISECE5TTnVtYmVyAISEB05TVmFsdWUAlYQBKoSWlgKGkoSEhAhOU1N0cmluZwGVhAErCDEwLjAuMC41hpKEnp0IbG9tYWRtaW6GkoSam4SEAXGehwlMU+cAAAAAhpKEmpucloEsAYaShZKEnp0Pb25lQGV4YW1wbGUuY29thpKEk5YBkoSenRFhZG1pbkBleGFtcGxlLmNvbYaGkoSTlgGShJqbhIQBY58AhoaShJ6dB29uZS1sb22GkoSenQCGkoSenQEwhpKEnp0IMTAuMC4wLjGGhpKEl5KEmpuclgKGkoSenQgxMC4wLjAuNoaShJ6dCG9wZXJhdG9yhpKEmpuhnocJTFPnAAAAAIaShJqbnJaBLAGGkoWShJ6dD3R3b0BleGFtcGxlLmNvbYaShJOWApKEnp0RYWRtaW5AZXhhbXBsZS5jb22GkoSenRFwYWdlckBleGFtcGxlLmNvbYaGkoSTlgKShJqbqJ8AhpKEmpuonwGGhpKEnp0HdHdvLWxvbYaShJ6dAIaShJ6dATCGkoSenQgxMC4wLjAuMoaGhg==")!
        XCTAssertTrue(LegacyList.recognizes(d))
        let l = try LegacyList.servers(d)
        XCTAssertEqual(l.map(\.address), ["10.0.0.5", "10.0.0.6"])
        XCTAssertEqual(l.map(\.user), ["lomadmin", "operator"])
        XCTAssertEqual(l.map(\.frequency), [300, 300])
        let n = try XCTUnwrap(l[1].notifications)
        XCTAssertEqual([n.from, n.subject, n.smtpServer], ["two@example.com", "two-lom", "10.0.0.2"])
        XCTAssertEqual(n.recipients, [.init(address: "admin@example.com"), .init(address: "pager@example.com")])
        XCTAssertFalse(n.isActive)          // an import never starts sending by itself
        for k in 0..<d.count { XCTAssertThrowsError(try LegacyList.servers(d.prefix(k))) }
        for k in 14..<d.count { var x = d; x[k] ^= 0xFF; _ = try? LegacyList.servers(x) }      // must not crash
    }
    /// Lists saved before notifications existed must still load.
    func testOldStoreLoads() throws {
        let j = #"[{"address":"10.0.0.1","frequency":60,"group":"","id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","savePassword":true,"user":"a"}]"#
        XCTAssertNil(try JSONDecoder().decode([ServerConfig].self, from: Data(j.utf8))[0].notifications)
    }
    func testAvailabilityWatch() {
        var w = AvailabilityWatch()
        XCTAssertFalse(w.missed()); XCTAssertFalse(w.answered())        // one lost answer is no news
        XCTAssertFalse(w.missed()); XCTAssertTrue(w.missed()); XCTAssertFalse(w.missed())
        XCTAssertTrue(w.answered()); XCTAssertFalse(w.answered())
    }
    func testChangesNameTheSensor() throws {
        let a = try snapshot(), b = try snapshot { self.set(&$0, [0x04, 0x2D, 0x72], [0, 0xC0, 0x09, 0x80]) }
        XCTAssertEqual(b.changes(.power, since: a).map(\.name), ["PS2 Status"])
        XCTAssertEqual(a.changes(.power, since: b).map(\.state), [.normal])
        XCTAssertTrue(b.changes(.blowers, since: a).isEmpty)
    }

    // MARK: Mail sent by the LOM

    private func mail(_ to: [String] = ["admin@example.com"]) -> LOMMail {
        var m = LOMMail()
        (m.isOn, m.from, m.subject, m.smtpServer, m.recipients) = (true, "xserve@example.com", "Xserve 1", "10.0.0.25", to)
        m.devices = [.power, .blowers]
        return m
    }
    func testMailIsStoredInTheLOM() throws {
        let (l, k, c) = lab()
        var s = try k.readMail(c)
        XCTAssertFalse(s.mail.isOn); XCTAssertEqual(s.limit, 4); XCTAssertTrue(s.mail.devices.isEmpty)
        let long = "a.very.long.recipient.address.of.fifty@mail.example.com"
        s = try k.change(c, s, mail: mail([long, "b@example.com"]), name: "xserve-1")
        XCTAssertEqual(s.mail, mail([long, "b@example.com"]))
        XCTAssertFalse(l.mailLocked)
        XCTAssertEqual(l.policies[2], [0x18, 0x21, 0]); XCTAssertEqual(l.policies[4], [0x18, 0x22, 0]); XCTAssertEqual(l.policies[6], [0, 0, 0])
        XCTAssertEqual(l.destinations[[0x12, 1]], [6, 0, 0])
        XCTAssertEqual(l.destinations[[0x13, 2]], [0, 0, 10, 0, 0, 25, 0, 0, 0, 0, 0, 0])
        XCTAssertEqual(l.filters.map { $0[0] }, [0x40, 0xC0, 0xC0, 0x40, 0x40, 0x40, 0x40, 0xC0, 0x00])       // order of the simulated filters
        XCTAssertEqual(try k.testMail(c, s), [nil, nil])
        // A shorter list with shorter texts leaves nothing behind.
        s = try k.change(c, s, mail: mail(["b@x.org"]), name: "xserve-1")
        XCTAssertEqual(s.mail.recipients, ["b@x.org"])
        XCTAssertFalse(l.mail.values.contains { String(decoding: $0, as: UTF8.self).contains("mail.example.com") })
        // Switching off keeps the texts.
        var off = s.mail; off.isOn = false
        s = try k.change(c, s, mail: off, name: "xserve-1")
        XCTAssertFalse(s.mail.isOn); XCTAssertEqual(s.mail.from, "xserve@example.com")
        XCTAssertEqual(l.policies[2], [0, 0, 0]); XCTAssertEqual(l.destinations[[0x12, 1]], [0, 0, 0])
        XCTAssertThrowsError(try k.testMail(c, s))
    }
    func testServerNameIsStoredInTheLOM() throws {
        let (l, k, c) = lab()
        XCTAssertNil(try k.read(c).name)
        let mailKey: [UInt8] = [1, 0]
        // One block, exactly the first block, two and three blocks.
        for n in ["rack1", String(repeating: "a", count: 27), String(repeating: "b", count: 28), "Сервер архива 1", String(repeating: "c", count: 64)] {
            try k.change(c, name: n, mailName: n)
            XCTAssertEqual(try k.read(c).name, n)
            XCTAssertEqual(l.info[[2, 0]], [1, UInt8(n.utf8.count + 1)] + Array(n.utf8) + [0])
        }
        try k.change(c, name: "Архив", mailName: "Архив")
        XCTAssertEqual(l.mail[mailKey].map { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }, "?????")
        XCTAssertFalse(l.mailLocked)
        // The same bytes as the poll reads them. The name alone is no sign of hwmond.
        var a = AppleInfoCollector(), s = Snapshot()
        a.absorb([(AppleKey(.systemName), 0, [0x11, UInt8(l.info[[2, 0]]!.count), 0] + l.info[[2, 0]]!)])
        a.apply(to: &s, productID: 4)
        XCTAssertEqual(s.identity.name, "Архив"); XCTAssertFalse(s.hasSystemInfo)
        try k.change(c, name: "", mailName: "xserve-lom.example")
        XCTAssertNil(try k.read(c).name)
        XCTAssertThrowsError(try k.change(c, name: String(repeating: "d", count: 65), mailName: "x"))
        XCTAssertThrowsError(try k.change(c, name: "a\nb", mailName: "x"))
        l.refuse = [0x36, 0x01]
        XCTAssertThrowsError(try k.change(c, name: "x", mailName: "x"))
    }
    func testSilentHostIsNoticedQuickly() {
        let t = Date()
        XCTAssertFalse(LOMScanner.answers("127.0.0.1", port: 9))
        XCTAssertLessThan(Date().timeIntervalSince(t), 4)
    }
    /// Completion code 0x81: seen on a real LOM after its mail server had broken off a message.
    func testMailStuck() throws {
        let (l, k, c) = lab(), s = try k.change(c, try k.readMail(c), mail: mail(), name: "x")
        l.stuck = (true, clears: true)
        XCTAssertEqual(try k.testMail(c, s), [nil])
        l.stuck = (true, clears: false)
        XCTAssertEqual(try k.testMail(c, s), [LOMConfigurator.mailIsStuck])
        try k.restart(c)
        XCTAssertEqual(try k.testMail(c, s), [nil])
        // The LOM does not answer while it sends.
        l.silentWhileMailing = 5
        XCTAssertEqual(try k.testMail(c, s), [nil])
        l.silentWhileMailing = 0
        XCTAssertThrowsError(try k.testMail(Credentials(host: c.host, user: c.user, password: "wrong pass"), s)) { XCTAssertEqual($0 as? LOMError, .authentication) }
        // ipmitool repeated the request.
        l.repeatsAlert = true
        XCTAssertEqual(try k.testMail(c, s), [nil])
        l.repeatsAlert = false
        XCTAssertEqual(try k.readMail(c).mail, mail())
        // Last, because it never answers again.
        l.silentWhileMailing = 1000
        XCTAssertTrue(try XCTUnwrap(k.testMail(c, s)[0]).contains("has not answered"))
    }
    /// Some LOMs refuse an alert policy with 0xCC, others take all of them.
    func testMailWithShortPolicyTable() throws {
        for (size, entries) in [(8, [2, 4, 6, 8]), (4, [2, 4, 3, 1]), (2, [2, 1])] as [(Int, [UInt8])] {
            let (l, k, c) = lab()
            l.policyCount = size
            var s = try k.readMail(c)
            XCTAssertEqual(s.policyEntries, entries); XCTAssertEqual(s.limit, entries.count)
            let to = (1...entries.count).map { "r\($0)@example.com" }
            s = try k.change(c, s, mail: mail(to), name: "x")
            XCTAssertEqual(s.mail, mail(to))
            for (i, n) in entries.enumerated() { XCTAssertEqual(l.policies[n], [0x18, 0x20 | UInt8(i + 1), 0]) }
            s = try k.change(c, s, mail: mail(["one@example.com"]), name: "x")
            XCTAssertEqual(l.policies.filter { $0.value[0] != 0 }.map(\.key), [2])
        }
        // A LOM that hides the size: superfluous entries are refused and that does not matter.
        let (l, k, c) = lab()
        var s = try k.readMail(c)
        l.policyCount = 8; s.policyCount = nil
        XCTAssertEqual(try k.change(c, s, mail: mail(), name: "x").mail, mail())
        // A refused entry for a recipient does.
        l.policyCount = 1
        XCTAssertThrowsError(try k.change(c, s, mail: mail(), name: "x")) { XCTAssertTrue("\($0)".contains("alert policy 2"), "\($0)") }
    }
    /// LOMs without a ready-made filter for power supplies get the original's own one in a free place.
    func testMailPowerSupplyFilter() throws {
        let (l, k, c) = lab()
        l.filters.removeAll { $0[6] == 8 }
        let s = try k.change(c, try k.readMail(c), mail: mail(), name: "x")
        XCTAssertEqual(Array(l.filters.last!.prefix(11)), [0xC0, 1, 1, 0, 0xFF, 0xFF, 8, 0xFF, 0x6F, 0x7E, 0])
        var m = s.mail; m.devices = [.blowers]
        XCTAssertEqual(try k.change(c, s, mail: m, name: "x").mail.devices, [.blowers])
        XCTAssertEqual(l.filters.last?[0], 0x40)
    }
    func testMailProblems() throws {
        let (l, k, c) = lab(), s = try k.readMail(c)
        func bad(_ f: (inout LOMMail) -> Void, line: UInt = #line) { var m = mail(); f(&m); XCTAssertNotNil(m.problem(limit: 4), line: line); XCTAssertThrowsError(try k.change(c, s, mail: m, name: "x", resolve: { _ in nil }), line: line) }
        bad { $0.from = "" }; bad { $0.recipients = [] }; bad { $0.smtpServer = "" }; bad { $0.devices = [] }
        bad { $0.smtpServer = "mail.example.com:25" }; bad { $0.subject = "Сервер" }; bad { $0.subject = String(repeating: "x", count: 65) }
        bad { $0.recipients = (1...5).map { "a\($0)@example.com" } }; bad { $0.recipients = ["a@b\r\nX"] }
        for a in ["", "a", "a@", "@b", "a b@c", "a@b>", "a@b@c"] { XCTAssertFalse(LOMMail.isValidAddress(a), a) }
        // An unknown mail server must not become the address 0.0.0.0.
        var m = mail(); m.smtpServer = "nowhere.example"
        XCTAssertThrowsError(try k.change(c, s, mail: m, name: "x", resolve: { _ in nil }))
        XCTAssertTrue(l.mail.isEmpty)
        l.refuse = [0x04, 0x12, 9]
        XCTAssertThrowsError(try k.change(c, s, mail: mail(), name: "x"))
        XCTAssertFalse(l.mailLocked)
    }
    /// Settings of version 0.1, which sent mail itself.
    func testOldNotificationSettingsLoad() throws {
        let j = #"[{"address":"10.0.0.1","frequency":60,"group":"","id":"6F9619FF-8B86-D011-B42D-00C04FC964FF","savePassword":true,"user":"a","notifications":{"devices":["Power"],"onThisMac":true,"byEmail":true,"from":"a@b.c","subject":"s","message":"","smtpServer":"m","smtpUser":"","recipients":[{"address":"x@y.z","isPager":true}],"priority":0,"security":0}}]"#
        let n = try XCTUnwrap(try JSONDecoder().decode([ServerConfig].self, from: Data(j.utf8))[0].notifications)
        XCTAssertTrue(n.isActive); XCTAssertEqual(n.recipients.map(\.address), ["x@y.z"])
        XCTAssertEqual(try JSONDecoder().decode(NotificationSettings.self, from: Data("{}".utf8)), NotificationSettings())
    }

    // MARK: Search

    func testAddressRanges() throws {
        func r(_ s: String) throws -> [String] { try AddressRange.parse(s).map { "\(AddressRange.dotted($0.first))-\(AddressRange.dotted($0.last))" } }
        XCTAssertEqual(try r("192.168.10.0/24"), ["192.168.10.1-192.168.10.254"])
        XCTAssertEqual(try r("192.168.10.77/255.255.254.0"), ["192.168.10.1-192.168.11.254"])
        XCTAssertEqual(try r("192.168.10.30-60, 10.0.0.5"), ["192.168.10.30-192.168.10.60", "10.0.0.5-10.0.0.5"])
        XCTAssertEqual(try r("10.0.0.250-10.0.1.5"), ["10.0.0.250-10.0.1.5"])
        XCTAssertEqual(try r("10.0.0.4/31"), ["10.0.0.4-10.0.0.5"])
        for b in ["", "10.0.0.0/0", "10.0.0.0/33", "10.0.0.0/8", "10.0.0.9-3", "10.0.0", "abc", "10.0.0.0/255.0.255.0", "10.0.0.1/"] { XCTAssertThrowsError(try AddressRange.parse(b), b) }
    }
    func testScannerFindsAnswers() throws {
        XCTAssertEqual(LOMScanner.question.map { String(format: "%02x", $0) }.joined(), "0600ff07000000000000000000092018c88100388e04b5")
        // Reply of the LOM at .33, as it was received.
        let answer: [UInt8] = [6, 0, 0xFF, 7, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0x10, 0x81, 0x1C, 0x63, 0x20, 0, 0x38, 0, 2, 0x80, 4, 3, 0, 0, 0, 0, 0x1F]
        XCTAssertTrue(LOMScanner.isAnswer(answer)); XCTAssertFalse(LOMScanner.isAnswer(LOMScanner.question)); XCTAssertFalse(LOMScanner.isAnswer(Array(answer.prefix(12))))
        let s = socket(AF_INET, SOCK_DGRAM, 0)
        defer { close(s) }
        var a = sockaddr_in(); a.sin_family = sa_family_t(AF_INET); a.sin_addr.s_addr = inet_addr("127.0.0.1")
        var n = socklen_t(MemoryLayout<sockaddr_in>.size)
        let ok = withUnsafeMutablePointer(to: &a) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(s, $0, n) == 0 && getsockname(s, $0, &n) == 0 } }
        guard ok else { throw XCTSkip("no loopback socket") }
        Thread.detachNewThread {
            var b = [UInt8](repeating: 0, count: 100), f = sockaddr_in(), k = socklen_t(MemoryLayout<sockaddr_in>.size)
            withUnsafeMutablePointer(to: &f) { p in p.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                guard recvfrom(s, &b, 100, 0, $0, &k) == LOMScanner.question.count else { return }
                _ = sendto(s, answer, answer.count, 0, $0, k)
            } }
        }
        var found: [String] = [], last = 0.0
        try LOMScanner().scan(AddressRange.parse("127.0.0.1"), port: UInt16(bigEndian: a.sin_port), wait: 0.3, found: { found.append($0.description) }, progress: { last = $0 })
        XCTAssertEqual(found, ["127.0.0.1"]); XCTAssertEqual(last, 1)
    }

    // MARK: Data of the server's operating system

    private final class Sim: LOMBackend {
        let lom = SimulatedLOM(address: "10.0.0.5", user: "admin", password: "password1")
        var onRequest: (() -> Void)?
        func exchange(_ c: Credentials, _ q: [[UInt8]], _ l: String) throws -> [RawReply] { try lom.exchange(c, q, l) }
        func askServer(_ c: Credentials, _ request: [UInt8]) throws -> Bool { onRequest?(); return onRequest != nil }
        func poll(_ c: Credentials) throws -> Snapshot { Snapshot() }
        func events(_ c: Credentials) throws -> [SELEvent] { [] }
        func clearEvents(_ c: Credentials) throws {}
        func setClock(_ c: Credentials) throws {}
        func setServiceLED(_ on: Bool, _ c: Credentials) throws {}
        func power(_ op: PowerOperation, boot: BootOption, _ c: Credentials) throws {}
    }
    func testECCReset() throws {
        let b = Sim(), c = lab().2
        func slot(_ n: UInt32?) -> MemorySlot { MemorySlot(name: nil, speed: nil, type: nil, sizeMB: 1024, configuration: 2, state: .normal, eccErrors: 2, set: 5, eccCount: n) }
        try b.resetECC(c, slot(0x109))
        XCTAssertEqual(b.lom.info[[0xC9, 5]], [0, 0, 0, 0, 0, 0, 0, 0, 0x09, 0x01, 0, 0x80, 1])
        XCTAssertThrowsError(try b.resetECC(c, slot(nil)))
    }
    func testProfilerReport() throws {
        let b = Sim(), c = lab().2
        XCTAssertThrowsError(try b.profilerReport(c, wait: { _ in }))
        // Longer than 256 blocks, so it continues in the next set.
        let text = (0..<1200).map { "Zeile \($0)" }.joined(separator: "\n")
        XCTAssertGreaterThan(text.utf8.count, 256 * 32)
        b.onRequest = { b.lom.info[[0xC8, 0]] = Array(text.utf8) }
        var r = try b.profilerReport(c, wait: { _ in })
        XCTAssertEqual(r.text, text); XCTAssertTrue(r.isNew)
        b.onRequest = {}
        r = try b.profilerReport(c, wait: { _ in })
        XCTAssertEqual(r.text, text); XCTAssertFalse(r.isNew)
    }
    func testUPS() {
        func le(_ v: UInt32) -> [UInt8] { (0..<4).map { UInt8(truncatingIfNeeded: v >> (8 * $0)) } }
        var d = [1, 0, 0xA000_0000, 42, 0, 87, 2300, 26400].flatMap(le)
        d += [UInt8](repeating: 0, count: 0x3C - d.count) + [1]
        for t in ["Smart-UPS", "USB", ""] { d += [UInt8(t.utf8.count + 2)] + Array(t.utf8) + [0, 0x77] }
        var c = AppleInfoCollector()
        c.absorb([(AppleKey(.powerSource), 0, [0x11, UInt8(d.count), 0] + d)])
        var s = Snapshot(); c.apply(to: &s, productID: 4)
        let u = s.ups.first
        XCTAssertEqual([u?.name, u?.connection, u?.firmware], ["Smart-UPS", "USB", nil])
        XCTAssertEqual([u?.minutesToEmpty, u?.minutesToFull, u?.capacity, u?.milliamps, u?.millivolts], [42, nil, 87, 2300, 26400])
        XCTAssertEqual(u?.inUse, true); XCTAssertEqual(s.states(.power), [.warning])
    }
}
