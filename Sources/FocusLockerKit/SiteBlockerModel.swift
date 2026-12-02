import AppKit
import BlockerCore
import Combine
import Foundation

/// UI state for website blocking. Every rule lives in the root daemon;
/// this model only asks and shows the answer.
@MainActor
final class SiteBlockerModel: ObservableObject {
    enum Connection: Equatable {
        case checking
        case installed
        case notInstalled
    }

    @Published private(set) var connection: Connection = .checking
    @Published var status: EnforcerStatus?
    @Published var message: String?
    @Published var messageIsError = false
    @Published var newSiteText = ""
    @Published private(set) var isBusy = false
    /// Short note under the tap counter ("Too fast", "Too slow. Back to 0.").
    @Published private(set) var tapNote: String?

    private var tapInFlight = false
    /// DEBUG demo data: no daemon calls.
    private(set) var isDemo = false

    let client: EnforcerClient
    private var pollTimer: Timer?

    init(client: EnforcerClient = EnforcerClient()) {
        self.client = client
    }

    var domains: [String] { status?.domains ?? [] }
    /// Tap window open (1000 taps done). The daemon re-checks every action.
    var unlockIsOpen: Bool { status?.lockedActionsAllowed ?? false }
    var tap: TapStatus? { status?.tap }
    /// Installed daemon is older than this app (no tap challenge, or still has the old 24h timer).
    /// Install again.
    var daemonIsOld: Bool {
        guard let status else { return false }
        return status.tap == nil || EnforcerService.isVersion(status.daemonVersion, olderThan: EnforcerService.version)
    }
    /// Sites are being blocked right now.
    var isProtected: Bool { connection == .installed && (status?.protectionActive ?? false) }

    /// One or two words for the sidebar and Settings.
    var shortStatus: String {
        switch connection {
        case .checking: return "Checking"
        case .notInstalled: return "Not set up"
        case .installed:
            guard let status else { return "Checking" }
            if status.lockedActionsAllowed { return "Unlocked" }
            if status.pausedUntil != nil { return "Paused" }
            return status.protectionActive ? "Protected" : "Not blocking"
        }
    }

    /// Shell command the user pastes into Terminal to uninstall (needs an open window).
    var uninstallCommand: String {
        let script = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/uninstall.sh")
            .path
        return "sudo \"\(script)\""
    }

    /// Shell command the user pastes into Terminal to install.
    var installCommand: String {
        let script = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/install.sh")
            .path
        return "sudo \"\(script)\""
    }

    func startPolling() {
        guard pollTimer == nil, !isDemo else { return }
        refresh()
        pollTimer = Timer.scheduledTimer(withTimeInterval: 10, repeats: true) { [weak self] _ in
            Task { @MainActor [weak self] in self?.refresh() }
        }
    }

    func stopPolling() {
        pollTimer?.invalidate()
        pollTimer = nil
    }

    func refresh() {
        run(showSuccess: nil) { await $0.getStatus() }
    }

    func addSite() {
        let input = newSiteText
            .split(whereSeparator: { $0 == "," || $0 == " " || $0.isNewline })
            .map(String.init)
        guard !input.isEmpty else {
            show("Type a site, like youtube.com.", isError: true)
            return
        }
        #if DEBUG
        if isDemo, var status {
            let added = DomainNormalizer.normalizeList(input).valid.filter { !status.domains.contains($0) }
            status.domains = (added + status.domains)
            self.status = status
        }
        #endif
        run(showSuccess: "Added. It's blocked now.") { await $0.addDomains(input) } onSuccess: { [weak self] in
            self?.newSiteText = ""
        }
    }

    func removeSite(_ domain: String) {
        run(showSuccess: "\(domain) removed.") { await $0.removeDomain(domain) }
    }

    func lockNow() {
        run(showSuccess: "Locked again.") { await $0.lockNow() }
    }

    func pause(minutes: Int) {
        run(showSuccess: "Paused for \(LockedAction.duration(minutes)).") { await $0.pause(minutes: minutes) }
    }

    // MARK: - Tap challenge

    func startTapping() {
        tapNote = nil
        message = nil
        guard !isDemo else { return }
        Task { @MainActor in
            apply(await client.startTapChallenge(), quiet: true)
        }
    }

    /// One click on Disable. Returns true if it was sent (the button should jump).
    /// One tap at a time: the daemon hands out a new nonce with every reply.
    func tapDisable() -> Bool {
        guard !tapInFlight, let nonce = status?.tap?.nonce else { return false }
        #if DEBUG
        if isDemo, var status, var tap = status.tap {
            tap.count += 1
            status.tap = tap
            self.status = status
            return true
        }
        #endif
        tapInFlight = true
        let client = self.client
        Task { @MainActor in
            let reply = await client.tap(nonce: nonce)
            tapInFlight = false
            apply(reply, quiet: true)
            switch reply.status?.tap?.lastResult {
            case .tooFast: tapNote = "Too fast. Slow down."
            case .restarted: tapNote = "Too slow. Back to 0."
            case .unlocked: tapNote = nil
            case .counted: if tapNote == "Too fast. Slow down." { tapNote = nil }
            default: break
            }
        }
        return true
    }

    /// Quiet status check while the tap screen is open (shows idle resets).
    func refreshQuietly() {
        guard !tapInFlight, !isDemo else { return }
        Task { @MainActor in
            apply(await client.getStatus(), quiet: true)
        }
    }

    func copyUninstallCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(uninstallCommand, forType: .string)
        show("Copied. Paste it in Terminal now.", isError: false)
    }

    private func apply(_ reply: EnforcerReply, quiet: Bool) {
        if let status = reply.status {
            self.status = status
            connection = .installed
        }
        if let error = reply.error, error.isNotInstalled {
            connection = .notInstalled
            status = nil
            if !quiet { show(error.localizedDescription, isError: true) }
        }
    }

    func resume() {
        run(showSuccess: "Blocking is back on.") { await $0.resume() }
    }

    func copyInstallCommand() {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(installCommand, forType: .string)
        show("Copied. Paste it in Terminal.", isError: false)
    }

    func openTerminal() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Terminal") {
            NSWorkspace.shared.openApplication(at: url, configuration: NSWorkspace.OpenConfiguration())
        }
    }

    func show(_ text: String, isError: Bool) {
        message = text
        messageIsError = isError
    }

    func run(
        showSuccess: String?,
        _ action: @escaping @Sendable (EnforcerClient) async -> EnforcerReply,
        onSuccess: (() -> Void)? = nil
    ) {
        if isDemo {
            onSuccess?()
            if let showSuccess { show(showSuccess, isError: false) }
            return
        }
        let client = self.client
        isBusy = true
        Task { @MainActor in
            let reply = await action(client)
            isBusy = false
            if let status = reply.status {
                self.status = status
                connection = .installed
            }
            if let error = reply.error {
                if error.isNotInstalled {
                    connection = .notInstalled
                    status = nil
                    if showSuccess != nil { show(error.localizedDescription, isError: true) }
                } else {
                    show(error.localizedDescription, isError: true)
                }
            } else {
                onSuccess?()
                if let showSuccess { show(showSuccess, isError: false) }
            }
        }
    }

    #if DEBUG
    /// Demo only: change the fake vault without a daemon.
    func setDemoVault(_ vault: VaultStatus) {
        status?.vault = vault
    }

    /// Shows fixed demo data (screenshots, design review). No daemon calls.
    func applyDemo(status: EnforcerStatus?, connection: Connection, note: String? = nil) {
        isDemo = true
        self.status = status
        self.connection = connection
        tapNote = note
    }
    #endif
}
