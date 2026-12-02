import BlockerCore
import Darwin
import Foundation

// FocusLockerEnforcer
//   --daemon                       run as the root LaunchDaemon (default)
//   --print-launchd-plist          print the LaunchDaemon plist
//   --status                       print daemon status as JSON (talks to the daemon)
//   --teardown                     remove blocks (root, only when the daemon is stopped or unlocked)
//   --authorize-uninstall          ask the daemon for permission to uninstall
//                                  (needs an open tap window: 1000 taps in the app, 2 minutes)
//   --daemon-version               print the RUNNING daemon's version
//
// Time Vault, for scripts/lockdown.sh. All need root (the daemon checks the caller's uid):
//   --vault-create-admin-secret    new lockadmin password on stdout (refused once sealed)
//   --vault-read-admin-secret      stored lockadmin password on stdout (lockdown.sh --resume)
//   --vault-check-admin-secret     reads a password on stdin; exit 0 only if it equals the saved one
//   --vault-seal <entry>           seal macAdmin / macScreenTime / iphoneScreenTime forever
//   --vault-phase <entry>          print notSetUp / unsealed / sealed / waiting / visible (no root needed)

let arguments = Array(CommandLine.arguments.dropFirst())

func printError(_ message: String) {
    FileHandle.standardError.write(Data((message + "\n").utf8))
}

/// Talks to the running daemon and waits for one reply.
func callDaemon(_ body: (EnforcerXPCProtocol, @escaping @Sendable (Data?, String?) -> Void) -> Void) -> (Data?, String?) {
    let connection = NSXPCConnection(machServiceName: EnforcerConstants.machServiceName, options: .privileged)
    connection.remoteObjectInterface = NSXPCInterface(with: EnforcerXPCProtocol.self)
    if let team = CodeSigningInfo.currentTeamID() {
        connection.setCodeSigningRequirement(
            CodeSigningInfo.requirement(teamID: team, identifiers: [EnforcerConstants.enforcerBundleID])
        )
    }
    connection.resume()

    final class Box: @unchecked Sendable {
        var data: Data?
        var error: String?
    }
    let box = Box()
    let semaphore = DispatchSemaphore(value: 0)

    let proxy = connection.remoteObjectProxyWithErrorHandler { error in
        box.error = "Focus Locker protection is not running (\(error.localizedDescription))."
        semaphore.signal()
    }
    guard let enforcer = proxy as? EnforcerXPCProtocol else {
        connection.invalidate()
        return (nil, "Could not talk to Focus Locker protection.")
    }

    body(enforcer) { data, error in
        box.data = data
        box.error = error
        semaphore.signal()
    }

    if semaphore.wait(timeout: .now() + 30) == .timedOut {
        connection.invalidate()
        return (nil, "Focus Locker protection did not answer.")
    }
    connection.invalidate()
    return (box.data, box.error)
}

func requireRoot() {
    guard getuid() == 0 else {
        printError("Run as root (sudo).")
        exit(1)
    }
}

/// Runs a vault call that replies with a secret. Prints only the secret, nothing else, on stdout.
func printVaultSecret(_ body: (EnforcerXPCProtocol, @escaping @Sendable (Data?, String?) -> Void) -> Void) -> Never {
    requireRoot()
    let (data, error) = callDaemon(body)
    if let error { printError(error); exit(1) }
    guard let data, let secret = try? JSONCoding.decoder.decode(VaultSecret.self, from: data),
          !secret.secret.isEmpty else {
        printError("No secret in the reply.")
        exit(1)
    }
    FileHandle.standardOutput.write(Data((secret.secret + "\n").utf8))
    exit(0)
}

func daemonStatus() -> EnforcerStatus? {
    let (data, _) = callDaemon { proxy, reply in proxy.getStatus(reply: reply) }
    guard let data else { return nil }
    return try? JSONCoding.decoder.decode(EnforcerStatus.self, from: data)
}

switch arguments.first {
case "--daemon-version":
    guard let status = daemonStatus() else {
        printError("Focus Locker protection is not running.")
        exit(2)
    }
    print(status.daemonVersion)
    exit(0)

case "--vault-phase":
    guard arguments.count == 2, let id = VaultEntryID(rawValue: arguments[1]) else {
        printError("Usage: --vault-phase macAdmin|macScreenTime|iphoneScreenTime")
        exit(64)
    }
    guard let status = daemonStatus() else {
        printError("Focus Locker protection is not running.")
        exit(2)
    }
    guard let vault = status.vault else {
        printError("Protection is older than 3.1.0 (no vault). Install again.")
        exit(3)
    }
    print(vault.entry(id).phase.rawValue)
    exit(0)

case "--vault-create-admin-secret":
    printVaultSecret { proxy, reply in proxy.vaultCreateAdminSecret(reply: reply) }

case "--vault-read-admin-secret":
    printVaultSecret { proxy, reply in proxy.vaultReadAdminSecret(reply: reply) }

case "--vault-check-admin-secret":
    requireRoot()
    let input = FileHandle.standardInput.readDataToEndOfFile()
    var candidate = String(decoding: input, as: UTF8.self)
    while candidate.hasSuffix("\n") || candidate.hasSuffix("\r") { candidate.removeLast() }
    let (_, error) = callDaemon { proxy, reply in proxy.vaultCheckAdminSecret(candidate, reply: reply) }
    if let error { printError(error); exit(1) }
    print("Vault password matches.")
    exit(0)

case "--vault-seal":
    requireRoot()
    guard arguments.count == 2, VaultEntryID(rawValue: arguments[1]) != nil else {
        printError("Usage: --vault-seal macAdmin|macScreenTime|iphoneScreenTime")
        exit(64)
    }
    let entry = arguments[1]
    let (_, error) = callDaemon { proxy, reply in proxy.vaultSeal(entry, reply: reply) }
    if let error { printError(error); exit(1) }
    print("Sealed \(entry).")
    exit(0)

case "--print-launchd-plist":
    let data = try LaunchDaemonPlist.data()
    FileHandle.standardOutput.write(data)
    exit(0)

case "--status":
    let (data, error) = callDaemon { proxy, reply in proxy.getStatus(reply: reply) }
    if let data { FileHandle.standardOutput.write(data); print("") }
    if let error { printError(error); exit(1) }
    exit(data == nil ? 1 : 0)

case "--authorize-uninstall":
    // The daemon decides: an open tap window (1000 taps in the app) is required. Nothing else works.
    let (_, error) = callDaemon { proxy, reply in proxy.authorizeUninstall(reply: reply) }
    if let error {
        if error.contains("not running") || error.contains("did not answer") {
            printError(error)
            exit(2)
        }
        printError("Open Focus Locker and tap 1000 times first.")
        exit(1)
    }
    print("Uninstall approved. Blocks removed for the next 10 minutes.")
    exit(0)

case "--teardown":
    // Used by uninstall.sh after the daemon is stopped. Refuses while protection is live.
    guard getuid() == 0 else {
        printError("Run as root.")
        exit(1)
    }
    let (data, _) = callDaemon { proxy, reply in proxy.getStatus(reply: reply) }
    if let data,
       let status = try? JSONCoding.decoder.decode(EnforcerStatus.self, from: data),
       status.protectionActive {
        printError("Protection is running and locked. Use --authorize-uninstall first.")
        exit(1)
    }
    let report = EnforcementEngine(paths: .system).teardown()
    for error in report.errors { printError(error) }
    print("Removed Focus Locker blocks from hosts and browser policies.")
    exit(report.errors.isEmpty ? 0 : 1)

case nil, "--daemon":
    let daemon = EnforcerDaemon()
    daemon.start()
    withExtendedLifetime(daemon) {
        dispatchMain()
    }

default:
    printError("Unknown option: \(arguments.joined(separator: " "))")
    exit(64)
}
