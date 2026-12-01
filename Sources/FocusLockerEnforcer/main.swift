import BlockerCore
import Darwin
import Foundation

// FocusLockerEnforcer
//   --daemon                       run as the root LaunchDaemon (default)
//   --print-launchd-plist          print the LaunchDaemon plist
//   --status                       print daemon status as JSON (talks to the daemon)
//   --teardown                     remove blocks (root, only when the daemon is stopped or unlocked)
//   --authorize-uninstall          ask the daemon for permission to uninstall
//                                  (open tap window after 1000 taps, or finished 24h timer)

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

switch arguments.first {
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
    // The daemon decides: an open unlock window (1000 taps, or finished 24h timer) is required.
    let (_, error) = callDaemon { proxy, reply in proxy.authorizeUninstall(reply: reply) }
    if let error {
        if error.contains("not running") || error.contains("did not answer") {
            printError(error)
            exit(2)
        }
        printError("Open Focus Locker and tap Disable 1000 times first.")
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
