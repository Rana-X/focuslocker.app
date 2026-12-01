import BlockerCore
import XCTest

final class RecordingRunner: CommandRunning, @unchecked Sendable {
    var commands: [[String]] = []
    func run(_ path: String, _ arguments: [String]) { commands.append([path] + arguments) }
}

/// Everything here runs in a temp folder. The real /etc/hosts and /Library are never touched.
class TempDirTestCase: XCTestCase {
    var root: URL!
    var paths: EnforcementPaths!

    override func setUpWithError() throws {
        root = FileManager.default.temporaryDirectory.appendingPathComponent("focuslocker-tests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        paths = EnforcementPaths(
            hostsURL: root.appendingPathComponent("etc/hosts"),
            managedPreferencesURL: root.appendingPathComponent("Managed Preferences", isDirectory: true),
            firefoxAppURL: root.appendingPathComponent("Applications/Firefox.app", isDirectory: true),
            stateURL: root.appendingPathComponent("Support/state.json")
        )
        XCTAssertFalse(paths.hostsURL.path.hasPrefix("/etc"))
        XCTAssertFalse(paths.managedPreferencesURL.path.hasPrefix("/Library"))
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: root)
    }
}

final class EnforcerServiceTests: TempDirTestCase {
    private var clock: FakeClock!

    private func makeService() -> EnforcerService {
        EnforcerService(
            store: EnforcerStateStore(url: paths.stateURL),
            clock: clock,
            hasher: PasscodeHasher(iterations: 1_000)
        )
    }

    override func setUpWithError() throws {
        try super.setUpWithError()
        clock = FakeClock()
    }

    func testFreshInstallUsesDefaultList() {
        let service = makeService()
        XCTAssertEqual(service.state.domains, DefaultBlocklist.domains)
        XCTAssertTrue(service.enforcementActive)
        XCTAssertTrue(FileManager.default.fileExists(atPath: paths.stateURL.path))
    }

    func testAddingIsFreeAndNormalized() throws {
        let service = makeService()
        let added = try service.addDomains(["https://www.Reddit.com/r/all", "youtube.com"])
        XCTAssertEqual(added, ["reddit.com"])
        XCTAssertTrue(service.state.domains.contains("reddit.com"))
        XCTAssertThrowsError(try service.addDomains(["not a site"]))
    }

    func testRemovingIsLockedWithoutPasscodeOrCooldown() throws {
        let service = makeService()
        XCTAssertThrowsError(try service.removeDomain("youtube.com", passcode: nil)) { error in
            XCTAssertEqual(error as? EnforcerError, .locked)
        }
        XCTAssertThrowsError(try service.removeDomain("youtube.com", passcode: "anything")) { error in
            XCTAssertEqual(error as? EnforcerError, .noPasscodeSet)
        }
        XCTAssertTrue(service.state.domains.contains("youtube.com"))
    }

    func testFriendPasscodeUnlocksRemoval() throws {
        let service = makeService()
        try service.setPasscode("friend-1234", currentPasscode: nil)
        XCTAssertThrowsError(try service.removeDomain("youtube.com", passcode: "wrong"))
        try service.removeDomain("youtube.com", passcode: "friend-1234")
        XCTAssertFalse(service.state.domains.contains("youtube.com"))
    }

    func testChangingPasscodeNeedsOldOne() throws {
        let service = makeService()
        try service.setPasscode("friend-1234", currentPasscode: nil)
        XCTAssertThrowsError(try service.setPasscode("mine-0000", currentPasscode: nil))
        XCTAssertThrowsError(try service.setPasscode("mine-0000", currentPasscode: "guess"))
        try service.setPasscode("friend-5678", currentPasscode: "friend-1234")
        try service.removeDomain("ytimg.com", passcode: "friend-5678")
    }

    func testCooldownUnlocksAfter24HoursAndCanBeCancelled() throws {
        let service = makeService()
        try service.requestUnlock()
        clock.advance(23 * 3600)
        XCTAssertThrowsError(try service.removeDomain("youtube.com", passcode: nil))

        try service.cancelUnlock()
        clock.advance(2 * 3600)
        XCTAssertThrowsError(try service.removeDomain("youtube.com", passcode: nil), "cancel resets the timer")

        try service.requestUnlock()
        clock.advance(24 * 3600)
        try service.removeDomain("youtube.com", passcode: nil)
        XCTAssertFalse(service.state.domains.contains("youtube.com"))

        clock.advance(2 * 3600) // window closed
        XCTAssertThrowsError(try service.removeDomain("ytimg.com", passcode: nil))
        XCTAssertNil(service.state.unlockRequest, "expired request is cleared")
    }

    func testStateSurvivesRestart() throws {
        let service = makeService()
        try service.setPasscode("friend-1234", currentPasscode: nil)
        try service.requestUnlock()
        _ = try service.addDomains(["reddit.com"])

        let restarted = makeService()
        XCTAssertTrue(restarted.state.domains.contains("reddit.com"))
        XCTAssertNotNil(restarted.state.unlockRequest)
        XCTAssertThrowsError(try restarted.removeDomain("reddit.com", passcode: "nope"))
        try restarted.removeDomain("reddit.com", passcode: "friend-1234")
    }

    func testCorruptStateFailsClosedToDefaults() throws {
        try FileManager.default.createDirectory(at: paths.stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("garbage".utf8).write(to: paths.stateURL)
        let service = makeService()
        XCTAssertEqual(service.state.domains, DefaultBlocklist.domains)
    }

    func testTooManyWrongPasscodesLocksOut() throws {
        let service = makeService()
        try service.setPasscode("friend-1234", currentPasscode: nil)
        for _ in 0..<(EnforcerService.maximumPasscodeAttempts - 1) {
            XCTAssertThrowsError(try service.removeDomain("youtube.com", passcode: "bad"))
        }
        XCTAssertThrowsError(try service.removeDomain("youtube.com", passcode: "bad")) { error in
            guard case .tooManyAttempts = error as? EnforcerError else { return XCTFail("expected lockout, got \(error)") }
        }
        // Even the right passcode is refused during lockout.
        XCTAssertThrowsError(try service.removeDomain("youtube.com", passcode: "friend-1234"))
        clock.advance(EnforcerService.passcodeLockout + 1)
        try service.removeDomain("youtube.com", passcode: "friend-1234")
    }

    func testPauseNeedsPasscodeAndExpires() throws {
        let service = makeService()
        XCTAssertThrowsError(try service.pause(minutes: 15, passcode: nil))
        try service.setPasscode("friend-1234", currentPasscode: nil)
        XCTAssertThrowsError(try service.pause(minutes: 999, passcode: "friend-1234"))
        try service.pause(minutes: 15, passcode: "friend-1234")
        XCTAssertFalse(service.enforcementActive)
        clock.advance(15 * 60 + 1)
        service.refresh()
        XCTAssertTrue(service.enforcementActive)
        XCTAssertNil(service.state.pausedUntil)
    }

    func testUninstallNeedsPasscodeOrCooldown() throws {
        let service = makeService()
        XCTAssertThrowsError(try service.authorizeUninstall(passcode: nil))
        XCTAssertTrue(service.enforcementActive)
        try service.requestUnlock()
        clock.advance(24 * 3600 + 1)
        try service.authorizeUninstall(passcode: nil)
        XCTAssertFalse(service.enforcementActive)
        XCTAssertTrue(service.uninstallInProgress)
        clock.advance(EnforcerService.uninstallGrace + 1)
        service.refresh()
        XCTAssertTrue(service.enforcementActive, "unfinished uninstall turns blocking back on")
    }
}

final class EnforcementEngineTests: TempDirTestCase {
    func testApplyWritesHostsAndPoliciesThenIsIdempotent() throws {
        try FileManager.default.createDirectory(at: paths.hostsURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        let original = "127.0.0.1 localhost\n"
        try original.write(to: paths.hostsURL, atomically: true, encoding: .utf8)

        let runner = RecordingRunner()
        let engine = EnforcementEngine(paths: paths, runner: runner)
        let report = engine.apply(domains: ["youtube.com", "googlevideo.com"])
        XCTAssertTrue(report.hostsChanged)
        XCTAssertTrue(report.errors.isEmpty, "\(report.errors)")
        XCTAssertEqual(runner.commands.count, 2, "DNS flushed once after a change")

        let hosts = try String(contentsOf: paths.hostsURL, encoding: .utf8)
        XCTAssertTrue(hosts.hasPrefix(original))
        XCTAssertTrue(hosts.contains("0.0.0.0 www.youtube.com"))

        let chromeURL = paths.managedPreferencesURL.appendingPathComponent("com.google.Chrome.plist")
        let chrome = try XCTUnwrap(NSDictionary(contentsOf: chromeURL) as? [String: Any])
        XCTAssertEqual(chrome["URLBlocklist"] as? [String], ["youtube.com", "googlevideo.com"])
        XCTAssertEqual(chrome["DnsOverHttpsMode"] as? String, "off")
        XCTAssertEqual(chrome["BuiltInDnsClientEnabled"] as? Bool, false)
        for bundleID in ["com.brave.Browser", "com.microsoft.Edge"] {
            XCTAssertTrue(FileManager.default.fileExists(atPath: paths.managedPreferencesURL.appendingPathComponent("\(bundleID).plist").path))
        }
        let attributes = try FileManager.default.attributesOfItem(atPath: chromeURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o644)

        // Firefox not installed -> no policies.json.
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.firefoxPoliciesURL.path))

        let second = engine.apply(domains: ["youtube.com", "googlevideo.com"])
        XCTAssertFalse(second.changedAnything)
        XCTAssertEqual(runner.commands.count, 2, "no flush when nothing changed")
    }

    func testRestoresTamperedFiles() throws {
        let engine = EnforcementEngine(paths: paths, runner: RecordingRunner())
        engine.apply(domains: ["youtube.com"])

        // Tamper: strip the hosts block and delete Chrome policy.
        let hosts = try String(contentsOf: paths.hostsURL, encoding: .utf8)
        try HostsSection.removingSection(from: hosts).write(to: paths.hostsURL, atomically: true, encoding: .utf8)
        try FileManager.default.removeItem(at: paths.managedPreferencesURL.appendingPathComponent("com.google.Chrome.plist"))

        let report = engine.apply(domains: ["youtube.com"])
        XCTAssertTrue(report.hostsChanged)
        XCTAssertTrue(report.changedPolicyFiles.contains { $0.hasSuffix("com.google.Chrome.plist") })
        XCTAssertTrue(engine.hostsIsCurrent(domains: ["youtube.com"]))
    }

    func testKeepsOtherPolicyKeysAndTeardownRemovesOnlyOurs() throws {
        try FileManager.default.createDirectory(at: paths.managedPreferencesURL, withIntermediateDirectories: true)
        let chromeURL = paths.managedPreferencesURL.appendingPathComponent("com.google.Chrome.plist")
        NSDictionary(dictionary: ["HomepageLocation": "https://example.com"]).write(to: chromeURL, atomically: true)

        let engine = EnforcementEngine(paths: paths, runner: RecordingRunner())
        engine.apply(domains: ["youtube.com"])
        let merged = try XCTUnwrap(NSDictionary(contentsOf: chromeURL) as? [String: Any])
        XCTAssertEqual(merged["HomepageLocation"] as? String, "https://example.com")
        XCTAssertNotNil(merged["URLBlocklist"])

        engine.teardown()
        let stripped = try XCTUnwrap(NSDictionary(contentsOf: chromeURL) as? [String: Any])
        XCTAssertEqual(stripped as NSDictionary, ["HomepageLocation": "https://example.com"] as NSDictionary)
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.managedPreferencesURL.appendingPathComponent("com.brave.Browser.plist").path))
        XCTAssertFalse((try String(contentsOf: paths.hostsURL, encoding: .utf8)).contains("focuslocker"))
    }

    func testFirefoxPolicyWhenInstalled() throws {
        try FileManager.default.createDirectory(at: paths.firefoxAppURL, withIntermediateDirectories: true)
        let engine = EnforcementEngine(paths: paths, runner: RecordingRunner())
        engine.apply(domains: ["youtube.com"])

        let data = try Data(contentsOf: paths.firefoxPoliciesURL)
        let json = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let policies = try XCTUnwrap(json["policies"] as? [String: Any])
        let filter = try XCTUnwrap(policies["WebsiteFilter"] as? [String: Any])
        XCTAssertEqual(filter["Block"] as? [String], ["*://youtube.com/*", "*://*.youtube.com/*"])
        XCTAssertNotNil(policies["DNSOverHTTPS"])

        engine.teardown()
        XCTAssertFalse(FileManager.default.fileExists(atPath: paths.firefoxPoliciesURL.path))
    }

    func testLaunchDaemonPlist() throws {
        let plist = LaunchDaemonPlist.dictionary()
        XCTAssertEqual(plist["Label"] as? String, "com.focuslocker.enforcer")
        XCTAssertEqual(plist["KeepAlive"] as? Bool, true)
        XCTAssertEqual((plist["MachServices"] as? [String: Bool])?[EnforcerConstants.machServiceName], true)
        XCTAssertNoThrow(try LaunchDaemonPlist.data())
    }

    func testCodeSigningRequirementString() {
        let requirement = CodeSigningInfo.requirement(teamID: "ABCDE12345", identifiers: ["com.focuslocker.app", "com.focuslocker.enforcer"])
        XCTAssertEqual(
            requirement,
            "anchor apple generic and certificate leaf[subject.OU] = \"ABCDE12345\" and (identifier \"com.focuslocker.app\" or identifier \"com.focuslocker.enforcer\")"
        )
    }
}
