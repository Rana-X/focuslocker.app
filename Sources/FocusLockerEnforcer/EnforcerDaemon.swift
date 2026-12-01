import BlockerCore
import Foundation
import OSLog

let enforcerLog = Logger(subsystem: EnforcerConstants.label, category: "daemon")

/// Root daemon: owns the state, re-applies blocks every 30s and whenever a watched file changes,
/// and answers the app over XPC. All work happens on one serial queue.
final class EnforcerDaemon: NSObject, NSXPCListenerDelegate, @unchecked Sendable {
    let queue = DispatchQueue(label: "com.focuslocker.enforcer.queue")

    private let paths: EnforcementPaths
    private let service: EnforcerService
    private let vault: VaultService
    private let engine: EnforcementEngine
    private let listener: NSXPCListener
    private let clientRequirement: String?
    private var timer: DispatchSourceTimer?
    private var watchers: [PathWatcher] = []
    private var reconcilePending = false
    private var lastEnforcementActive: Bool?

    init(paths: EnforcementPaths = .system) {
        self.paths = paths
        self.service = EnforcerService(store: EnforcerStateStore(url: paths.stateURL))
        self.vault = VaultService(store: VaultStore(url: paths.vaultURL))
        self.engine = EnforcementEngine(paths: paths)
        self.listener = NSXPCListener(machServiceName: EnforcerConstants.machServiceName)
        if let team = CodeSigningInfo.currentTeamID() {
            clientRequirement = CodeSigningInfo.requirement(
                teamID: team,
                identifiers: [EnforcerConstants.appBundleID, EnforcerConstants.enforcerBundleID]
            )
        } else {
            clientRequirement = nil
        }
        super.init()
    }

    func start() {
        if clientRequirement == nil {
            enforcerLog.warning("Daemon is not team-signed; XPC clients are not code-sign checked")
        }
        listener.delegate = self
        listener.resume()

        queue.sync { reconcile(reason: "startup") }

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + EnforcerConstants.reapplyInterval, repeating: EnforcerConstants.reapplyInterval, leeway: .seconds(2))
        timer.setEventHandler { [weak self] in self?.reconcile(reason: "timer") }
        timer.resume()
        self.timer = timer

        let watchedPaths = [
            paths.hostsURL.path,
            paths.hostsURL.deletingLastPathComponent().path,
            paths.managedPreferencesURL.path,
            paths.firefoxPoliciesURL.deletingLastPathComponent().path,
            EnforcerConstants.launchDaemonPlistPath
        ]
        watchers = watchedPaths.map { path in
            PathWatcher(path: path, queue: queue) { [weak self] in self?.scheduleReconcile() }
        }
        queue.sync { watchers.forEach { $0.arm() } }
        enforcerLog.info("Enforcer started")
    }

    // MARK: - Reconcile

    private func scheduleReconcile() {
        guard !reconcilePending else { return }
        reconcilePending = true
        queue.asyncAfter(deadline: .now() + 0.4) { [weak self] in
            guard let self else { return }
            self.reconcilePending = false
            self.reconcile(reason: "file change")
        }
    }

    /// Must run on `queue`.
    private func reconcile(reason: String) {
        service.refresh()
        vault.refresh()
        let active = service.enforcementActive
        let report = active ? engine.apply(domains: service.state.domains) : engine.teardown()
        service.lastAppliedAt = Date()
        service.lastErrors = report.errors

        if report.changedAnything {
            enforcerLog.notice("Restored blocks (\(reason, privacy: .public)): hosts=\(report.hostsChanged) files=\(report.changedPolicyFiles.count)")
        }
        for error in report.errors {
            enforcerLog.error("\(error, privacy: .public)")
        }
        if lastEnforcementActive != active {
            enforcerLog.notice("Enforcement \(active ? "ON" : "OFF", privacy: .public)")
            lastEnforcementActive = active
        }

        if !service.uninstallInProgress {
            healLaunchDaemonPlist()
        }
        watchers.forEach { $0.arm() }
    }

    /// If someone deletes or edits our LaunchDaemon plist, put it back so we start again at boot.
    private func healLaunchDaemonPlist() {
        guard getuid() == 0 else { return }
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath().path
        guard executable == EnforcerConstants.installedBinaryPath else { return }
        guard let expected = try? LaunchDaemonPlist.data() else { return }

        let url = URL(fileURLWithPath: EnforcerConstants.launchDaemonPlistPath)
        if let current = try? Data(contentsOf: url),
           let currentDict = try? PropertyListSerialization.propertyList(from: current, format: nil) as? NSDictionary,
           currentDict.isEqual(to: LaunchDaemonPlist.dictionary()) {
            return
        }
        do {
            try expected.write(to: url, options: .atomic)
            try FileManager.default.setAttributes(
                [.posixPermissions: 0o644, .ownerAccountID: 0, .groupOwnerAccountID: 0],
                ofItemAtPath: url.path
            )
            enforcerLog.notice("Restored LaunchDaemon plist")
        } catch {
            enforcerLog.error("Could not restore LaunchDaemon plist: \(error.localizedDescription, privacy: .public)")
        }
    }

    // MARK: - XPC

    func listener(_ listener: NSXPCListener, shouldAcceptNewConnection newConnection: NSXPCConnection) -> Bool {
        if let clientRequirement {
            newConnection.setCodeSigningRequirement(clientRequirement)
        }
        newConnection.exportedInterface = NSXPCInterface(with: EnforcerXPCProtocol.self)
        // Root-only vault calls (lockdown script) are decided by the caller's effective uid.
        // The app runs as the user, so it can never make them.
        let caller: VaultCaller = newConnection.effectiveUserIdentifier == 0 ? .root : .user
        newConnection.exportedObject = EnforcerXPCHandler(daemon: self, caller: caller)
        newConnection.resume()
        return true
    }

    /// Runs a command on the queue, re-applies (unless `reconcileAfter` is false), and replies with fresh status.
    /// Taps skip the re-apply: they never change what is blocked, and there can be 1000 of them.
    func perform(
        reconcileAfter: Bool = true,
        _ action: @escaping @Sendable (EnforcerService) throws -> Void,
        reply: @escaping @Sendable (Data?, String?) -> Void
    ) {
        queue.async { [self] in
            var errorMessage: String?
            do {
                try action(service)
            } catch {
                errorMessage = error.localizedDescription
            }
            if reconcileAfter {
                reconcile(reason: "command")
            }
            reply(statusData(), errorMessage)
        }
    }

    /// Must run on `queue`.
    private func statusData() -> Data? {
        var status = service.status()
        status.vault = vault.status()
        return try? JSONCoding.encoder.encode(status)
    }

    /// Vault command that changes nothing on disk outside the vault. Replies with status.
    func performVault(
        _ what: String,
        _ action: @escaping @Sendable (VaultService) throws -> Void,
        reply: @escaping @Sendable (Data?, String?) -> Void
    ) {
        queue.async { [self] in
            var errorMessage: String?
            do {
                try action(vault)
                enforcerLog.notice("Vault: \(what, privacy: .public)")
            } catch {
                errorMessage = error.localizedDescription
                enforcerLog.notice("Vault refused: \(what, privacy: .public)")
            }
            reply(statusData(), errorMessage)
        }
    }

    /// Vault command that hands out a secret. Replies with `VaultSecret` JSON. Never logs the secret.
    func performVaultSecret(
        _ what: String,
        _ action: @escaping @Sendable (VaultService) throws -> VaultSecret,
        reply: @escaping @Sendable (Data?, String?) -> Void
    ) {
        queue.async { [self] in
            do {
                let secret = try action(vault)
                enforcerLog.notice("Vault: \(what, privacy: .public)")
                reply(try JSONCoding.encoder.encode(secret), nil)
            } catch {
                enforcerLog.notice("Vault refused: \(what, privacy: .public)")
                reply(nil, error.localizedDescription)
            }
        }
    }
}

final class EnforcerXPCHandler: NSObject, EnforcerXPCProtocol {
    private let daemon: EnforcerDaemon
    private let caller: VaultCaller

    init(daemon: EnforcerDaemon, caller: VaultCaller) {
        self.daemon = daemon
        self.caller = caller
    }

    func getStatus(reply: @escaping @Sendable (Data?, String?) -> Void) {
        daemon.perform({ _ in }, reply: reply)
    }

    func addDomains(_ domains: [String], reply: @escaping @Sendable (Data?, String?) -> Void) {
        daemon.perform({ try $0.addDomains(domains) }, reply: reply)
    }

    func removeDomain(_ domain: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        daemon.perform({ try $0.removeDomain(domain) }, reply: reply)
    }

    func requestUnlock(reply: @escaping @Sendable (Data?, String?) -> Void) {
        daemon.perform({ try $0.requestUnlock() }, reply: reply)
    }

    func cancelUnlock(reply: @escaping @Sendable (Data?, String?) -> Void) {
        daemon.perform({ try $0.cancelUnlock() }, reply: reply)
    }

    func pause(minutes: Int, reply: @escaping @Sendable (Data?, String?) -> Void) {
        daemon.perform({ try $0.pause(minutes: minutes) }, reply: reply)
    }

    func resume(reply: @escaping @Sendable (Data?, String?) -> Void) {
        daemon.perform({ try $0.resume() }, reply: reply)
    }

    func authorizeUninstall(reply: @escaping @Sendable (Data?, String?) -> Void) {
        daemon.perform({ try $0.authorizeUninstall() }, reply: reply)
    }

    func startTapChallenge(reply: @escaping @Sendable (Data?, String?) -> Void) {
        daemon.perform(reconcileAfter: false, { $0.startTapChallenge() }, reply: reply)
    }

    func tap(nonce: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        daemon.perform(reconcileAfter: false, { $0.tap(nonce: nonce) }, reply: reply)
    }

    // MARK: Time Vault

    func vaultCreateCode(_ entry: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        daemon.performVault("create code \(entry)", { try $0.createCode(VaultService.entryID(entry)) }, reply: reply)
    }

    func vaultSetupSecret(_ entry: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        daemon.performVaultSecret("setup view \(entry)", { try $0.setupSecret(VaultService.entryID(entry)) }, reply: reply)
    }

    func vaultSeal(_ entry: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        let caller = self.caller
        daemon.performVault("seal \(entry)", { try $0.seal(VaultService.entryID(entry), caller: caller) }, reply: reply)
    }

    func vaultRequestReveal(_ entry: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        daemon.performVault("request \(entry)", { try $0.requestReveal(VaultService.entryID(entry)) }, reply: reply)
    }

    func vaultCancelReveal(_ entry: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        daemon.performVault("cancel \(entry)", { try $0.cancelReveal(VaultService.entryID(entry)) }, reply: reply)
    }

    func vaultReveal(_ entry: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        daemon.performVaultSecret("reveal \(entry)", { try $0.reveal(VaultService.entryID(entry)) }, reply: reply)
    }

    func vaultRaiseDelay(hours: Int, reply: @escaping @Sendable (Data?, String?) -> Void) {
        daemon.performVault("raise delay to \(hours)h", { try $0.raiseDelay(to: TimeInterval(hours) * 3600) }, reply: reply)
    }

    func vaultCreateAdminSecret(reply: @escaping @Sendable (Data?, String?) -> Void) {
        let caller = self.caller
        daemon.performVaultSecret("create admin password", { try $0.createAdminSecret(caller: caller) }, reply: reply)
    }

    func vaultReadAdminSecret(reply: @escaping @Sendable (Data?, String?) -> Void) {
        let caller = self.caller
        daemon.performVaultSecret("read admin password (root)", { try $0.adminSecret(caller: caller) }, reply: reply)
    }

    func vaultCheckAdminSecret(_ secret: String, reply: @escaping @Sendable (Data?, String?) -> Void) {
        let caller = self.caller
        daemon.performVault("check admin password", { service in
            guard try service.adminSecretMatches(secret, caller: caller) else {
                throw VaultError.adminMismatch
            }
        }, reply: reply)
    }
}

/// Watches a file or folder with a kqueue vnode source. Re-opens after delete/rename.
final class PathWatcher: @unchecked Sendable {
    private let path: String
    private let queue: DispatchQueue
    private let onChange: @Sendable () -> Void
    private var source: DispatchSourceFileSystemObject?

    init(path: String, queue: DispatchQueue, onChange: @escaping @Sendable () -> Void) {
        self.path = path
        self.queue = queue
        self.onChange = onChange
    }

    /// Must run on `queue`. No-op if already armed.
    func arm() {
        guard source == nil else { return }
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return }

        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: [.write, .extend, .delete, .rename, .attrib, .revoke],
            queue: queue
        )
        source.setEventHandler { [weak self] in
            guard let self, let source = self.source else { return }
            let events = source.data
            if events.contains(.delete) || events.contains(.rename) || events.contains(.revoke) {
                source.cancel()
                self.source = nil
            }
            self.onChange()
        }
        source.setCancelHandler {
            close(descriptor)
        }
        self.source = source
        source.resume()
    }
}
