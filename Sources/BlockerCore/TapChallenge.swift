import Foundation
import Security

/// Makes the one-time token the app must send back with each tap. Injected so tests are predictable.
public protocol NonceSource: Sendable {
    func makeNonce() -> String
}

/// 128 random bits from the system RNG, as hex.
public struct SecureNonceSource: NonceSource {
    public init() {}

    public func makeNonce() -> String {
        var bytes = [UInt8](repeating: 0, count: 16)
        guard SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes) == errSecSuccess else {
            return UUID().uuidString.lowercased()
        }
        return bytes.map { String(format: "%02x", $0) }.joined()
    }
}

/// Numbers for the "tap Disable 1000 times" unlock.
public struct TapRules: Sendable, Equatable {
    /// Valid taps needed to open the unlock window.
    public var required: Int
    /// Taps closer together than this are ignored (not counted, no reset).
    public var minimumGap: TimeInterval
    /// No valid tap for longer than this -> count goes back to 0.
    public var idleReset: TimeInterval
    /// How long the unlock window stays open (it also closes after one action).
    public var windowDuration: TimeInterval

    public static let standard = TapRules(required: 1000, minimumGap: 0.25, idleReset: 10, windowDuration: 120)

    public init(required: Int, minimumGap: TimeInterval, idleReset: TimeInterval, windowDuration: TimeInterval) {
        self.required = required
        self.minimumGap = minimumGap
        self.idleReset = idleReset
        self.windowDuration = windowDuration
    }
}

public enum TapResult: String, Codable, Equatable, Sendable {
    /// Counted.
    case counted
    /// Too long since the last valid tap: count went back to 0, then this tap counted as 1.
    case restarted
    /// Under the minimum gap. Ignored. Count kept.
    case tooFast
    /// Old, reused, or made-up nonce. Ignored.
    case wrongNonce
    /// This tap hit the goal. Unlock window is now open.
    case unlocked
    /// Window already open. Ignored.
    case alreadyOpen
}

/// What the app sees about the tap challenge. Part of `EnforcerStatus`.
public struct TapStatus: Codable, Equatable, Sendable {
    public var count: Int
    public var required: Int
    /// Send this back with the next tap. Nil until a challenge starts, and while the window is open.
    public var nonce: String?
    /// Set while the unlock window is open.
    public var windowClosesAt: Date?
    /// Result of the most recent tap. Only meaningful in a tap reply.
    public var lastResult: TapResult?

    public var windowOpen: Bool { windowClosesAt != nil }

    public init(count: Int, required: Int, nonce: String?, windowClosesAt: Date?, lastResult: TapResult?) {
        self.count = count
        self.required = required
        self.nonce = nonce
        self.windowClosesAt = windowClosesAt
        self.lastResult = lastResult
    }
}

/// The tap-1000-times rules. Pure: no I/O, clock and RNG injected.
/// Lives in the root daemon's memory only, so a daemon restart closes any window (fails closed).
/// Uses boot-continuous time, so changing the system clock does not help.
public struct TapChallenge: Sendable {
    public let rules: TapRules
    private let clock: UnlockClock
    private let nonces: NonceSource

    public private(set) var count = 0
    public private(set) var nonce: String?
    public private(set) var lastResult: TapResult?
    private var lastValidTapAt: TimeInterval?
    private var windowOpenedAt: TimeInterval?

    public init(rules: TapRules = .standard, clock: UnlockClock, nonces: NonceSource = SecureNonceSource()) {
        self.rules = rules
        self.clock = clock
        self.nonces = nonces
    }

    private var now: TimeInterval { clock.continuousSeconds }

    /// Seconds left in the unlock window, or nil if closed.
    public var windowRemaining: TimeInterval? {
        guard let opened = windowOpenedAt else { return nil }
        let left = rules.windowDuration - (now - opened)
        return left > 0 ? left : nil
    }

    public var isWindowOpen: Bool { windowRemaining != nil }

    /// Closes an expired window and zeroes an idle count. Returns true if the count was zeroed.
    @discardableResult
    public mutating func refresh() -> Bool {
        if windowOpenedAt != nil, !isWindowOpen {
            windowOpenedAt = nil
        }
        if let last = lastValidTapAt, now - last > rules.idleReset {
            let hadProgress = count > 0
            count = 0
            lastValidTapAt = nil
            return hadProgress
        }
        return false
    }

    /// New challenge: count 0, fresh nonce. Any old nonce stops working.
    @discardableResult
    public mutating func start() -> String {
        refresh()
        count = 0
        lastValidTapAt = nil
        lastResult = nil
        let fresh = nonces.makeNonce()
        nonce = fresh
        return fresh
    }

    /// One click on Disable. Only the latest nonce works; every accepted nonce is replaced.
    @discardableResult
    public mutating func tap(nonce submitted: String) -> TapResult {
        let result = evaluateTap(submitted)
        lastResult = result
        return result
    }

    private mutating func evaluateTap(_ submitted: String) -> TapResult {
        let wasReset = refresh()
        if isWindowOpen { return .alreadyOpen }
        guard let current = nonce, !submitted.isEmpty, submitted == current else { return .wrongNonce }

        // Nonce used up, valid or not.
        nonce = nonces.makeNonce()

        if let last = lastValidTapAt, now - last < rules.minimumGap {
            return .tooFast
        }

        count += 1
        lastValidTapAt = now

        if count >= rules.required {
            count = 0
            lastValidTapAt = nil
            nonce = nil
            windowOpenedAt = now
            return .unlocked
        }
        return wasReset ? .restarted : .counted
    }

    /// Uses the window for one action. False if no window is open.
    public mutating func consumeWindow() -> Bool {
        refresh()
        guard isWindowOpen else { return false }
        windowOpenedAt = nil
        return true
    }

    /// "Lock again now".
    public mutating func closeWindow() {
        windowOpenedAt = nil
    }

    public func status(at date: Date) -> TapStatus {
        let remaining = windowRemaining
        return TapStatus(
            count: count,
            required: rules.required,
            nonce: remaining == nil ? nonce : nil,
            windowClosesAt: remaining.map { date.addingTimeInterval($0) },
            lastResult: lastResult
        )
    }
}
