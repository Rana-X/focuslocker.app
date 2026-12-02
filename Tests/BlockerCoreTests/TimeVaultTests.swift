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
        try vault.seal(.macScreenTime, caller: .user)
        return vault
    }

    // MARK: Generation

    func testAdminPasswordIs24UnambiguousChars() throws {
        var vault = makeVault()
        let password = try vault.createAdminSecret(caller: .root)
        XCTAssertEqual(password.count, 24)
        let allowed = Set(SecretGenerator.passwordAlphabet)
        XCTAssertTrue(password.allSatisfy(allowed.contains))
        for ambiguous in "IL0O1ilo" { XCTAssertFalse(allowed.contains(ambiguous)) }
    }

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

    func testGeneratorUsesInjectedRandom() throws {
        let random = ScriptedRandom([0])
        var vault = makeVault(random: random)
        XCTAssertEqual(try vault.createAdminSecret(caller: .root), String(repeating: "A", count: 24))
        XCTAssertGreaterThan(random.calls, 0)
    }

    func testRandomFailureCreatesNothing() {
        var vault = makeVault(random: FailingRandom())
        XCTAssertThrowsError(try vault.createAdminSecret(caller: .root)) { XCTAssertEqual($0 as? VaultError, .randomFailed) }
        XCTAssertNil(vault.state[.macAdmin])
    }

    // MARK: Admin password

    func testAdminSecretIsRootOnly() {
        var vault = makeVault()
        XCTAssertThrowsError(try vault.createAdminSecret(caller: .user)) { XCTAssertEqual($0 as? VaultError, .rootOnly) }
        XCTAssertThrowsError(try vault.adminSecret(caller: .user)) { XCTAssertEqual($0 as? VaultError, .rootOnly) }
        XCTAssertThrowsError(try vault.adminSecretMatches("x", caller: .user))
    }

    func testAdminSecretNeverShownForSetup() throws {
        var vault = makeVault()
        _ = try vault.createAdminSecret(caller: .root)
        XCTAssertThrowsError(try vault.setupSecret(.macAdmin)) { XCTAssertEqual($0 as? VaultError, .notAScreenTimeCode) }
        XCTAssertThrowsError(try vault.createCode(.macAdmin))
    }

    func testOnlyRootSealsAdmin() throws {
        var vault = makeVault()
        _ = try vault.createAdminSecret(caller: .root)
        XCTAssertThrowsError(try vault.seal(.macAdmin, caller: .user)) { XCTAssertEqual($0 as? VaultError, .rootOnly) }
        try vault.seal(.macAdmin, caller: .root)
        XCTAssertEqual(vault.entryStatus(.macAdmin).phase, .sealed)
    }

    func testCreateAdminRefusedOnceSealedAndKeepsPassword() throws {
        var vault = makeVault()
        let first = try vault.createAdminSecret(caller: .root)
        try vault.seal(.macAdmin, caller: .root)
        XCTAssertThrowsError(try vault.createAdminSecret(caller: .root)) { XCTAssertEqual($0 as? VaultError, .alreadySealed) }
        XCTAssertEqual(try vault.adminSecret(caller: .root), first)
    }

    func testUnsealedAdminCanBeRemade() throws {
        var vault = makeVault()
        let first = try vault.createAdminSecret(caller: .root)
        let second = try vault.createAdminSecret(caller: .root)
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(vault.entryStatus(.macAdmin).phase, .unsealed)
    }

    func testAdminMatchIsExact() throws {
        var vault = makeVault()
        let password = try vault.createAdminSecret(caller: .root)
        XCTAssertTrue(try vault.adminSecretMatches(password, caller: .root))
        XCTAssertFalse(try vault.adminSecretMatches(password + "X", caller: .root))
        XCTAssertFalse(try vault.adminSecretMatches(String(password.dropLast()), caller: .root))
        XCTAssertFalse(try vault.adminSecretMatches("", caller: .root))
    }

    // MARK: Screen Time setup

    func testUnsealedCodeIsViewableThenSealedForever() throws {
        var vault = makeVault()
        XCTAssertEqual(vault.entryStatus(.macScreenTime).phase, .notSetUp)
        try vault.createCode(.macScreenTime)
        XCTAssertEqual(vault.entryStatus(.macScreenTime).phase, .unsealed)
        XCTAssertNoThrow(try vault.setupSecret(.macScreenTime))

        try vault.seal(.macScreenTime, caller: .user)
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
        _ = try vault.createAdminSecret(caller: .root)
        try vault.seal(.macAdmin, caller: .root)
        try vault.requestReveal(.macAdmin)
        clock.advance(day)
        XCTAssertNoThrow(try vault.reveal(.macAdmin))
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

    func testSealedAdminRevealsAfterWait() throws {
        let clock = FakeClock()
        var vault = makeVault(clock: clock)
        let password = try vault.createAdminSecret(caller: .root)
        try vault.seal(.macAdmin, caller: .root)
        try vault.requestReveal(.macAdmin)
        clock.advance(day)
        XCTAssertEqual(try vault.reveal(.macAdmin).secret, password)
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
        var vault = makeVault()
        let password = try vault.createAdminSecret(caller: .root)
        try vault.createCode(.macScreenTime)
        let json = String(decoding: try JSONCoding.encoder.encode(vault.status()), as: UTF8.self)
        XCTAssertFalse(json.contains(password))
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

    func testSavedRootOnlyAndSurvivesRestart() throws {
        let clock = FakeClock()
        let service = VaultService(store: VaultStore(url: vaultURL), clock: clock)
        let created = try service.createAdminSecret(caller: .root)
        try service.seal(.macAdmin, caller: .root)
        try service.requestReveal(.macAdmin)

        let attributes = try FileManager.default.attributesOfItem(atPath: vaultURL.path)
        XCTAssertEqual((attributes[.posixPermissions] as? NSNumber)?.intValue, 0o600)

        let restarted = VaultService(store: VaultStore(url: vaultURL), clock: clock)
        XCTAssertEqual(restarted.status().entry(.macAdmin).phase, .waiting)
        clock.advance(24 * 3600)
        XCTAssertEqual(try restarted.reveal(.macAdmin).secret, created.secret)
    }

    func testCheckMatchesWhatIsOnDisk() throws {
        let service = VaultService(store: VaultStore(url: vaultURL), clock: FakeClock())
        let created = try service.createAdminSecret(caller: .root)
        XCTAssertTrue(try service.adminSecretMatches(created.secret, caller: .root))
        XCTAssertFalse(try service.adminSecretMatches("WRONG", caller: .root))

        try FileManager.default.removeItem(at: vaultURL)
        XCTAssertFalse(try service.adminSecretMatches(created.secret, caller: .root))
    }

    func testSaveFailureHandsOutNoSecret() throws {
        // A plain file where the folder should be: saving must fail.
        let blocker = root.appendingPathComponent("blocked")
        try Data().write(to: blocker)
        let service = VaultService(store: VaultStore(url: blocker.appendingPathComponent("vault.json")), clock: FakeClock())
        XCTAssertThrowsError(try service.createAdminSecret(caller: .root)) {
            guard case .saveFailed = $0 as? VaultError else { return XCTFail("expected saveFailed") }
        }
        XCTAssertEqual(service.status().entry(.macAdmin).phase, .notSetUp)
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
