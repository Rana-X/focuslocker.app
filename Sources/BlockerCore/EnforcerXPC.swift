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
/// Locked actions (remove, pause, uninstall) need an open unlock window; the daemon checks it.
@objc public protocol EnforcerXPCProtocol {
    func getStatus(reply: @escaping @Sendable (Data?, String?) -> Void)
    func addDomains(_ domains: [String], reply: @escaping @Sendable (Data?, String?) -> Void)
    func removeDomain(_ domain: String, reply: @escaping @Sendable (Data?, String?) -> Void)
    func requestUnlock(reply: @escaping @Sendable (Data?, String?) -> Void)
    func cancelUnlock(reply: @escaping @Sendable (Data?, String?) -> Void)
    func pause(minutes: Int, reply: @escaping @Sendable (Data?, String?) -> Void)
    func resume(reply: @escaping @Sendable (Data?, String?) -> Void)
    func authorizeUninstall(reply: @escaping @Sendable (Data?, String?) -> Void)
    /// Starts the tap challenge at 0. Status carries the first nonce in `tap.nonce`.
    func startTapChallenge(reply: @escaping @Sendable (Data?, String?) -> Void)
    /// One click on Disable. Send the latest `tap.nonce`. Status carries the next one.
    func tap(nonce: String, reply: @escaping @Sendable (Data?, String?) -> Void)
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
