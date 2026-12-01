import Foundation

public enum EnforcerError: Error, Equatable, LocalizedError {
    case invalidDomains([String])
    case notBlocked(String)
    case locked
    case noPasscodeSet
    case wrongPasscode(attemptsLeft: Int)
    case tooManyAttempts(until: Date)
    case passcode(PasscodeError)
    case invalidPauseLength
    case saveFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .invalidDomains(inputs):
            return "Not a website: \(inputs.joined(separator: ", "))"
        case let .notBlocked(domain):
            return "\(domain) is not on the list."
        case .locked:
            return "Locked. Ask your friend for the passcode, or start the 24-hour timer."
        case .noPasscodeSet:
            return "No friend passcode set. Start the 24-hour timer instead."
        case let .wrongPasscode(attemptsLeft):
            return "Wrong passcode. \(attemptsLeft) tries left."
        case let .tooManyAttempts(until):
            let formatter = DateFormatter()
            formatter.timeStyle = .short
            formatter.dateStyle = .none
            return "Too many wrong tries. Try again after \(formatter.string(from: until))."
        case let .passcode(error):
            return error.localizedDescription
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
    public var passcodeSet: Bool
    public var unlockState: UnlockState
    public var unlockOpensAt: Date?
    public var unlockClosesAt: Date?
    public var pausedUntil: Date?
    public var passcodeLockedUntil: Date?
    public var protectionActive: Bool
    public var lastAppliedAt: Date?
    public var lastErrors: [String]
    public var coveredBrowsers: [String]
    public var daemonVersion: String

    public init(
        domains: [String],
        passcodeSet: Bool,
        unlockState: UnlockState,
        unlockOpensAt: Date?,
        unlockClosesAt: Date?,
        pausedUntil: Date?,
        passcodeLockedUntil: Date?,
        protectionActive: Bool,
        lastAppliedAt: Date?,
        lastErrors: [String],
        coveredBrowsers: [String],
        daemonVersion: String
    ) {
        self.domains = domains
        self.passcodeSet = passcodeSet
        self.unlockState = unlockState
        self.unlockOpensAt = unlockOpensAt
        self.unlockClosesAt = unlockClosesAt
        self.pausedUntil = pausedUntil
        self.passcodeLockedUntil = passcodeLockedUntil
        self.protectionActive = protectionActive
        self.lastAppliedAt = lastAppliedAt
        self.lastErrors = lastErrors
        self.coveredBrowsers = coveredBrowsers
        self.daemonVersion = daemonVersion
    }
}

/// All rules for adding, removing, pausing and uninstalling.
/// Runs inside the root daemon only, so the app cannot skip these checks.
/// Not thread-safe: the daemon calls it from one serial queue.
public final class EnforcerService: @unchecked Sendable {
    public static let maximumPasscodeAttempts = 5
    public static let passcodeLockout: TimeInterval = 30 * 60
    public static let maximumPauseMinutes = 120
    public static let uninstallGrace: TimeInterval = 10 * 60
    public static let version = "2.0.0"

    public private(set) var state: EnforcerState
    private let store: EnforcerStateStore
    private let clock: UnlockClock
    private let policy: UnlockPolicy
    private let hasher: PasscodeHasher

    public var lastAppliedAt: Date?
    public var lastErrors: [String] = []

    public init(
        store: EnforcerStateStore,
        clock: UnlockClock = SystemUnlockClock(),
        policy: UnlockPolicy = .standard,
        hasher: PasscodeHasher = PasscodeHasher()
    ) {
        self.store = store
        self.clock = clock
        self.policy = policy
        self.hasher = hasher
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
        if let lockout = state.passcodeLockedUntil, lockout <= now {
            state.passcodeLockedUntil = nil
            changed = true
        }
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
            passcodeSet: state.passcode != nil,
            unlockState: unlockState,
            unlockOpensAt: opensAt,
            unlockClosesAt: closesAt,
            pausedUntil: state.pausedUntil,
            passcodeLockedUntil: state.passcodeLockedUntil,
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

    /// Cancel the 24h request (or close an open window) at any time.
    public func cancelUnlock() throws {
        state.unlockRequest = nil
        try persist()
    }

    /// Ending a pause early is free.
    public func resume() throws {
        state.pausedUntil = nil
        try persist()
    }

    // MARK: - Locked actions

    public func removeDomain(_ input: String, passcode: String?) throws {
        refresh()
        let domain = (try? DomainNormalizer.normalize(input)) ?? input.lowercased()
        guard state.domains.contains(domain) else { throw EnforcerError.notBlocked(domain) }
        try authorize(passcode: passcode)
        state.domains.removeAll { $0 == domain }
        try persist()
    }

    public func pause(minutes: Int, passcode: String?) throws {
        refresh()
        guard (1...Self.maximumPauseMinutes).contains(minutes) else { throw EnforcerError.invalidPauseLength }
        try authorize(passcode: passcode)
        state.pausedUntil = clock.now.addingTimeInterval(TimeInterval(minutes) * 60)
        try persist()
    }

    /// First set is free. Changing it needs the old passcode or an open unlock window.
    public func setPasscode(_ newPasscode: String, currentPasscode: String?) throws {
        refresh()
        if state.passcode != nil {
            try authorize(passcode: currentPasscode)
        }
        do {
            state.passcode = try hasher.makeRecord(for: newPasscode)
        } catch let error as PasscodeError {
            throw EnforcerError.passcode(error)
        }
        state.failedPasscodeAttempts = 0
        state.passcodeLockedUntil = nil
        try persist()
    }

    /// Lets scripts/uninstall.sh proceed. Removes all blocking for a short grace period.
    public func authorizeUninstall(passcode: String?) throws {
        refresh()
        try authorize(passcode: passcode)
        state.uninstallAuthorizedUntil = clock.now.addingTimeInterval(Self.uninstallGrace)
        try persist()
    }

    /// Passcode OR an open 24h unlock window.
    public func authorize(passcode: String?) throws {
        if unlockPhase.isOpen { return }

        let now = clock.now
        if let lockout = state.passcodeLockedUntil, lockout > now {
            throw EnforcerError.tooManyAttempts(until: lockout)
        }

        guard let passcode, !passcode.isEmpty else { throw EnforcerError.locked }
        guard let record = state.passcode else { throw EnforcerError.noPasscodeSet }

        if hasher.verify(passcode, against: record) {
            if state.failedPasscodeAttempts != 0 {
                state.failedPasscodeAttempts = 0
                try? persist()
            }
            return
        }

        state.failedPasscodeAttempts += 1
        if state.failedPasscodeAttempts >= Self.maximumPasscodeAttempts {
            state.failedPasscodeAttempts = 0
            let until = now.addingTimeInterval(Self.passcodeLockout)
            state.passcodeLockedUntil = until
            try? persist()
            throw EnforcerError.tooManyAttempts(until: until)
        }
        try? persist()
        throw EnforcerError.wrongPasscode(attemptsLeft: Self.maximumPasscodeAttempts - state.failedPasscodeAttempts)
    }

    private func persist() throws {
        do {
            try store.save(state)
        } catch {
            throw EnforcerError.saveFailed(error.localizedDescription)
        }
    }
}
