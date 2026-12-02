import Foundation
import Security

public enum EnforcerConstants {
    public static let label = "com.focuslocker.enforcer"
    public static let machServiceName = "com.focuslocker.enforcer.xpc"
    public static let installedBinaryPath = "/Library/PrivilegedHelperTools/com.focuslocker.enforcer"
    public static let launchDaemonPlistPath = "/Library/LaunchDaemons/com.focuslocker.enforcer.plist"
    public static let appBundleID = "com.focuslocker.app"
    public static let enforcerBundleID = "com.focuslocker.enforcer"
    public static let reapplyInterval: TimeInterval = 30
}

/// App (and uninstall CLI) -> root daemon. Every reply is (status JSON, error message).
/// Locked actions (remove, pause, uninstall) need an open tap window (1000 taps); the daemon checks it.
/// Daemon 3.2.0 removed `requestUnlock` (the 24h timer). There is no other way to unlock.
@objc public protocol EnforcerXPCProtocol {
    func getStatus(reply: @escaping @Sendable (Data?, String?) -> Void)
    func addDomains(_ domains: [String], reply: @escaping @Sendable (Data?, String?) -> Void)
    func removeDomain(_ domain: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    /// "Lock now": closes an open tap window. Always allowed. (Name kept for older daemons.)
    func cancelUnlock(reply: @escaping @Sendable (Data?, String?) -> Void)
    func pause(minutes: Int, reply: @escaping @Sendable (Data?, String?) -> Void)
    func resume(reply: @escaping @Sendable (Data?, String?) -> Void)
    func authorizeUninstall(reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Starts the tap challenge at 0. Status carries the first nonce in `tap.nonce`.
    func startTapChallenge(reply: @escaping @Sendable (Data?, String?) -> Void)
    /// One click on Disable. Send the latest `tap.nonce`. Status carries the next one.
    func tap(nonce: String, reply: @escaping @Sendable (Data?, String?) -> Void)

    // MARK: Time Vault (daemon 3.1.0+). `entry` is a `VaultEntryID` raw value.
    // Replies marked "status" carry `EnforcerStatus` JSON; "secret" carry `VaultSecret` JSON.

    /// Status. Make or remake a 4-digit Screen Time code (refused once sealed).
    func vaultCreateCode(_ entry: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Secret. Unsealed Screen Time code, for the one-time digit guide.
    func vaultSetupSecret(_ entry: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Status. Seal forever. `macAdmin` needs a root caller.
    func vaultSeal(_ entry: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Status. Start the wait (default 24h).
    func vaultRequestReveal(_ entry: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Status. Cancel the wait or hide again. Always allowed.
    func vaultCancelReveal(_ entry: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Secret. Only inside the 10-minute window after the wait.
    func vaultReveal(_ entry: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Status. Make the wait longer. There is no way to make it shorter.
    func vaultRaiseDelay(hours: Int, reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Secret. Root only: new `lockadmin` password for scripts/lockdown.sh. Refused once sealed.
    func vaultCreateAdminSecret(reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Secret. Root only: the stored `lockadmin` password (lockdown.sh --resume re-verifies with it).
    func vaultReadAdminSecret(reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Status. Root only: error unless `secret` equals the saved `lockadmin` password.
    func vaultCheckAdminSecret(_ secret: String, reply: @escaping @Sendable (Data?, String?) -> Void)
}

public enum CodeSigningInfo {
    /// Team ID of the running process, or nil for ad-hoc / unsigned builds.
    public static func currentTeamID() -> String? {
        var code: SecCode?
        guard SecCodeCopySelf(SecCSFlags(), &code) == errSecSuccess, let code else { return nil }
        var staticCode: SecStaticCode?
        guard SecCodeCopyStaticCode(code, SecCSFlags(), &staticCode) == errSecSuccess, let staticCode else { return nil }
        var info: CFDictionary?
        guard SecCodeCopySigningInformation(staticCode, SecCSFlags(rawValue: kSecCSSigningInformation), &info) == errSecSuccess,
              let dictionary = info as? [String: Any] else { return nil }
        let team = dictionary[kSecCodeInfoTeamIdentifier as String] as? String
        return (team?.isEmpty == false) ? team : nil
    }

    /// Code-signing requirement: signed by Apple-issued cert of this team, with one of these identifiers.
    public static func requirement(teamID: String, identifiers: [String]) -> String {
        let identifierClause = identifiers.map { "identifier \"\($0)\"" }.joined(separator: " or ")
        return "anchor apple generic and certificate leaf[subject.OU] = \"\(teamID)\" and (\(identifierClause))"
    }
}
