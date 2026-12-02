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

    /// scripts/uninstall.sh greps `--status` JSON for "windowClosesAt": it must appear only while the tap window is open.
    func testStatusJSONHasWindowKeyOnlyWhileTapWindowOpen() throws {
        let service = makeService()
        func json() throws -> String { String(decoding: try JSONCoding.encoder.encode(service.status()), as: UTF8.self) }
        XCTAssertFalse(try json().contains("\"windowClosesAt\""))
        tapThousandTimes(service)
        XCTAssertTrue(try json().contains("\"windowClosesAt\""))
        try service.authorizeUninstall()
        XCTAssertFalse(try json().contains("\"windowClosesAt\""), "used up")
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
        service.lockNow()
        XCTAssertFalse(service.status().lockedActionsAllowed)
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
        XCTAssertEqual(service.state.version, EnforcerState.currentVersion)

        let saved = try String(contentsOf: paths.stateURL, encoding: .utf8)
        XCTAssertFalse(saved.contains("passcode"), "old hash dropped on save")
        XCTAssertFalse(saved.contains("unlockRequest"), "old 24h timer dropped on save")
        XCTAssertThrowsError(try service.removeDomain("reddit.com"))
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: paths.stateURL.deletingLastPathComponent().path)
            .allSatisfy { !$0.contains("corrupt") }, "not treated as corrupt")
    }

    /// Daemon 3.1.0 state with a finished 24h timer (its 1-hour window would be open right now).
    /// 3.2.0 must load it safely, keep the list and pause, and ignore the timer: still locked.
    func testOldSavedCooldownIsIgnored() throws {
        let legacy = """
        {
          "domains" : ["youtube.com", "reddit.com"],
          "pausedUntil" : "2027-01-15T08:30:00Z",
          "unlockRequest" : {
            "bootSessionID" : "boot-0",
            "requestedAt" : "2027-01-14T07:00:00Z",
            "requestedContinuousSeconds" : 5
          },
          "version" : 2
        }
        """
        try FileManager.default.createDirectory(at: paths.stateURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data(legacy.utf8).write(to: paths.stateURL)

        let service = makeService()
        XCTAssertEqual(service.state.domains, ["youtube.com", "reddit.com"], "list kept, not reset to defaults")
        XCTAssertNotNil(service.state.pausedUntil, "running pause kept")
        XCTAssertEqual(service.state.version, EnforcerState.currentVersion)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: paths.stateURL.deletingLastPathComponent().path)
            .allSatisfy { !$0.contains("corrupt") }, "not treated as corrupt")

        let status = service.status()
        XCTAssertFalse(status.lockedActionsAllowed, "old timer does not unlock")
        XCTAssertThrowsError(try service.removeDomain("reddit.com")) { XCTAssertEqual($0 as? EnforcerError, .locked) }
        XCTAssertThrowsError(try service.pause(minutes: 15)) { XCTAssertEqual($0 as? EnforcerError, .locked) }
        XCTAssertThrowsError(try service.authorizeUninstall()) { XCTAssertEqual($0 as? EnforcerError, .locked) }

        clock.advance(3 * 24 * 3600) // waiting longer changes nothing
        XCTAssertThrowsError(try service.removeDomain("reddit.com"))

        _ = try service.addDomains(["x.com"]) // any save rewrites the file
        let saved = try String(contentsOf: paths.stateURL, encoding: .utf8)
        XCTAssertFalse(saved.contains("unlockRequest"), "old timer dropped on save")
        XCTAssertTrue(saved.contains("\"version\" : \(EnforcerState.currentVersion)"))

        let encoded = try JSONCoding.encoder.encode(status)
        let json = try XCTUnwrap(String(data: encoded, encoding: .utf8))
        XCTAssertFalse(json.contains("unlockState"), "status no longer reports a timer")

        tapThousandTimes(service)
        try service.removeDomain("reddit.com")
        XCTAssertFalse(service.state.domains.contains("reddit.com"), "taps still work")
    }

    /// A status JSON from a 3.1.0 daemon (with the old timer keys) still decodes in the new app.
    func testOldDaemonStatusStillDecodes() throws {
        let old = """
        {
          "coveredBrowsers" : [], "daemonVersion" : "3.1.0", "domains" : ["youtube.com"],
          "lastErrors" : [], "protectionActive" : true,
          "tap" : { "count" : 0, "required" : 1000 },
          "unlockClosesAt" : "2027-01-15T09:00:00Z", "unlockState" : "open"
        }
        """
        let status = try JSONCoding.decoder.decode(EnforcerStatus.self, from: Data(old.utf8))
        XCTAssertFalse(status.lockedActionsAllowed, "only the tap window counts")
        XCTAssertTrue(EnforcerService.isVersion(status.daemonVersion, olderThan: EnforcerService.version))
    }

    func testVersionCompare() {
        XCTAssertEqual(EnforcerService.version, "3.2.0")
        XCTAssertTrue(EnforcerService.isVersion("3.1.0", olderThan: "3.2.0"))
        XCTAssertTrue(EnforcerService.isVersion("3.1.9", olderThan: "3.2"))
        XCTAssertTrue(EnforcerService.isVersion("junk", olderThan: "3.2.0"))
        XCTAssertFalse(EnforcerService.isVersion("3.2.0", olderThan: "3.2.0"))
        XCTAssertFalse(EnforcerService.isVersion("3.2", olderThan: "3.2.0"))
        XCTAssertFalse(EnforcerService.isVersion("3.10.0", olderThan: "3.2.0"))
        XCTAssertFalse(EnforcerService.isVersion("4.0.0", olderThan: "3.2.0"))
    }

    func testStateSurvivesRestart() throws {
        let service = makeService()
        _ = try service.addDomains(["reddit.com"])

        let restarted = makeService()
        XCTAssertTrue(restarted.state.domains.contains("reddit.com"))
        XCTAssertThrowsError(try restarted.removeDomain("reddit.com"))
        clock.advance(25 * 3600)
        XCTAssertThrowsError(try restarted.removeDomain("reddit.com"), "time alone never unlocks")
        tapThousandTimes(restarted)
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

    func testUninstallNeedsTaps() throws {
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

        clock.advance(24 * 3600 + 1)
        XCTAssertThrowsError(try service.authorizeUninstall(), "waiting a day does not unlock") {
            XCTAssertEqual($0 as? EnforcerError, .locked)
        }

        tapThousandTimes(service)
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
