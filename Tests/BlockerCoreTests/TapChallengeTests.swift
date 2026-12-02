import BlockerCore
import XCTest

/// Predictable nonces: n1, n2, n3...
final class CountingNonces: NonceSource, @unchecked Sendable {
    private var next = 0
    func makeNonce() -> String {
        next += 1
        return "n\(next)"
    }
}

final class TapChallengeTests: XCTestCase {
    private var clock: FakeClock!
    private var challenge: TapChallenge!

    override func setUp() {
        super.setUp()
        clock = FakeClock()
        challenge = TapChallenge(rules: .standard, clock: clock, nonces: CountingNonces())
    }

    /// One valid tap, spaced at a legal 0.3 s.
    @discardableResult
    private func validTap(gap: TimeInterval = 0.3) -> TapResult {
        clock.advance(gap)
        return challenge.tap(nonce: challenge.nonce ?? "")
    }

    func testStandardRules() {
        XCTAssertEqual(TapRules.standard.required, 1000)
        XCTAssertEqual(TapRules.standard.minimumGap, 0.25)
        XCTAssertEqual(TapRules.standard.idleReset, 10)
        XCTAssertEqual(TapRules.standard.windowDuration, 120)
    }

    func testCountsValidTapsAndRotatesNonce() {
        let first = challenge.start()
        XCTAssertEqual(challenge.count, 0)
        XCTAssertEqual(challenge.tap(nonce: first), .counted)
        XCTAssertEqual(challenge.count, 1)
        XCTAssertNotEqual(challenge.nonce, first, "every tap gets a fresh nonce")

        for _ in 0..<10 { XCTAssertEqual(validTap(), .counted) }
        XCTAssertEqual(challenge.count, 11)
        XCTAssertEqual(challenge.status(at: clock.now).count, 11)
    }

    func testNoChallengeNoCount() {
        XCTAssertEqual(challenge.tap(nonce: "anything"), .wrongNonce)
        XCTAssertEqual(challenge.tap(nonce: ""), .wrongNonce)
        XCTAssertEqual(challenge.count, 0)
    }

    func testWrongAndOldNonceRejected() {
        let first = challenge.start()
        XCTAssertEqual(challenge.tap(nonce: first), .counted)
        clock.advance(1)
        XCTAssertEqual(challenge.tap(nonce: first), .wrongNonce, "old nonce is used up")
        XCTAssertEqual(challenge.tap(nonce: "made-up"), .wrongNonce)
        XCTAssertEqual(challenge.tap(nonce: ""), .wrongNonce)
        XCTAssertEqual(challenge.count, 1)

        // Restart makes the pre-restart nonce useless too.
        let beforeRestart = challenge.nonce!
        challenge.start()
        XCTAssertEqual(challenge.tap(nonce: beforeRestart), .wrongNonce)
        XCTAssertEqual(challenge.count, 0)
    }

    func testTooFastIsIgnoredNotReset() {
        challenge.start()
        validTap()
        validTap()
        XCTAssertEqual(challenge.count, 2)

        XCTAssertEqual(validTap(gap: 0.1), .tooFast)
        XCTAssertEqual(challenge.count, 2, "too fast: not counted, not reset")
        XCTAssertEqual(validTap(gap: 0.1), .tooFast, "0.2 s since the last counted tap is still too fast")
        XCTAssertEqual(validTap(gap: 0.06), .counted, "0.26 s since the last counted tap is allowed")
        XCTAssertEqual(challenge.count, 3)
    }

    func testTenSecondIdleResetsToZero() {
        challenge.start()
        for _ in 0..<5 { validTap() }
        XCTAssertEqual(challenge.count, 5)

        XCTAssertEqual(validTap(gap: 9.9), .counted, "just under 10 s is still fine")
        XCTAssertEqual(challenge.count, 6)

        clock.advance(10.01)
        challenge.refresh()
        XCTAssertEqual(challenge.count, 0, "over 10 s idle -> 0")

        challenge.start()
        for _ in 0..<3 { validTap() }
        XCTAssertEqual(validTap(gap: 11), .restarted)
        XCTAssertEqual(challenge.count, 1, "the late tap starts a new run at 1")
    }

    func testWindowOpensAtGoal() {
        challenge.start()
        for _ in 0..<999 { XCTAssertEqual(validTap(), .counted) }
        XCTAssertEqual(challenge.count, 999)
        XCTAssertFalse(challenge.isWindowOpen)

        XCTAssertEqual(validTap(), .unlocked)
        XCTAssertTrue(challenge.isWindowOpen)
        XCTAssertEqual(challenge.count, 0)
        XCTAssertNil(challenge.nonce)

        let status = challenge.status(at: clock.now)
        XCTAssertTrue(status.windowOpen)
        XCTAssertNil(status.nonce)
        XCTAssertEqual(status.windowClosesAt!.timeIntervalSince(clock.now), 120, accuracy: 0.001)

        XCTAssertEqual(challenge.tap(nonce: "x"), .alreadyOpen)
    }

    func testWindowExpiresAfterTwoMinutes() {
        openWindow()
        clock.advance(119)
        XCTAssertTrue(challenge.isWindowOpen)
        clock.advance(1)
        XCTAssertFalse(challenge.isWindowOpen)
        XCTAssertFalse(challenge.consumeWindow())
    }

    func testWindowClosesAfterOneAction() {
        openWindow()
        XCTAssertTrue(challenge.consumeWindow())
        XCTAssertFalse(challenge.isWindowOpen)
        XCTAssertFalse(challenge.consumeWindow(), "only one action per 1000 taps")
    }

    func testSystemClockChangeDoesNotHelp() {
        challenge.start()
        validTap()
        // Wall clock jumps; continuous time barely moves.
        clock.now = clock.now.addingTimeInterval(3600)
        clock.continuousSeconds += 0.1
        XCTAssertEqual(challenge.tap(nonce: challenge.nonce!), .tooFast)
    }

    func testSecureNoncesAreRandom() {
        let source = SecureNonceSource()
        let a = source.makeNonce()
        let b = source.makeNonce()
        XCTAssertNotEqual(a, b)
        XCTAssertEqual(a.count, 32)
    }

    private func openWindow() {
        challenge.start()
        for _ in 0..<1000 { validTap() }
        XCTAssertTrue(challenge.isWindowOpen)
    }
}
