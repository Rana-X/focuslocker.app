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
    @Published private(set) var status: EnforcerStatus?
    @Published var message: String?
    @Published var messageIsError = false
    @Published var newSiteText = ""
    @Published private(set) var isBusy = false

    private let client: EnforcerClient
    private var pollTimer: Timer?

    init(client: EnforcerClient = EnforcerClient()) {
        self.client = client
    }

    var domains: [String] { status?.domains ?? [] }
    var unlockIsOpen: Bool { status?.unlockState == .open }

    /// Shell command the user pastes into Terminal to install.
    var installCommand: String {
        let script = Bundle.main.bundleURL
            .appendingPathComponent("Contents/Resources/install.sh")
            .path
        return "sudo \"\(script)\""
    }

    func startPolling() {
        guard pollTimer == nil else { return }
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
            show("Type a website, like youtube.com.", isError: true)
            return
        }
        run(showSuccess: "Blocked.") { await $0.addDomains(input) } onSuccess: { [weak self] in
            self?.newSiteText = ""
        }
    }

    func removeSite(_ domain: String, passcode: String) {
        run(showSuccess: "\(domain) removed.") { await $0.removeDomain(domain, passcode: passcode) }
    }

    func setPasscode(_ newPasscode: String, currentPasscode: String) {
        run(showSuccess: "Friend passcode saved.") { await $0.setPasscode(newPasscode, currentPasscode: currentPasscode) }
    }

    func requestUnlock() {
        run(showSuccess: "Timer started. Unlock opens in 24 hours.") { await $0.requestUnlock() }
    }

    func cancelUnlock() {
        run(showSuccess: "Timer stopped. Still locked.") { await $0.cancelUnlock() }
    }

    func pause(minutes: Int, passcode: String) {
        run(showSuccess: "Paused for \(minutes) minutes.") { await $0.pause(minutes: minutes, passcode: passcode) }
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

    private func show(_ text: String, isError: Bool) {
        message = text
        messageIsError = isError
    }

    private func run(
        showSuccess: String?,
        _ action: @escaping @Sendable (EnforcerClient) async -> EnforcerReply,
        onSuccess: (() -> Void)? = nil
    ) {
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
}
