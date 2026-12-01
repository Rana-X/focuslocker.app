import Foundation

public enum EnforcerError: Error, Equatable, LocalizedError {
    case invalidDomains([String])
    case notBlocked(String)
    case locked
    case invalidPauseLength
    case saveFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidDomains(inputs):
            return "Not a website: \(inputs.joined(separator: ", "))"
        case let .notBlocked(domain):
            return "\(domain) is not on the list."
        case .locked:
            return "Locked. Tap 1000 times first."
        case .invalidPauseLength:
            return "Pause must be 1 to \(EnforcerService.maximumPauseMinutes) minutes."
        case let .saveFailed(message):
            return "Could not save: \(message)"
        }
    }
}

/// What the app shows. Sent over XPC as JSON.
public struct EnforcerStatus: Codable, Equatable, Sendable {
    public enum UnlockState: String, Codable, Sendable {
        case none, waiting, open
    }

    public var domains: [String]
    /// 24-hour timer.
    public var unlockState: UnlockState
    public var unlockOpensAt: Date?
    public var unlockClosesAt: Date?
    public var pausedUntil: Date?
    /// Tap-1000-times challenge. Nil only from an older daemon (needs reinstall).
    public var tap: TapStatus?
    public var protectionActive: Bool
    public var lastAppliedAt: Date?
    public var lastErrors: [String]
    public var coveredBrowsers: [String]
    public var daemonVersion: String
    /// Time Vault (no secrets). Nil from a daemon older than 3.1.0. Filled in by the daemon.
    public var vault: VaultStatus?

    public init(
        domains: [String],
        unlockState: UnlockState,
        unlockOpensAt: Date?,
        unlockClosesAt: Date?,
        pausedUntil: Date?,
        tap: TapStatus?,
        protectionActive: Bool,
        lastAppliedAt: Date?,
        lastErrors: [String],
        coveredBrowsers: [String],
        daemonVersion: String,
        vault: VaultStatus? = nil
    ) {
        self.domains = domains
        self.unlockState = unlockState
        self.unlockOpensAt = unlockOpensAt
        self.unlockClosesAt = unlockClosesAt
        self.pausedUntil = pausedUntil
        self.tap = tap
        self.protectionActive = protectionActive
        self.lastAppliedAt = lastAppliedAt
        self.lastErrors = lastErrors
        self.coveredBrowsers = coveredBrowsers
        self.daemonVersion = daemonVersion
        self.vault = vault
    }

    /// Locked actions are allowed right now (24h timer open or tap window open).
    public var lockedActionsAllowed: Bool {
        unlockState == .open || (tap?.windowOpen ?? false)
    }
}

/// All rules for adding, removing, pausing and uninstalling.
/// Runs inside the root daemon only, so the app cannot skip these checks.
/// Not thread-safe: the daemon calls it from one serial queue.
public final class EnforcerService: @unchecked Sendable {
    public static let maximumPauseMinutes = 120
    public static let uninstallGrace: TimeInterval = 10 * 60
    public static let version = "3.1.0"

    public private(set) var state: EnforcerState
    /// In memory only: a daemon restart drops progress and closes the window.
    public private(set) var tapChallenge: TapChallenge
    private let store: EnforcerStateStore
    private let clock: UnlockClock
    private let policy: UnlockPolicy

    public var lastAppliedAt: Date?
    public var lastErrors: [String] = []

    public init(
        store: EnforcerStateStore,
        clock: UnlockClock = SystemUnlockClock(),
        policy: UnlockPolicy = .standard,
        tapRules: TapRules = .standard,
        nonces: NonceSource = SecureNonceSource()
    ) {
        self.store = store
        self.clock = clock
        self.policy = policy
        self.tapChallenge = TapChallenge(rules: tapRules, clock: clock, nonces: nonces)
        self.state = store.load()
        // Make sure a fresh install writes its defaults to disk.
        try? store.save(state)
    }

    // MARK: - Read

    public var unlockPhase: UnlockPhase {
        policy.phase(for: state.unlockRequest, clock: clock)
    }

    /// False while paused or while an approved uninstall is in progress.
    public var enforcementActive: Bool {
        let now = clock.now
        if let paused = state.pausedUntil, paused > now { return false }
        if let uninstall = state.uninstallAuthorizedUntil, uninstall > now { return false }
        return !state.domains.isEmpty
    }

    public var uninstallInProgress: Bool {
        if let uninstall = state.uninstallAuthorizedUntil, uninstall > clock.now { return true }
        return false
    }

    /// Clears expired timers. Call before every decision and on every tick.
    public func refresh() {
        var changed = false
        let now = clock.now
        if unlockPhase == .expired {
            state.unlockRequest = nil
            changed = true
        }
        if let paused = state.pausedUntil, paused <= now {
            state.pausedUntil = nil
            changed = true
        }
        if let uninstall = state.uninstallAuthorizedUntil, uninstall <= now {
            state.uninstallAuthorizedUntil = nil
            changed = true
        }
        tapChallenge.refresh()
        if changed { try? persist() }
    }

    public func status() -> EnforcerStatus {
        refresh()
        let now = clock.now
        var unlockState = EnforcerStatus.UnlockState.none
        var opensAt: Date?
        var closesAt: Date?
        switch unlockPhase {
        case let .waiting(remaining):
            unlockState = .waiting
            opensAt = now.addingTimeInterval(remaining)
            closesAt = opensAt?.addingTimeInterval(policy.windowDuration)
        case let .open(remaining):
            unlockState = .open
            closesAt = now.addingTimeInterval(remaining)
        case .none, .expired:
            break
        }

        return EnforcerStatus(
            domains: state.domains,
            unlockState: unlockState,
            unlockOpensAt: opensAt,
            unlockClosesAt: closesAt,
            pausedUntil: state.pausedUntil,
            tap: tapChallenge.status(at: now),
            protectionActive: enforcementActive,
            lastAppliedAt: lastAppliedAt,
            lastErrors: lastErrors,
            coveredBrowsers: ["Safari (hosts file)", "Firefox (if installed)"] + ChromiumBrowser.all.map(\.name),
            daemonVersion: Self.version
        )
    }

    // MARK: - Free actions

    /// Adding is always free and instant.
    @discardableResult
    public func addDomains(_ inputs: [String]) throws -> [String] {
        refresh()
        let (valid, rejected) = DomainNormalizer.normalizeList(inputs)
        var added: [String] = []
        for domain in valid where !state.domains.contains(domain) {
            state.domains.append(domain)
            added.append(domain)
        }
        if !added.isEmpty { try persist() }
        if !rejected.isEmpty && added.isEmpty && valid.isEmpty {
            throw EnforcerError.invalidDomains(rejected)
        }
        return added
    }

    public func requestUnlock() throws {
        refresh()
        guard state.unlockRequest == nil else { return }
        state.unlockRequest = UnlockRequest(clock: clock)
        try persist()
    }

    /// Cancel the 24h request and close any open unlock window. Always allowed.
    public func cancelUnlock() throws {
        tapChallenge.closeWindow()
        state.unlockRequest = nil
        try persist()
    }

    // MARK: - Tap challenge

    /// Starts (or restarts) the tap challenge at 0. Returns the first nonce.
    @discardableResult
    public func startTapChallenge() -> String {
        tapChallenge.start()
    }

    /// One click on Disable. At the goal, opens a 2-minute window for one locked action.
    @discardableResult
    public func tap(nonce: String) -> TapResult {
        tapChallenge.tap(nonce: nonce)
    }

    /// Ending a pause early is free.
    public func resume() throws {
        state.pausedUntil = nil
        try persist()
    }

    // MARK: - Locked actions

    public func removeDomain(_ input: String) throws {
        refresh()
        let domain = (try? DomainNormalizer.normalize(input)) ?? input.lowercased()
        guard state.domains.contains(domain) else { throw EnforcerError.notBlocked(domain) }
        try authorizeLockedAction()
        state.domains.removeAll { $0 == domain }
        try persist()
    }

    public func pause(minutes: Int) throws {
        refresh()
        guard (1...Self.maximumPauseMinutes).contains(minutes) else { throw EnforcerError.invalidPauseLength }
        try authorizeLockedAction()
        state.pausedUntil = clock.now.addingTimeInterval(TimeInterval(minutes) * 60)
        try persist()
    }

    /// Lets scripts/uninstall.sh proceed. Removes all blocking for a short grace period.
    public func authorizeUninstall() throws {
        refresh()
        try authorizeLockedAction()
        state.uninstallAuthorizedUntil = clock.now.addingTimeInterval(Self.uninstallGrace)
        try persist()
    }

    /// Open 24h timer window (any number of actions until it closes),
    /// or an open tap window (used up by this one action).
    private func authorizeLockedAction() throws {
        if unlockPhase.isOpen { return }
        if tapChallenge.consumeWindow() { return }
        throw EnforcerError.locked
    }

    private func persist() throws {
        do {
            try store.save(state)
        } catch {
            throw EnforcerError.saveFailed(error.localizedDescription)
        }
    }
}
