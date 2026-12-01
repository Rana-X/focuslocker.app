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
            nonces: CountingNonces()
        )
    }

    /// Taps Disable 1000 times at a legal pace through the service.
    private func tapThousandTimes(_ service: EnforcerService) {
        var nonce = service.startTapChallenge()
        for _ in 0..<1000 {
            clock.advance(0.3)
            service.tap(nonce: nonce)
            nonce = service.status().tap?.nonce ?? ""
        }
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

    func testRemovingIsLocked() throws {
        let service = makeService()
        XCTAssertThrowsError(try service.removeDomain("youtube.com")) { error in
            XCTAssertEqual(error as? EnforcerError, .locked)
        }
        XCTAssertTrue(service.state.domains.contains("youtube.com"))
    }

    func testThousandTapsAllowOneRemoval() throws {
        let service = makeService()
        tapThousandTimes(service)
        let status = service.status()
        XCTAssertTrue(status.lockedActionsAllowed)
        XCTAssertNotNil(status.tap?.windowClosesAt)

        try service.removeDomain("youtube.com")
        XCTAssertFalse(service.state.domains.contains("youtube.com"))
        XCTAssertThrowsError(try service.removeDomain("ytimg.com"), "window closes after one action") { error in
            XCTAssertEqual(error as? EnforcerError, .locked)
        }
        XCTAssertFalse(service.status().lockedActionsAllowed)
    }

    func testTapWindowExpiresAfterTwoMinutes() throws {
        let service = makeService()
        tapThousandTimes(service)
        clock.advance(121)
        XCTAssertFalse(service.status().lockedActionsAllowed)
        XCTAssertThrowsError(try service.pause(minutes: 15))
    }

    func testNotBlockedDoesNotUseUpWindow() throws {
        let service = makeService()
        tapThousandTimes(service)
        XCTAssertThrowsError(try service.removeDomain("example.org"))
        XCTAssertThrowsError(try service.pause(minutes: 999))
        try service.removeDomain("youtube.com")
    }

    func testLockNowClosesTapWindow() throws {
        let service = makeService()
        tapThousandTimes(service)
        try service.cancelUnlock()
        XCTAssertThrowsError(try service.removeDomain("youtube.com"))
    }

    func testTapProgressIsNotPersisted() throws {
        let service = makeService()
        tapThousandTimes(service)
        let restarted = makeService()
        XCTAssertFalse(restarted.status().lockedActionsAllowed, "daemon restart closes the window")
        XCTAssertThrowsError(try restarted.removeDomain("youtube.com"))
    }

    func testOldStateWithPasscodeHashMigrates() throws {
        // Version 1 state written by the friend-passcode daemon.
        let legacy = """
        {
          "domains" : ["youtube.com", "reddit.com"],
          "failedPasscodeAttempts" : 2,
          "passcode" : { "hash" : "AAAA", "iterations" : 310000, "salt" : "BBBB" },
          "passcodeLockedUntil" : "2027-01-01T00:00:00Z",
          "unlockRequest" : {
            "bootSessionID" : "boot-1",
            "requestedAt" : "2027-01-01T00:00:00Z",
            "requestedContinuousSeconds" : 5
          },
          "version" : 1
        }
        """
        try FileManager.default.createDirectory(at: paths.stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(legacy.utf8).write(to: paths.stateURL)

        let service = makeService()
        XCTAssertEqual(service.state.domains, ["youtube.com", "reddit.com"], "custom list kept, not reset to defaults")
        XCTAssertNotNil(service.state.unlockRequest, "24h timer kept")
        XCTAssertEqual(service.state.version, EnforcerState.currentVersion)

        let saved = try String(contentsOf: paths.stateURL, encoding: .utf8)
        XCTAssertFalse(saved.contains("passcode"), "old hash dropped on save")
        XCTAssertThrowsError(try service.removeDomain("reddit.com"))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: paths.stateURL.deletingLastPathComponent().path)
            .allSatisfy { !$0.contains("corrupt") }, "not treated as corrupt")
    }

    func testCooldownUnlocksAfter24HoursAndCanBeCancelled() throws {
        let service = makeService()
        try service.requestUnlock()
        clock.advance(23 * 3600)
        XCTAssertThrowsError(try service.removeDomain("youtube.com"))

        try service.cancelUnlock()
        clock.advance(2 * 3600)
        XCTAssertThrowsError(try service.removeDomain("youtube.com"), "cancel resets the timer")

        try service.requestUnlock()
        clock.advance(24 * 3600)
        try service.removeDomain("youtube.com")
        XCTAssertFalse(service.state.domains.contains("youtube.com"))
        try service.removeDomain("ytimg.com") // 24h window allows more than one action
        _ = try service.addDomains(["ytimg.com"])

        clock.advance(2 * 3600) // window closed
        XCTAssertThrowsError(try service.removeDomain("ytimg.com"))
        XCTAssertNil(service.state.unlockRequest, "expired request is cleared")
    }

    func testStateSurvivesRestart() throws {
        let service = makeService()
        try service.requestUnlock()
        _ = try service.addDomains(["reddit.com"])

        let restarted = makeService()
        XCTAssertTrue(restarted.state.domains.contains("reddit.com"))
        XCTAssertNotNil(restarted.state.unlockRequest)
        XCTAssertThrowsError(try restarted.removeDomain("reddit.com"))
        clock.advance(24 * 3600)
        try restarted.removeDomain("reddit.com")
    }

    func testCorruptStateFailsClosedToDefaults() throws {
        try FileManager.default.createDirectory(at: paths.stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("garbage".utf8).write(to: paths.stateURL)
        let service = makeService()
        XCTAssertEqual(service.state.domains, DefaultBlocklist.domains)
    }

    func testPauseNeedsUnlockAndExpires() throws {
        let service = makeService()
        XCTAssertThrowsError(try service.pause(minutes: 15))
        tapThousandTimes(service)
        XCTAssertThrowsError(try service.pause(minutes: 999))
        try service.pause(minutes: 15)
        XCTAssertFalse(service.enforcementActive)
        clock.advance(15 * 60 + 1)
        service.refresh()
        XCTAssertTrue(service.enforcementActive)
        XCTAssertNil(service.state.pausedUntil)
    }

    func testUninstallNeedsTapsOrCooldown() throws {
        let service = makeService()
        XCTAssertThrowsError(try service.authorizeUninstall())
        XCTAssertTrue(service.enforcementActive)

        tapThousandTimes(service)
        try service.authorizeUninstall()
        XCTAssertFalse(service.enforcementActive)
        XCTAssertTrue(service.uninstallInProgress)
        clock.advance(EnforcerService.uninstallGrace + 1)
        service.refresh()
        XCTAssertTrue(service.enforcementActive, "unfinished uninstall turns blocking back on")
        XCTAssertThrowsError(try service.authorizeUninstall(), "tap window was used up")

        try service.requestUnlock()
        clock.advance(24 * 3600 + 1)
        try service.authorizeUninstall()
        XCTAssertTrue(service.uninstallInProgress)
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
