@testable import BlockerCore
import XCTest

/// Deterministic bytes: cycles through `values`.
final class ScriptedRandom: SecretRandomSource, @unchecked Sendable {
    var values: [UInt8]
    private var index = 0
    var calls = 0

    init(_ values: [UInt8]) { self.values = values }

    func randomBytes(count: Int) throws -> [UInt8] {
        calls += 1
        return (0..<count).map { _ in
            defer { index += 1 }
            return values[index % values.count]
        }
    }
}

final class FailingRandom: SecretRandomSource {
    func randomBytes(count: Int) throws -> [UInt8] { throw VaultError.randomFailed }
}

final class TimeVaultTests: XCTestCase {
    private let day: TimeInterval = 24 * 3600
    private let window: TimeInterval = 10 * 60

    private func makeVault(clock: FakeClock = FakeClock(), random: SecretRandomSource = SystemSecretRandom()) -> TimeVault {
        TimeVault(clock: clock, random: random)
    }

    private func sealedCodeVault(_ clock: FakeClock) throws -> TimeVault {
        var vault = makeVault(clock: clock)
        try vault.createCode(.macScreenTime)
        try vault.seal(.macScreenTime)
        return vault
    }

    private let savedPassword = "K7MPQ2XR9TBW4HNC6VJD8FZA"

    /// A vault as an older version left it: a Mac admin password already saved.
    private func savedAdminVault(_ clock: FakeClock, sealed: Bool = true) -> TimeVault {
        var state = VaultState()
        state[.macAdmin] = VaultEntry(secret: savedPassword, createdAt: clock.now, sealedAt: sealed ? clock.now : nil)
        return TimeVault(state: state, clock: clock)
    }

    // MARK: Generation

    func testCodesAreFourDigits() throws {
        var vault = makeVault()
        try vault.createCode(.iphoneScreenTime)
        let code = try vault.setupSecret(.iphoneScreenTime).secret
        XCTAssertEqual(code.count, 4)
        XCTAssertTrue(code.allSatisfy(\.isNumber))
    }

    func testGeneratorRejectsBiasedBytes() throws {
        // 250...255 would bias digits; they must be skipped. 7 -> "7", 13 -> "3".
        let random = ScriptedRandom([255, 250, 7, 13, 252, 20, 31])
        XCTAssertEqual(try SecretGenerator.make(length: 4, alphabet: SecretGenerator.digits, random: random), "7301")
    }

    func testRandomFailureCreatesNothing() {
        var vault = makeVault(random: FailingRandom())
        XCTAssertThrowsError(try vault.createCode(.macScreenTime)) { XCTAssertEqual($0 as? VaultError, .randomFailed) }
        XCTAssertNil(vault.state[.macScreenTime])
    }

    // MARK: Saved Mac admin password

    func testAdminRowListedOnlyWhenSaved() {
        XCTAssertEqual(makeVault().status().listedEntries, [.macScreenTime, .iphoneScreenTime])
        XCTAssertEqual(savedAdminVault(FakeClock()).status().listedEntries, VaultEntryID.allCases)
        XCTAssertEqual(savedAdminVault(FakeClock(), sealed: false).status().listedEntries, VaultEntryID.allCases)
    }

    func testAdminCannotBeCreatedSetUpOrSealed() {
        var vault = makeVault()
        XCTAssertThrowsError(try vault.createCode(.macAdmin))
        XCTAssertThrowsError(try vault.seal(.macAdmin))
        XCTAssertNil(vault.state[.macAdmin])
    }

    func testSavedAdminIsNeverChangedAndShowsAfterWait() throws {
        // Unsealed = an older lock run stopped halfway. Must still come out.
        for sealed in [true, false] {
            let clock = FakeClock()
            var vault = savedAdminVault(clock, sealed: sealed)
            let saved = try XCTUnwrap(vault.state[.macAdmin])

            XCTAssertThrowsError(try vault.createCode(.macAdmin))
            XCTAssertThrowsError(try vault.seal(.macAdmin))
            XCTAssertThrowsError(try vault.setupSecret(.macAdmin))
            XCTAssertThrowsError(try vault.reveal(.macAdmin)) { XCTAssertEqual($0 as? VaultError, .notRequested) }

            try vault.requestReveal(.macAdmin)
            clock.advance(day - 1)
            XCTAssertThrowsError(try vault.reveal(.macAdmin))
            clock.advance(1)
            XCTAssertEqual(try vault.reveal(.macAdmin).secret, savedPassword)

            clock.advance(window)
            vault.refresh()
            try vault.requestReveal(.macAdmin)
            try vault.cancelReveal(.macAdmin)
            XCTAssertEqual(vault.state[.macAdmin], saved)
        }
    }

    // MARK: Screen Time setup

    func testUnsealedCodeIsViewableThenSealedForever() throws {
        var vault = makeVault()
        XCTAssertEqual(vault.entryStatus(.macScreenTime).phase, .notSetUp)
        try vault.createCode(.macScreenTime)
        XCTAssertEqual(vault.entryStatus(.macScreenTime).phase, .unsealed)
        XCTAssertNoThrow(try vault.setupSecret(.macScreenTime))

        try vault.seal(.macScreenTime)
        XCTAssertEqual(vault.entryStatus(.macScreenTime).phase, .sealed)
        XCTAssertThrowsError(try vault.setupSecret(.macScreenTime)) { XCTAssertEqual($0 as? VaultError, .alreadySealed) }
        XCTAssertThrowsError(try vault.createCode(.macScreenTime)) { XCTAssertEqual($0 as? VaultError, .alreadySealed) }
    }

    func testMakeNewCodeWhileUnsealed() throws {
        var vault = makeVault(random: ScriptedRandom([1, 2, 3, 4, 5, 6, 7, 8, 9]))
        try vault.createCode(.iphoneScreenTime)
        let first = try vault.setupSecret(.iphoneScreenTime).secret
        try vault.createCode(.iphoneScreenTime)
        XCTAssertNotEqual(first, try vault.setupSecret(.iphoneScreenTime).secret)
    }

    func testSetupSecretNeedsAnEntry() {
        XCTAssertThrowsError(try makeVault().setupSecret(.macScreenTime)) { XCTAssertEqual($0 as? VaultError, .notSetUp) }
    }

    // MARK: Timed reveal

    func testRevealRefusedWithoutRequest() throws {
        let vault = try sealedCodeVault(FakeClock())
        XCTAssertThrowsError(try vault.reveal(.macScreenTime)) { XCTAssertEqual($0 as? VaultError, .notRequested) }
    }

    func testRequestNeedsSealedEntry() throws {
        var vault = makeVault()
        XCTAssertThrowsError(try vault.requestReveal(.macScreenTime)) { XCTAssertEqual($0 as? VaultError, .notSetUp) }
        try vault.createCode(.macScreenTime)
        XCTAssertThrowsError(try vault.requestReveal(.macScreenTime)) { XCTAssertEqual($0 as? VaultError, .notSealed) }
    }

    func testRevealWaits24HoursThenShowsFor10Minutes() throws {
        let clock = FakeClock()
        var vault = try sealedCodeVault(clock)
        try vault.requestReveal(.macScreenTime)
        let status = vault.entryStatus(.macScreenTime)
        XCTAssertEqual(status.phase, .waiting)
        XCTAssertEqual(status.opensAt, clock.now.addingTimeInterval(day))

        clock.advance(day - 1)
        XCTAssertThrowsError(try vault.reveal(.macScreenTime)) {
            guard case let .tooEarly(remaining) = $0 as? VaultError else { return XCTFail("expected tooEarly") }
            XCTAssertEqual(remaining, 1, accuracy: 0.001)
        }

        clock.advance(1)
        let shown = try vault.reveal(.macScreenTime)
        XCTAssertEqual(shown.secret.count, 4)
        XCTAssertEqual(shown.visibleUntil, clock.now.addingTimeInterval(window))
        XCTAssertEqual(vault.entryStatus(.macScreenTime).phase, .visible)

        clock.advance(window - 1)
        XCTAssertNoThrow(try vault.reveal(.macScreenTime))

        clock.advance(1)
        XCTAssertThrowsError(try vault.reveal(.macScreenTime)) { XCTAssertEqual($0 as? VaultError, .notRequested) }
        XCTAssertEqual(vault.entryStatus(.macScreenTime).phase, .sealed)
    }

    func testHiddenAgainNeedsNewRequestAndFullWait() throws {
        let clock = FakeClock()
        var vault = try sealedCodeVault(clock)
        try vault.requestReveal(.macScreenTime)
        clock.advance(day + window + 5)
        XCTAssertTrue(vault.refresh())
        XCTAssertNil(vault.state[.macScreenTime]?.revealRequest)

        try vault.requestReveal(.macScreenTime)
        clock.advance(day - 60)
        XCTAssertThrowsError(try vault.reveal(.macScreenTime))
    }

    func testRepeatRequestDoesNotRestartTimer() throws {
        let clock = FakeClock()
        var vault = try sealedCodeVault(clock)
        try vault.requestReveal(.macScreenTime)
        clock.advance(3600)
        try vault.requestReveal(.macScreenTime)
        clock.advance(day - 3600)
        XCTAssertNoThrow(try vault.reveal(.macScreenTime))
    }

    func testCancelAnytime() throws {
        let clock = FakeClock()
        var vault = try sealedCodeVault(clock)
        try vault.requestReveal(.macScreenTime)
        clock.advance(day + 60)
        try vault.cancelReveal(.macScreenTime)
        XCTAssertEqual(vault.entryStatus(.macScreenTime).phase, .sealed)
        XCTAssertThrowsError(try vault.reveal(.macScreenTime))
    }

    func testRequestsArePerEntry() throws {
        let clock = FakeClock()
        var vault = try sealedCodeVault(clock)
        try vault.createCode(.iphoneScreenTime)
        try vault.seal(.iphoneScreenTime)
        try vault.requestReveal(.iphoneScreenTime)
        clock.advance(day)
        XCTAssertNoThrow(try vault.reveal(.iphoneScreenTime))
        XCTAssertThrowsError(try vault.reveal(.macScreenTime))
    }

    func testClockChangeDoesNotOpenEarly() throws {
        let clock = FakeClock()
        var vault = try sealedCodeVault(clock)
        try vault.requestReveal(.macScreenTime)
        clock.now = clock.now.addingTimeInterval(5 * day)
        clock.continuousSeconds += 30
        XCTAssertThrowsError(try vault.reveal(.macScreenTime))
    }

    // MARK: Delay

    func testDelayDefaultsTo24Hours() {
        XCTAssertEqual(makeVault().status().delay, day)
        XCTAssertEqual(makeVault().status().revealWindow, window)
    }

    func testDelayOnlyGoesUp() throws {
        var vault = makeVault()
        XCTAssertThrowsError(try vault.raiseDelay(to: day - 1)) { XCTAssertEqual($0 as? VaultError, .delayCannotDecrease) }
        XCTAssertThrowsError(try vault.raiseDelay(to: day))
        try vault.raiseDelay(to: 2 * day)
        XCTAssertEqual(vault.state.delay, 2 * day)
        XCTAssertThrowsError(try vault.raiseDelay(to: day + 1))
    }

    func testRaisedDelayAppliesToRunningRequest() throws {
        let clock = FakeClock()
        var vault = try sealedCodeVault(clock)
        try vault.requestReveal(.macScreenTime)
        try vault.raiseDelay(to: 2 * day)
        clock.advance(day + 1)
        XCTAssertThrowsError(try vault.reveal(.macScreenTime))
        clock.advance(day)
        XCTAssertNoThrow(try vault.reveal(.macScreenTime))
    }

    func testStoredLowDelayIsRaisedOnLoad() {
        let vault = TimeVault(state: VaultState(delay: 60), clock: FakeClock())
        XCTAssertEqual(vault.state.delay, day)
    }

    func testStatusNeverContainsSecrets() throws {
        var vault = savedAdminVault(FakeClock())
        try vault.createCode(.macScreenTime)
        let json = String(decoding: try JSONCoding.encoder.encode(vault.status()), as: UTF8.self)
        XCTAssertFalse(json.contains(savedPassword))
        XCTAssertFalse(json.contains(try vault.setupSecret(.macScreenTime).secret))
    }
}

/// Vault on disk, in a temp folder.
final class VaultServiceTests: TempDirTestCase {
    private var vaultURL: URL { paths.vaultURL }

    func testVaultLivesNextToState() {
        XCTAssertEqual(paths.vaultURL.deletingLastPathComponent(), paths.stateURL.deletingLastPathComponent())
        XCTAssertEqual(EnforcementPaths.system.vaultURL.path, "/Library/Application Support/FocusLocker/vault.json")
    }

    func testSavedOwnerOnlyAndSurvivesRestart() throws {
        let clock = FakeClock()
        let service = VaultService(store: VaultStore(url: vaultURL), clock: clock)
        try service.createCode(.macScreenTime)
        let code = try service.setupSecret(.macScreenTime).secret
        try service.seal(.macScreenTime)
        try service.requestReveal(.macScreenTime)

        let attributes = try FileManager.default.attributesOfItem(atPath: vaultURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let restarted = VaultService(store: VaultStore(url: vaultURL), clock: clock)
        XCTAssertEqual(restarted.status().entry(.macScreenTime).phase, .waiting)
        clock.advance(24 * 3600)
        XCTAssertEqual(try restarted.reveal(.macScreenTime).secret, code)
    }

    func testSavedAdminOnDiskIsNeverOverwrittenOrDeleted() throws {
        let clock = FakeClock()
        let entry = VaultEntry(secret: "SAVEDPASSWORD", createdAt: clock.now, sealedAt: clock.now)
        var state = VaultState()
        state[.macAdmin] = entry
        try VaultStore(url: vaultURL).save(state)

        let service = VaultService(store: VaultStore(url: vaultURL), clock: clock)
        XCTAssertThrowsError(try service.createCode(.macAdmin))
        XCTAssertThrowsError(try service.seal(.macAdmin))
        try service.createCode(.macScreenTime)
        try service.seal(.macScreenTime)
        try service.createCode(.iphoneScreenTime)
        try service.raiseDelay(to: 25 * 3600)
        try service.requestReveal(.macAdmin)
        try service.cancelReveal(.macAdmin)
        try service.requestReveal(.macAdmin)

        let restarted = VaultService(store: VaultStore(url: vaultURL), clock: clock)
        clock.advance(25 * 3600)
        XCTAssertEqual(try restarted.reveal(.macAdmin).secret, "SAVEDPASSWORD")
        clock.advance(10 * 60)
        restarted.refresh()
        XCTAssertEqual(VaultStore(url: vaultURL).load()[.macAdmin], entry)
    }

    func testSaveFailureCreatesNothing() throws {
        // A plain file where the folder should be: saving must fail.
        let blocker = root.appendingPathComponent("blocked")
        try Data().write(to: blocker)
        let service = VaultService(store: VaultStore(url: blocker.appendingPathComponent("vault.json")), clock: FakeClock())
        XCTAssertThrowsError(try service.createCode(.macScreenTime)) {
            guard case .saveFailed = $0 as? VaultError else { return XCTFail("expected saveFailed") }
        }
        XCTAssertEqual(service.status().entry(.macScreenTime).phase, .notSetUp)
    }

    func testCorruptFileIsKeptAside() throws {
        try FileManager.default.createDirectory(at: vaultURL.deletingLastPathComponent(), withIntermediateDirectories: true)
        try Data("not json".utf8).write(to: vaultURL)
        let state = VaultStore(url: vaultURL).load()
        XCTAssertEqual(state.entries.count, 0)
        let kept = try FileManager.default.contentsOfDirectory(atPath: vaultURL.deletingLastPathComponent().path)
            .filter { $0.hasPrefix("vault.corrupt-") }
        XCTAssertEqual(kept.count, 1)
    }

    func testUnknownEntryName() {
        XCTAssertThrowsError(try VaultService.entryID("bankPin"))
        XCTAssertEqual(try VaultService.entryID("macAdmin"), .macAdmin)
    }

    func testOldStatusWithoutVaultStillDecodes() throws {
        let service = EnforcerService(store: EnforcerStateStore(url: paths.stateURL), clock: FakeClock())
        var status = service.status()
        status.vault = nil
        let decoded = try JSONCoding.decoder.decode(EnforcerStatus.self, from: JSONCoding.encoder.encode(status))
        XCTAssertNil(decoded.vault)
        XCTAssertEqual(EnforcerService.version, "3.2.0")
    }
}
