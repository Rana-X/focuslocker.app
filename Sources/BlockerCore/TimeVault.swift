import Foundation
import Security

// MARK: - Entries

/// The three secrets the vault keeps from the user.
public enum VaultEntryID: String, Codable, CaseIterable, Sendable {
    /// Password of the hidden `lockadmin` account. Only root ever sees it at creation.
    case macAdmin
    /// 4-digit Screen Time passcode on this Mac.
    case macScreenTime
    /// 4-digit Screen Time passcode on the iPhone.
    case iphoneScreenTime

    /// 4-digit Screen Time codes. The app may show these once, digit by digit, before sealing.
    public var isScreenTimeCode: Bool { self != .macAdmin }
}

/// Who is asking. The daemon decides from the XPC connection (effective uid 0 = root).
public enum VaultCaller: Sendable, Equatable {
    case user
    case root
}

public struct VaultEntry: Codable, Equatable, Sendable {
    public var secret: String
    public var createdAt: Date
    /// Nil = unsealed (just created). Set = sealed forever: only the timed reveal shows it.
    public var sealedAt: Date?
    public var revealRequest: UnlockRequest?

    public init(secret: String, createdAt: Date, sealedAt: Date? = nil, revealRequest: UnlockRequest? = nil) {
        self.secret = secret
        self.createdAt = createdAt
        self.sealedAt = sealedAt
        self.revealRequest = revealRequest
    }

    public var isSealed: Bool { sealedAt != nil }
}

/// Everything the vault stores. Root-only file next to the daemon state.
public struct VaultState: Codable, Equatable, Sendable {
    public static let currentVersion = 1

    public var version: Int
    /// Wait between "Request" and seeing a secret. Only ever goes up.
    public var delay: TimeInterval
    /// Keyed by `VaultEntryID.rawValue`.
    public var entries: [String: VaultEntry]

    public init(version: Int = VaultState.currentVersion, delay: TimeInterval = TimeVault.defaultDelay,
                entries: [String: VaultEntry] = [:]) {
        self.version = version
        self.delay = delay
        self.entries = entries
    }

    public subscript(id: VaultEntryID) -> VaultEntry? {
        get { entries[id.rawValue] }
        set { entries[id.rawValue] = newValue }
    }
}

// MARK: - Status (no secrets)

public struct VaultEntryStatus: Codable, Equatable, Sendable {
    public enum Phase: String, Codable, Sendable {
        /// No secret yet.
        case notSetUp
        /// Created, not sealed yet (Screen Time digit guide, or lockdown in progress).
        case unsealed
        /// Sealed. Request to see it.
        case sealed
        /// Requested. Wait until `opensAt`.
        case waiting
        /// Viewable until `closesAt`.
        case visible
    }

    public var id: VaultEntryID
    public var phase: Phase
    public var opensAt: Date?
    public var closesAt: Date?

    public init(id: VaultEntryID, phase: Phase, opensAt: Date? = nil, closesAt: Date? = nil) {
        self.id = id
        self.phase = phase
        self.opensAt = opensAt
        self.closesAt = closesAt
    }
}

public struct VaultStatus: Codable, Equatable, Sendable {
    public var entries: [VaultEntryStatus]
    public var delay: TimeInterval
    public var revealWindow: TimeInterval

    public init(entries: [VaultEntryStatus], delay: TimeInterval, revealWindow: TimeInterval) {
        self.entries = entries
        self.delay = delay
        self.revealWindow = revealWindow
    }

    public func entry(_ id: VaultEntryID) -> VaultEntryStatus {
        entries.first { $0.id == id } ?? VaultEntryStatus(id: id, phase: .notSetUp)
    }
}

/// A secret handed out over XPC (setup reveal, timed reveal, or root-only admin calls).
public struct VaultSecret: Codable, Equatable, Sendable {
    public var id: VaultEntryID
    public var secret: String
    /// Timed reveal: when it hides again. Nil for setup / root calls.
    public var visibleUntil: Date?

    public init(id: VaultEntryID, secret: String, visibleUntil: Date? = nil) {
        self.id = id
        self.secret = secret
        self.visibleUntil = visibleUntil
    }
}

public enum VaultError: Error, Equatable, LocalizedError {
    case unknownEntry(String)
    case notSetUp
    case alreadySealed
    case notSealed
    case notRequested
    case tooEarly(remaining: TimeInterval)
    case rootOnly
    case notAScreenTimeCode
    case delayCannotDecrease
    case adminMismatch
    case randomFailed
    case saveFailed(String)

    public var errorDescription: String? {
        switch self {
        case let .unknownEntry(name): return "Unknown vault entry: \(name)"
        case .notSetUp: return "Not set up yet."
        case .alreadySealed: return "Already sealed. Request it and wait."
        case .notSealed: return "Not sealed yet."
        case .notRequested: return "Tap Request first, then wait."
        case let .tooEarly(remaining): return "Not yet. Opens in \(VaultError.format(remaining))."
        case .rootOnly: return "Only the lock command can do that."
        case .notAScreenTimeCode: return "Only Screen Time codes can be shown during setup."
        case .delayCannotDecrease: return "The wait can only get longer."
        case .adminMismatch: return "The saved admin password does not match."
        case .randomFailed: return "Could not make a random secret. Try again."
        case let .saveFailed(message): return "Could not save the vault: \(message)"
        }
    }

    static func format(_ seconds: TimeInterval) -> String {
        let minutes = max(1, Int((seconds / 60).rounded(.up)))
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h \(minutes % 60)m"
    }
}

// MARK: - Randomness

public protocol SecretRandomSource: Sendable {
    func randomBytes(count: Int) throws -> [UInt8]
}

public struct SystemSecretRandom: SecretRandomSource {
    public init() {}

    public func randomBytes(count: Int) throws -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        guard SecRandomCopyBytes(kSecRandomDefault, count, &bytes) == errSecSuccess else {
            throw VaultError.randomFailed
        }
        return bytes
    }
}

public enum SecretGenerator {
    /// Upper case + digits without look-alikes (no I, L, O, 0, 1). Easy to read and type.
    public static let passwordAlphabet = Array("ABCDEFGHJKMNPQRSTUVWXYZ23456789")
    public static let digits = Array("0123456789")

    /// Uniform pick from `alphabet` (rejection sampling, no modulo bias).
    public static func make(length: Int, alphabet: [Character], random: SecretRandomSource) throws -> String {
        precondition(!alphabet.isEmpty && alphabet.count <= 256)
        let limit = 256 - (256 % alphabet.count)
        var result: [Character] = []
        result.reserveCapacity(length)
        var rounds = 0
        while result.count < length {
            rounds += 1
            if rounds > 64 { throw VaultError.randomFailed }
            for byte in try random.randomBytes(count: length * 2) where Int(byte) < limit {
                result.append(alphabet[Int(byte) % alphabet.count])
                if result.count == length { break }
            }
        }
        return String(result)
    }

    public static func password(random: SecretRandomSource) throws -> String {
        try make(length: TimeVault.adminPasswordLength, alphabet: passwordAlphabet, random: random)
    }

    public static func code(random: SecretRandomSource) throws -> String {
        try make(length: TimeVault.codeLength, alphabet: digits, random: random)
    }
}

// MARK: - Rules

/// All vault rules. Pure: clock and randomness are injected. Runs inside the root daemon.
///
/// - Request → wait `delay` (default 24h, can only go up) → visible 10 min → hidden again.
/// - Screen Time codes: while unsealed, viewable for setup (digit guide). "Seal" ends that forever.
/// - Mac admin password: only root can create or read it (lockdown script); never shown at setup.
public struct TimeVault: Sendable {
    public static let defaultDelay: TimeInterval = 24 * 60 * 60
    public static let revealWindow: TimeInterval = 10 * 60
    public static let adminPasswordLength = 24
    public static let codeLength = 4

    public private(set) var state: VaultState
    private let clock: UnlockClock
    private let random: SecretRandomSource

    public init(state: VaultState = VaultState(), clock: UnlockClock = SystemUnlockClock(),
                random: SecretRandomSource = SystemSecretRandom()) {
        self.state = state
        // A stored delay below the default (hand-edited file) is raised back up.
        self.state.delay = max(state.delay, Self.defaultDelay)
        self.clock = clock
        self.random = random
    }

    private var policy: UnlockPolicy {
        UnlockPolicy(waitDuration: state.delay, windowDuration: Self.revealWindow)
    }

    // MARK: Read

    /// Drops reveal requests whose 10-minute window has passed. Returns true if anything changed.
    @discardableResult
    public mutating func refresh() -> Bool {
        var changed = false
        for id in VaultEntryID.allCases {
            guard var entry = state[id], let request = entry.revealRequest else { continue }
            if policy.phase(for: request, clock: clock) == .expired {
                entry.revealRequest = nil
                state[id] = entry
                changed = true
            }
        }
        return changed
    }

    public func entryStatus(_ id: VaultEntryID) -> VaultEntryStatus {
        guard let entry = state[id] else { return VaultEntryStatus(id: id, phase: .notSetUp) }
        guard entry.isSealed else { return VaultEntryStatus(id: id, phase: .unsealed) }
        let now = clock.now
        switch policy.phase(for: entry.revealRequest, clock: clock) {
        case let .waiting(remaining):
            let opens = now.addingTimeInterval(remaining)
            return VaultEntryStatus(id: id, phase: .waiting, opensAt: opens,
                                    closesAt: opens.addingTimeInterval(Self.revealWindow))
        case let .open(remaining):
            return VaultEntryStatus(id: id, phase: .visible, closesAt: now.addingTimeInterval(remaining))
        case .none, .expired:
            return VaultEntryStatus(id: id, phase: .sealed)
        }
    }

    public func status() -> VaultStatus {
        VaultStatus(entries: VaultEntryID.allCases.map(entryStatus), delay: state.delay,
                    revealWindow: Self.revealWindow)
    }

    // MARK: Mac admin password (root only)

    /// New random password for `lockadmin`. Replaces an unsealed one (a failed earlier run).
    public mutating func createAdminSecret(caller: VaultCaller) throws -> String {
        guard caller == .root else { throw VaultError.rootOnly }
        if state[.macAdmin]?.isSealed == true { throw VaultError.alreadySealed }
        let secret = try SecretGenerator.password(random: random)
        state[.macAdmin] = VaultEntry(secret: secret, createdAt: clock.now)
        return secret
    }

    /// The stored admin password, sealed or not. Root only (root can read the file anyway).
    /// Used by `lockdown.sh --resume` to re-verify the account before demoting.
    public func adminSecret(caller: VaultCaller) throws -> String {
        guard caller == .root else { throw VaultError.rootOnly }
        guard let entry = state[.macAdmin] else { throw VaultError.notSetUp }
        return entry.secret
    }

    /// Constant-time compare with the stored admin password.
    public func adminSecretMatches(_ candidate: String, caller: VaultCaller) throws -> Bool {
        guard caller == .root else { throw VaultError.rootOnly }
        guard let stored = state[.macAdmin]?.secret else { return false }
        return Self.constantTimeEqual(stored, candidate)
    }

    // MARK: Screen Time codes

    /// Makes (or remakes) a 4-digit code. Refused once sealed.
    public mutating func createCode(_ id: VaultEntryID) throws {
        guard id.isScreenTimeCode else { throw VaultError.notAScreenTimeCode }
        if state[id]?.isSealed == true { throw VaultError.alreadySealed }
        state[id] = VaultEntry(secret: try SecretGenerator.code(random: random), createdAt: clock.now)
    }

    /// One-time setup view of an unsealed Screen Time code (the digit guide).
    public func setupSecret(_ id: VaultEntryID) throws -> VaultSecret {
        guard id.isScreenTimeCode else { throw VaultError.notAScreenTimeCode }
        guard let entry = state[id] else { throw VaultError.notSetUp }
        guard !entry.isSealed else { throw VaultError.alreadySealed }
        return VaultSecret(id: id, secret: entry.secret)
    }

    // MARK: Sealing

    /// Seal forever. The Mac admin password is sealed only by root (after the account works).
    public mutating func seal(_ id: VaultEntryID, caller: VaultCaller) throws {
        if id == .macAdmin && caller != .root { throw VaultError.rootOnly }
        guard var entry = state[id] else { throw VaultError.notSetUp }
        guard !entry.isSealed else { return }
        entry.sealedAt = clock.now
        entry.revealRequest = nil
        state[id] = entry
    }

    // MARK: Timed reveal

    public mutating func requestReveal(_ id: VaultEntryID) throws {
        refresh()
        guard var entry = state[id] else { throw VaultError.notSetUp }
        guard entry.isSealed else { throw VaultError.notSealed }
        guard entry.revealRequest == nil else { return }
        entry.revealRequest = UnlockRequest(clock: clock)
        state[id] = entry
    }

    /// Always free.
    public mutating func cancelReveal(_ id: VaultEntryID) throws {
        guard var entry = state[id] else { throw VaultError.notSetUp }
        entry.revealRequest = nil
        state[id] = entry
    }

    /// The secret, only inside the 10-minute window after the wait.
    public func reveal(_ id: VaultEntryID) throws -> VaultSecret {
        guard let entry = state[id] else { throw VaultError.notSetUp }
        guard entry.isSealed else { throw VaultError.notSealed }
        switch policy.phase(for: entry.revealRequest, clock: clock) {
        case .none, .expired:
            throw VaultError.notRequested
        case let .waiting(remaining):
            throw VaultError.tooEarly(remaining: remaining)
        case let .open(remaining):
            return VaultSecret(id: id, secret: entry.secret, visibleUntil: clock.now.addingTimeInterval(remaining))
        }
    }

    // MARK: Delay

    /// Only ever raises the wait. Applies to running requests too (stricter, never looser).
    public mutating func raiseDelay(to seconds: TimeInterval) throws {
        guard seconds > state.delay else { throw VaultError.delayCannotDecrease }
        state.delay = seconds
    }

    // MARK: Helpers

    static func constantTimeEqual(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8)
        let y = Array(b.utf8)
        var diff = UInt8(x.count == y.count ? 0 : 1)
        for index in 0..<max(x.count, y.count) {
            let left = index < x.count ? x[index] : 0
            let right = index < y.count ? y[index] : 0
            diff |= left ^ right
        }
        return diff == 0
    }
}

// MARK: - Storage + service

/// Loads and saves `vault.json` (root:wheel 0600). A broken file is moved aside and kept
/// (never deleted) so the admin password can still be recovered from it by hand.
public final class VaultStore: @unchecked Sendable {
    public let url: URL
    private let fileManager: FileManager

    public init(url: URL, fileManager: FileManager = .default) {
        self.url = url
        self.fileManager = fileManager
    }

    public func load() -> VaultState {
        guard let data = try? Data(contentsOf: url) else { return VaultState() }
        if let state = try? JSONCoding.decoder.decode(VaultState.self, from: data) {
            return state
        }
        let backup = url.deletingLastPathComponent()
            .appendingPathComponent("vault.corrupt-\(Int(Date().timeIntervalSince1970)).json")
        try? fileManager.moveItem(at: url, to: backup)
        return VaultState()
    }

    public func save(_ state: VaultState) throws {
        let directory = url.deletingLastPathComponent()
        try fileManager.createDirectory(at: directory, withIntermediateDirectories: true,
                                        attributes: [.posixPermissions: 0o700])
        let data = try JSONCoding.encoder.encode(state)
        try data.write(to: url, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

/// The daemon's vault: rules + disk. Every change is saved before it counts
/// (a secret is never handed out unless it is safely on disk).
/// Not thread-safe: the daemon calls it from one serial queue.
public final class VaultService: @unchecked Sendable {
    public private(set) var vault: TimeVault
    private let store: VaultStore
    private let clock: UnlockClock
    private let random: SecretRandomSource

    public init(store: VaultStore, clock: UnlockClock = SystemUnlockClock(),
                random: SecretRandomSource = SystemSecretRandom()) {
        self.store = store
        self.clock = clock
        self.random = random
        self.vault = TimeVault(state: store.load(), clock: clock, random: random)
    }

    public static func entryID(_ name: String) throws -> VaultEntryID {
        guard let id = VaultEntryID(rawValue: name) else { throw VaultError.unknownEntry(name) }
        return id
    }

    public func status() -> VaultStatus {
        refresh()
        return vault.status()
    }

    public func refresh() {
        var copy = vault
        if copy.refresh() { try? commit(copy) }
    }

    public func createAdminSecret(caller: VaultCaller) throws -> VaultSecret {
        var copy = vault
        let secret = try copy.createAdminSecret(caller: caller)
        try commit(copy)
        return VaultSecret(id: .macAdmin, secret: secret)
    }

    public func adminSecret(caller: VaultCaller) throws -> VaultSecret {
        VaultSecret(id: .macAdmin, secret: try vault.adminSecret(caller: caller))
    }

    /// Checks against what is on disk, not just memory, so the script knows it was saved.
    public func adminSecretMatches(_ candidate: String, caller: VaultCaller) throws -> Bool {
        let onDisk = TimeVault(state: store.load(), clock: clock, random: random)
        return try onDisk.adminSecretMatches(candidate, caller: caller)
            && vault.adminSecretMatches(candidate, caller: caller)
    }

    public func createCode(_ id: VaultEntryID) throws {
        try mutate { try $0.createCode(id) }
    }

    public func setupSecret(_ id: VaultEntryID) throws -> VaultSecret {
        try vault.setupSecret(id)
    }

    public func seal(_ id: VaultEntryID, caller: VaultCaller) throws {
        try mutate { try $0.seal(id, caller: caller) }
    }

    public func requestReveal(_ id: VaultEntryID) throws {
        try mutate { try $0.requestReveal(id) }
    }

    public func cancelReveal(_ id: VaultEntryID) throws {
        try mutate { try $0.cancelReveal(id) }
    }

    public func reveal(_ id: VaultEntryID) throws -> VaultSecret {
        refresh()
        return try vault.reveal(id)
    }

    public func raiseDelay(to seconds: TimeInterval) throws {
        try mutate { try $0.raiseDelay(to: seconds) }
    }

    private func mutate(_ change: (inout TimeVault) throws -> Void) throws {
        var copy = vault
        _ = copy.refresh()
        try change(&copy)
        try commit(copy)
    }

    private func commit(_ copy: TimeVault) throws {
        do {
            try store.save(copy.state)
        } catch {
            throw VaultError.saveFailed(error.localizedDescription)
        }
        vault = copy
    }
}
