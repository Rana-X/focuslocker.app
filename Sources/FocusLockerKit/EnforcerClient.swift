import BlockerCore
import Foundation

enum EnforcerClientError: LocalizedError {
    case notInstalled(String)
    case rejected(String)
    case badReply

    var errorDescription: String? {
        switch self {
        case let .notInstalled(detail):
            return "Protection is not installed or not running. \(detail)"
        case let .rejected(message):
            return message
        case .badReply:
            return "Protection sent a reply the app could not read."
        }
    }

    var isNotInstalled: Bool {
        if case .notInstalled = self { return true }
        return false
    }
}

/// Result of one call: the daemon always sends fresh status, plus an error if the action was refused.
struct EnforcerReply: Sendable {
    var status: EnforcerStatus?
    var error: EnforcerClientError?
}

/// App -> root daemon over the privileged Mach service.
final class EnforcerClient: @unchecked Sendable {
    private let lock = NSLock()
    private var connection: NSXPCConnection?

    func getStatus() async -> EnforcerReply {
        await call { $0.getStatus(reply: $1) }
    }

    func addDomains(_ domains: [String]) async -> EnforcerReply {
        await call { $0.addDomains(domains, reply: $1) }
    }

    func removeDomain(_ domain: String, passcode: String) async -> EnforcerReply {
        await call { $0.removeDomain(domain, passcode: passcode, reply: $1) }
    }

    func setPasscode(_ newPasscode: String, currentPasscode: String) async -> EnforcerReply {
        await call { $0.setPasscode(newPasscode, currentPasscode: currentPasscode, reply: $1) }
    }

    func requestUnlock() async -> EnforcerReply {
        await call { $0.requestUnlock(reply: $1) }
    }

    func cancelUnlock() async -> EnforcerReply {
        await call { $0.cancelUnlock(reply: $1) }
    }

    func pause(minutes: Int, passcode: String) async -> EnforcerReply {
        await call { $0.pause(minutes: minutes, passcode: passcode, reply: $1) }
    }

    func resume() async -> EnforcerReply {
        await call { $0.resume(reply: $1) }
    }

    private func call(_ body: @escaping @Sendable (EnforcerXPCProtocol, @escaping @Sendable (Data?, String?) -> Void) -> Void) async -> EnforcerReply {
        await withCheckedContinuation { (continuation: CheckedContinuation<EnforcerReply, Never>) in
            let once = OnceFlag()
            let finish: @Sendable (EnforcerReply) -> Void = { reply in
                if once.claim() { continuation.resume(returning: reply) }
            }

            let connection = currentConnection()
            let proxy = connection.remoteObjectProxyWithErrorHandler { [weak self] error in
                self?.dropConnection()
                finish(EnforcerReply(status: nil, error: .notInstalled(error.localizedDescription)))
            }
            guard let enforcer = proxy as? EnforcerXPCProtocol else {
                finish(EnforcerReply(status: nil, error: .notInstalled("No connection.")))
                return
            }

            body(enforcer) { data, message in
                var reply = EnforcerReply()
                if let data {
                    if let status = try? JSONCoding.decoder.decode(EnforcerStatus.self, from: data) {
                        reply.status = status
                    } else {
                        reply.error = .badReply
                    }
                }
                if let message { reply.error = .rejected(message) }
                finish(reply)
            }
        }
    }

    private func currentConnection() -> NSXPCConnection {
        lock.lock()
        defer { lock.unlock() }
        if let connection { return connection }

        let connection = NSXPCConnection(machServiceName: EnforcerConstants.machServiceName, options: .privileged)
        connection.remoteObjectInterface = NSXPCInterface(with: EnforcerXPCProtocol.self)
        // Only talk to the real daemon signed by the same team.
        if let team = CodeSigningInfo.currentTeamID() {
            connection.setCodeSigningRequirement(
                CodeSigningInfo.requirement(teamID: team, identifiers: [EnforcerConstants.enforcerBundleID])
            )
        }
        connection.invalidationHandler = { [weak self] in self?.dropConnection() }
        connection.interruptionHandler = { [weak self] in self?.dropConnection() }
        connection.resume()
        self.connection = connection
        return connection
    }

    private func dropConnection() {
        lock.lock()
        let old = connection
        connection = nil
        lock.unlock()
        old?.invalidate()
    }
}

private final class OnceFlag: @unchecked Sendable {
    private let lock = NSLock()
    private var claimed = false

    func claim() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        if claimed { return false }
        claimed = true
        return true
    }
}
