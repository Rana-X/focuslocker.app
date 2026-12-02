import Darwin
import Foundation

/// Time source for delayed timers (Time Vault reveal wait) and the tap challenge.
/// Injected so tests can fake it.
public protocol UnlockClock: Sendable {
    var now: Date { get }
    /// Seconds since boot, including sleep. Changing the system clock does not move it.
    var continuousSeconds: TimeInterval { get }
    /// Changes on every reboot.
    var bootSessionID: String { get }
}

public struct SystemUnlockClock: UnlockClock {
    public init() {}

    public var now: Date { Date() }

    public var continuousSeconds: TimeInterval {
        var info = mach_timebase_info_data_t()
        mach_timebase_info(&info)
        let ticks = mach_continuous_time()
        let nanos = Double(ticks) * Double(info.numer) / Double(info.denom)
        return nanos / 1_000_000_000
    }

    public var bootSessionID: String {
        var size = 0
        guard sysctlbyname("kern.bootsessionuuid", nil, &size, nil, 0) == 0, size > 0 else {
            return "unknown"
        }
        var buffer = [CChar](repeating: 0, count: size)
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0 else {
            return "unknown"
        }
        return String(cString: buffer)
    }
}

/// A pending "let me see it" request (Time Vault). Stored by the root daemon only.
public struct UnlockRequest: Codable, Equatable, Sendable {
    public var requestedAt: Date
    public var requestedContinuousSeconds: TimeInterval
    public var bootSessionID: String

    public init(requestedAt: Date, requestedContinuousSeconds: TimeInterval, bootSessionID: String) {
        self.requestedAt = requestedAt
        self.requestedContinuousSeconds = requestedContinuousSeconds
        self.bootSessionID = bootSessionID
    }

    public init(clock: UnlockClock) {
        self.init(
            requestedAt: clock.now,
            requestedContinuousSeconds: clock.continuousSeconds,
            bootSessionID: clock.bootSessionID
        )
    }
}

public enum UnlockPhase: Equatable, Sendable {
    /// No request.
    case none
    /// Waiting. `remaining` seconds until the unlock window opens.
    case waiting(remaining: TimeInterval)
    /// Unlocked. `remaining` seconds until the window closes again.
    case open(remaining: TimeInterval)
    /// The window passed without use. Treated as locked.
    case expired

    public var isOpen: Bool {
        if case .open = self { return true }
        return false
    }
}

/// Request -> wait `waitDuration` -> open for `windowDuration` -> closed again.
/// Used by the Time Vault (24h wait, 10-min window). Site unlocks do not use it:
/// they only open through the tap challenge.
public struct UnlockPolicy: Sendable {
    public var waitDuration: TimeInterval
    public var windowDuration: TimeInterval

    public init(waitDuration: TimeInterval, windowDuration: TimeInterval) {
        self.waitDuration = waitDuration
        self.windowDuration = windowDuration
    }

    /// Time that has really passed since the request.
    /// Same boot: the smaller of wall-clock and continuous time, so moving the clock forward does not help.
    /// After a reboot only wall-clock time is available.
    public func elapsed(since request: UnlockRequest, clock: UnlockClock) -> TimeInterval {
        let wall = clock.now.timeIntervalSince(request.requestedAt)
        if clock.bootSessionID == request.bootSessionID {
            let continuous = clock.continuousSeconds - request.requestedContinuousSeconds
            return max(0, min(wall, continuous))
        }
        return max(0, wall)
    }

    public func phase(for request: UnlockRequest?, clock: UnlockClock) -> UnlockPhase {
        guard let request else { return .none }
        let elapsed = elapsed(since: request, clock: clock)
        if elapsed < waitDuration {
            return .waiting(remaining: waitDuration - elapsed)
        }
        if elapsed < waitDuration + windowDuration {
            return .open(remaining: waitDuration + windowDuration - elapsed)
        }
        return .expired
    }
}
