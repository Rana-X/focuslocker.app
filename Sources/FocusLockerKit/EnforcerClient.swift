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

/// Vault reply with a secret (setup digits or timed reveal). Never stored by the app.
struct VaultSecretReply: Sendable {
    var secret: VaultSecret?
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

    func removeDomain(_ domain: String) async -> EnforcerReply {
        await call { $0.removeDomain(domain, reply: $1) }
    }

    func requestUnlock() async -> EnforcerReply {
        await call { $0.requestUnlock(reply: $1) }
    }

    func cancelUnlock() async -> EnforcerReply {
        await call { $0.cancelUnlock(reply: $1) }
    }

    func pause(minutes: Int) async -> EnforcerReply {
        await call { $0.pause(minutes: minutes, reply: $1) }
    }

    func resume() async -> EnforcerReply {
        await call { $0.resume(reply: $1) }
    }

    func startTapChallenge() async -> EnforcerReply {
        await call { $0.startTapChallenge(reply: $1) }
    }

    func tap(nonce: String) async -> EnforcerReply {
        await call { $0.tap(nonce: nonce, reply: $1) }
    }

    // MARK: Time Vault

    func vaultCreateCode(_ id: VaultEntryID) async -> EnforcerReply {
        await call { $0.vaultCreateCode(id.rawValue, reply: $1) }
    }

    func vaultSeal(_ id: VaultEntryID) async -> EnforcerReply {
        await call { $0.vaultSeal(id.rawValue, reply: $1) }
    }

    func vaultRequestReveal(_ id: VaultEntryID) async -> EnforcerReply {
        await call { $0.vaultRequestReveal(id.rawValue, reply: $1) }
    }

    func vaultCancelReveal(_ id: VaultEntryID) async -> EnforcerReply {
        await call { $0.vaultCancelReveal(id.rawValue, reply: $1) }
    }

    func vaultSetupSecret(_ id: VaultEntryID) async -> VaultSecretReply {
        await callSecret { $0.vaultSetupSecret(id.rawValue, reply: $1) }
    }

    func vaultReveal(_ id: VaultEntryID) async -> VaultSecretReply {
        await callSecret { $0.vaultReveal(id.rawValue, reply: $1) }
    }

    private func call(_ body: @escaping @Sendable (EnforcerXPCProtocol, @escaping @Sendable (Data?, String?) -> Void) -> Void) async -> EnforcerReply {
        let (data, error) = await raw(body)
        var reply = EnforcerReply(status: nil, error: error)
        if let data {
            if let status = try? JSONCoding.decoder.decode(EnforcerStatus.self, from: data) {
                reply.status = status
            } else if reply.error == nil {
                reply.error = .badReply
            }
        }
        return reply
    }

    private func callSecret(_ body: @escaping @Sendable (EnforcerXPCProtocol, @escaping @Sendable (Data?, String?) -> Void) -> Void) async -> VaultSecretReply {
        let (data, error) = await raw(body)
        var reply = VaultSecretReply(secret: nil, error: error)
        if let data {
            if let secret = try? JSONCoding.decoder.decode(VaultSecret.self, from: data) {
                reply.secret = secret
            } else if reply.error == nil {
                reply.error = .badReply
            }
        }
        return reply
    }

    private func raw(_ body: @escaping @Sendable (EnforcerXPCProtocol, @escaping @Sendable (Data?, String?) -> Void) -> Void) async -> (Data?, EnforcerClientError?) {
        await withCheckedContinuation { (continuation: CheckedContinuation<(Data?, EnforcerClientError?), Never>) in
            let once = OnceFlag()
            let finish: @Sendable (Data?, EnforcerClientError?) -> Void = { data, error in
                if once.claim() { continuation.resume(returning: (data, error)) }
            }

            let connection = currentConnection()
            let proxy = connection.remoteObjectProxyWithErrorHandler { [weak self] error in
                self?.dropConnection()
                finish(nil, .notInstalled(error.localizedDescription))
            }
            guard let enforcer = proxy as? EnforcerXPCProtocol else {
                finish(nil, .notInstalled("No connection."))
                return
            }

            body(enforcer) { data, message in
                finish(data, message.map { .rejected($0) })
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
