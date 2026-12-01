import AppKit
import BlockerCore
import Foundation

/// Time Vault actions. Every rule (24h wait, 10-min window, sealing) lives in the root daemon.
/// Secrets are never stored by the app: views fetch them, show them, and drop them.
extension SiteBlockerModel {
    var vault: VaultStatus? { status?.vault }

    /// Daemon is running but predates the vault (3.0.x). Install again.
    var vaultNeedsUpdate: Bool { connection == .installed && status != nil && status?.vault == nil }

    func vaultEntry(_ id: VaultEntryID) -> VaultEntryStatus {
        vault?.entry(id) ?? VaultEntryStatus(id: id, phase: .notSetUp)
    }

    /// The command the user pastes into Terminal to lock the Mac account.
    static let lockdownCommand = "cd ~/ninja/focuslocker.app && sudo ./scripts/lockdown.sh"

    func copyLockdownCommand(resume: Bool = false) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(Self.lockdownCommand + (resume ? " --resume" : ""), forType: .string)
        show("Copied. Paste it in Terminal.", isError: false)
    }

    func vaultRequest(_ id: VaultEntryID) {
        #if DEBUG
        if isDemo { demoSet(id, .waiting, opens: Date().addingTimeInterval(24 * 3600)) }
        #endif
        run(showSuccess: "Requested. Opens in 24 hours.") { await $0.vaultRequestReveal(id) }
    }

    func vaultCancel(_ id: VaultEntryID) {
        #if DEBUG
        if isDemo { demoSet(id, .sealed) }
        #endif
        run(showSuccess: "Sealed again.") { await $0.vaultCancelReveal(id) }
    }

    func vaultSeal(_ id: VaultEntryID) {
        #if DEBUG
        if isDemo { demoSet(id, .sealed) }
        #endif
        run(showSuccess: "Sealed. Request it any time; it takes 24 hours.") { await $0.vaultSeal(id) }
    }

    /// Makes (or remakes) a Screen Time code, then returns it for the digit guide.
    func vaultMakeCode(_ id: VaultEntryID) async -> String? {
        #if DEBUG
        if isDemo {
            demoSet(id, .unsealed)
            return "7302"
        }
        #endif
        let reply = await client.vaultCreateCode(id)
        if let status = reply.status { self.status = status }
        if let error = reply.error {
            show(error.localizedDescription, isError: true)
            return nil
        }
        return await vaultSetupCode(id)
    }

    /// Unsealed Screen Time code, for the one-time digit guide.
    func vaultSetupCode(_ id: VaultEntryID) async -> String? {
        #if DEBUG
        if isDemo { return "7302" }
        #endif
        let reply = await client.vaultSetupSecret(id)
        if let error = reply.error {
            show(error.localizedDescription, isError: true)
            return nil
        }
        return reply.secret?.secret
    }

    /// Timed reveal. Only works inside the 10-minute window; the daemon checks.
    func vaultReveal(_ id: VaultEntryID) async -> VaultSecret? {
        #if DEBUG
        if isDemo {
            let secret = id == .macAdmin ? "K7MPQ2XR9TBW4HNC6VJD8FZA" : "7302"
            return VaultSecret(id: id, secret: secret, visibleUntil: vaultEntry(id).closesAt ?? Date().addingTimeInterval(580))
        }
        #endif
        let reply = await client.vaultReveal(id)
        if let error = reply.error {
            show(error.localizedDescription, isError: true)
            refresh()
            return nil
        }
        return reply.secret
    }

    #if DEBUG
    private func demoSet(_ id: VaultEntryID, _ phase: VaultEntryStatus.Phase, opens: Date? = nil) {
        guard var vault = status?.vault else { return }
        vault.entries.removeAll { $0.id == id }
        vault.entries.append(VaultEntryStatus(id: id, phase: phase, opensAt: opens,
                                              closesAt: opens?.addingTimeInterval(600)))
        setDemoVault(vault)
    }
    #endif
}

/// Short text for times. Calm, no seconds unless under an hour of watching.
enum VaultTime {
    /// "23h 12m", "12m", "less than a minute"
    static func wait(until date: Date, now: Date = Date()) -> String {
        let seconds = max(0, date.timeIntervalSince(now))
        let minutes = Int((seconds / 60).rounded(.up))
        if minutes < 1 { return "less than a minute" }
        if minutes < 60 { return "\(minutes)m" }
        return "\(minutes / 60)h \(minutes % 60)m"
    }

    /// "9:40"
    static func clock(until date: Date, now: Date = Date()) -> String {
        let seconds = max(0, Int(date.timeIntervalSince(now).rounded(.down)))
        return String(format: "%d:%02d", seconds / 60, seconds % 60)
    }
}
