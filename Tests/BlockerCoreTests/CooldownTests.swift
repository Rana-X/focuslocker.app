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
