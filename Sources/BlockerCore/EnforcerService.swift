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
/// Daemons before 3.2.0 also sent `unlockState` / `unlockOpensAt` / `unlockClosesAt`
/// (the removed 24h timer). Decoding ignores them.
public struct EnforcerStatus: Codable, Equatable, Sendable {
    public var domains: [String]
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
        self.pausedUntil = pausedUntil
        self.tap = tap
        self.protectionActive = protectionActive
        self.lastAppliedAt = lastAppliedAt
        self.lastErrors = lastErrors
        self.coveredBrowsers = coveredBrowsers
        self.daemonVersion = daemonVersion
        self.vault = vault
    }

    /// Locked actions are allowed right now: the tap window is open.
    public var lockedActionsAllowed: Bool {
        tap?.windowOpen ?? false
    }
}

/// All rules for adding, removing, pausing and uninstalling.
/// Runs inside the root daemon only, so the app cannot skip these checks.
/// The only way to unlock a locked action is the tap challenge (1000 taps, one action, 2 minutes).
/// Not thread-safe: the daemon calls it from one serial queue.
public final class EnforcerService: @unchecked Sendable {
    public static let maximumPauseMinutes = 120
    public static let uninstallGrace: TimeInterval = 10 * 60
    public static let version = "3.2.0"

    /// "3.1.0" is older than "3.2.0". Missing parts count as 0. Unreadable counts as older.
    public static func isVersion(_ version: String, olderThan required: String) -> Bool {
        func parts(_ text: String) -> [Int]? {
            let pieces = text.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
            guard !pieces.isEmpty, !pieces.contains(nil) else { return nil }
            return pieces.compactMap { $0 }
        }
        guard let have = parts(version) else { return true }
        guard let need = parts(required) else { return false }
        for index in 0..<max(have.count, need.count) {
            let mine = index < have.count ? have[index] : 0
            let wanted = index < need.count ? need[index] : 0
            if mine != wanted { return mine < wanted }
        }
        return false
    }

    public private(set) var state: EnforcerState
    /// In memory only: a daemon restart drops progress and closes the window.
    public private(set) var tapChallenge: TapChallenge
    private let store: EnforcerStateStore
    private let clock: UnlockClock

    public var lastAppliedAt: Date?
    public var lastErrors: [String] = []

    public init(
        store: EnforcerStateStore,
        clock: UnlockClock = SystemUnlockClock(),
        tapRules: TapRules = .standard,
        nonces: NonceSource = SecureNonceSource()
    ) {
        self.store = store
        self.clock = clock
        self.tapChallenge = TapChallenge(rules: tapRules, clock: clock, nonces: nonces)
        self.state = store.load()
        // Make sure a fresh install writes its defaults to disk.
        try? store.save(state)
    }

    // MARK: - Read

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
        return EnforcerStatus(
            domains: state.domains,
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

    /// "Lock now": closes an open tap window. Always allowed.
    public func lockNow() {
        tapChallenge.closeWindow()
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

    /// Needs an open tap window. This one action uses it up.
    private func authorizeLockedAction() throws {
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
