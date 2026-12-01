import BlockerCore
import XCTest

/// A clock the test can move. Wall time and continuous time can be moved separately
/// to simulate someone changing the system clock.
final class FakeClock: UnlockClock, @unchecked Sendable {
    var now: Date
    var continuousSeconds: TimeInterval
    var bootSessionID: String

    init(now: Date = Date(timeIntervalSince1970: 1_800_000_000), continuous: TimeInterval = 1000, boot: String = "boot-1") {
        self.now = now
        self.continuousSeconds = continuous
        self.bootSessionID = boot
    }

    func advance(_ seconds: TimeInterval) {
        now = now.addingTimeInterval(seconds)
        continuousSeconds += seconds
    }
}

final class PasscodeHasherTests: XCTestCase {
    private let hasher = PasscodeHasher(iterations: 1_000)

    func testVerifyCorrectAndWrong() throws {
        let record = try hasher.makeRecord(for: "blue-fox-42")
        XCTAssertTrue(hasher.verify("blue-fox-42", against: record))
        XCTAssertFalse(hasher.verify("blue-fox-43", against: record))
        XCTAssertFalse(hasher.verify("", against: record))
    }

    func testSaltedAndNoPlaintext() throws {
        let a = try hasher.makeRecord(for: "same-pass")
        let b = try hasher.makeRecord(for: "same-pass")
        XCTAssertNotEqual(a.salt, b.salt)
        XCTAssertNotEqual(a.hash, b.hash)
        XCTAssertEqual(a.hash.count, 32)
        let json = String(decoding: try JSONCoding.encoder.encode(a), as: UTF8.self)
        XCTAssertFalse(json.contains("same-pass"))
    }

    func testRejectsShortPasscode() {
        XCTAssertThrowsError(try hasher.makeRecord(for: "123"))
    }

    func testKnownPBKDF2Vector() throws {
        // RFC 7914 section 11 PBKDF2-HMAC-SHA256 vector (P="passwd", S="salt", c=1).
        let record = PasscodeRecord(
            iterations: 1,
            salt: Data("salt".utf8),
            hash: Data([0x55, 0xac, 0x04, 0x6e, 0x56, 0xe3, 0x08, 0x9f, 0xec, 0x16, 0x91, 0xc2, 0x25, 0x44, 0xb6, 0x05,
                        0xf9, 0x41, 0x85, 0x21, 0x6d, 0xde, 0x04, 0x65, 0xe6, 0x8b, 0x9d, 0x57, 0xc2, 0x0d, 0xac, 0xbc])
        )
        XCTAssertTrue(hasher.verify("passwd", against: record))
    }
}

final class UnlockCooldownTests: XCTestCase {
    private let policy = UnlockPolicy.standard

    func testNoRequestIsLocked() {
        XCTAssertEqual(policy.phase(for: nil, clock: FakeClock()), .none)
    }

    func testWaitsTwentyFourHoursThenOpensForOneHour() {
        let clock = FakeClock()
        let request = UnlockRequest(clock: clock)

        clock.advance(60)
        guard case let .waiting(remaining) = policy.phase(for: request, clock: clock) else {
            return XCTFail("should be waiting")
        }
        XCTAssertEqual(remaining, 24 * 3600 - 60, accuracy: 0.001)

        clock.advance(24 * 3600 - 61)
        XCTAssertFalse(policy.phase(for: request, clock: clock).isOpen)

        clock.advance(1)
        XCTAssertTrue(policy.phase(for: request, clock: clock).isOpen)

        clock.advance(59 * 60)
        XCTAssertTrue(policy.phase(for: request, clock: clock).isOpen)

        clock.advance(60)
        XCTAssertEqual(policy.phase(for: request, clock: clock), .expired)
    }

    func testMovingSystemClockForwardDoesNotHelp() {
        let clock = FakeClock()
        let request = UnlockRequest(clock: clock)
        clock.now = clock.now.addingTimeInterval(3 * 24 * 3600) // wall clock jumps 3 days
        clock.continuousSeconds += 10 // only 10 real seconds passed
        guard case .waiting = policy.phase(for: request, clock: clock) else {
            return XCTFail("clock change must not open the unlock")
        }
    }

    func testMovingSystemClockBackwardOnlyDelays() {
        let clock = FakeClock()
        let request = UnlockRequest(clock: clock)
        clock.continuousSeconds += 25 * 3600
        clock.now = clock.now.addingTimeInterval(-3600)
        XCTAssertFalse(policy.phase(for: request, clock: clock).isOpen)
    }

    func testAfterRebootUsesWallClock() {
        let clock = FakeClock()
        let request = UnlockRequest(clock: clock)
        clock.bootSessionID = "boot-2"
        clock.continuousSeconds = 5 // counter restarted
        clock.now = clock.now.addingTimeInterval(24 * 3600 + 5)
        XCTAssertTrue(policy.phase(for: request, clock: clock).isOpen)
    }
}
