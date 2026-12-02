import BlockerCore
import SwiftUI

/// Which vault sheet is open. Lives in `ManagerNavigation` so demo mode can open one.
enum VaultSheet: Identifiable, Equatable {
    case lockMac
    case screenTime(VaultEntryID)
    case reveal(VaultEntryID)

    var id: String {
        switch self {
        case .lockMac: return "lock"
        case let .screenTime(entry): return "setup-\(entry.rawValue)"
        case let .reveal(entry): return "reveal-\(entry.rawValue)"
        }
    }
}

extension VaultEntryID {
    var title: String {
        switch self {
        case .macAdmin: return "Mac admin password"
        case .macScreenTime: return "Mac Screen Time code"
        case .iphoneScreenTime: return "iPhone Screen Time code"
        }
    }

    var systemImage: String {
        switch self {
        case .macAdmin: return "person.badge.key"
        case .macScreenTime: return "hourglass"
        case .iphoneScreenTime: return "iphone"
        }
    }
}

/// Time Vault: secrets you hand to the daemon instead of a friend.
struct VaultView: View {
    @ObservedObject var model: SiteBlockerModel
    @ObservedObject var navigation: ManagerNavigation

    var body: some View {
        Page {
            PageHeader(title: "Vault", subtitle: "Secrets you can't see for 24 hours.")

            if let message = model.message {
                MessageLine(text: message, isError: model.messageIsError)
            }

            switch model.connection {
            case .checking:
                EmptyView()
            case .notInstalled:
                notice("Protection is not running.", "Install it first. See the Websites tab.")
            case .installed:
                if model.vaultNeedsUpdate {
                    notice("Update protection first.", "Run the install command again. Settings has it.")
                } else {
                    VStack(alignment: .leading, spacing: 12) {
                        SectionLabel("Locked away")
                        VStack(spacing: 0) {
                            ForEach(Array(VaultEntryID.allCases.enumerated()), id: \.element) { index, id in
                                if index > 0 { Hairline() }
                                VaultRow(entry: model.vaultEntry(id), hint: hint(for: id)) {
                                    act(on: id)
                                }
                            }
                        }
                        .padding(.horizontal, Metrics.cardPadding)
                        .padding(.vertical, 4)
                        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Theme.surface))
                    }

                    VStack(alignment: .leading, spacing: 6) {
                        Text("How it works").font(Typo.bodyStrong).foregroundStyle(Theme.ink)
                        Text("Request a secret. Wait 24 hours.").bodyStyle(Theme.muted)
                        Text("It shows for 10 minutes, then hides again.").bodyStyle(Theme.muted)
                    }
                    .padding(.horizontal, 4)
                }
            }
        }
        .task(id: model.message) {
            guard let shown = model.message else { return }
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if model.message == shown {
                withAnimation(Motion.spring) { model.message = nil }
            }
        }
        .sheet(item: $navigation.vaultSheet) { sheet in
            switch sheet {
            case .lockMac:
                LockMacSheet(model: model) { navigation.vaultSheet = nil }
            case let .screenTime(id):
                ScreenTimeSetupSheet(model: model, id: id) { navigation.vaultSheet = nil }
            case let .reveal(id):
                RevealSheet(model: model, id: id) { navigation.vaultSheet = nil }
            }
        }
    }

    private func hint(for id: VaultEntryID) -> String? {
        if id == .macAdmin, model.vaultEntry(.macAdmin).phase == .notSetUp,
           model.vaultEntry(.macScreenTime).phase != .sealed {
            return "Do Mac Screen Time first."
        }
        return nil
    }

    private func act(on id: VaultEntryID) {
        switch model.vaultEntry(id).phase {
        case .notSetUp, .unsealed:
            navigation.vaultSheet = id == .macAdmin ? .lockMac : .screenTime(id)
        case .sealed:
            model.vaultRequest(id)
        case .waiting:
            model.vaultCancel(id)
        case .visible:
            navigation.vaultSheet = .reveal(id)
        }
    }

    private func notice(_ title: String, _ detail: String) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title).font(Typo.bodyStrong).foregroundStyle(Theme.ink)
            Text(detail).bodyStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .card()
    }
}

// MARK: - Row

private struct VaultRow: View {
    let entry: VaultEntryStatus
    let hint: String?
    let action: () -> Void

    var body: some View {
        TimelineView(.periodic(from: .now, by: 1)) { context in
            HStack(spacing: 16) {
                Image(systemName: entry.id.systemImage)
                    .font(.system(size: 20, weight: .medium))
                    .foregroundStyle(entry.phase == .visible ? Theme.accent : Theme.muted)
                    .frame(width: 28)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(entry.id.title).font(Typo.body).foregroundStyle(Theme.ink)
                    Text(stateText(now: context.date))
                        .font(Typo.label)
                        .foregroundStyle(entry.phase == .visible ? Theme.accent : Theme.muted)
                        .monospacedDigit()
                    if let hint {
                        Text(hint).font(Typo.label).foregroundStyle(Theme.muted)
                    }
                }
                Spacer(minLength: 12)
                if entry.phase == .visible {
                    Button(actionTitle, action: action).buttonStyle(PrimaryButtonStyle())
                } else {
                    Button(actionTitle, action: action).buttonStyle(SecondaryButtonStyle())
                }
            }
            .padding(.vertical, 14)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("\(entry.id.title). \(stateText(now: context.date)).")
        }
    }

    private func stateText(now: Date) -> String {
        switch entry.phase {
        case .notSetUp: return "Not set up"
        case .unsealed: return entry.id == .macAdmin ? "Not finished" : "Set up — digit guide"
        case .sealed: return "Sealed"
        case .waiting:
            guard let opens = entry.opensAt else { return "Waiting" }
            return "Waiting \(VaultTime.wait(until: opens, now: now))"
        case .visible:
            guard let closes = entry.closesAt else { return "Visible" }
            return "Visible for \(VaultTime.clock(until: closes, now: now))"
        }
    }

    private var actionTitle: String {
        switch entry.phase {
        case .notSetUp: return entry.id == .macAdmin ? "Lock" : "Set up"
        case .unsealed: return entry.id == .macAdmin ? "Finish" : "Continue"
        case .sealed: return "Request"
        case .waiting: return "Cancel"
        case .visible: return "Show"
        }
    }
}

// MARK: - Shared sheet frame

private struct SheetFrame<Content: View>: View {
    let onClose: () -> Void
    var closeTitle = "Not now"
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(closeTitle, action: onClose)
                .buttonStyle(QuietButtonStyle(font: Font.system(size: 17, weight: .medium)))
                .keyboardShortcut(.cancelAction)
                .padding(.bottom, 12)
                .offset(x: -8)
            VStack(alignment: .leading, spacing: 24) {
                content
            }
        }
        .padding(32)
        .frame(width: 620, alignment: .leading)
        .background(Theme.bg)
    }
}

private struct Steps: View {
    let lines: [String]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            ForEach(Array(lines.enumerated()), id: \.offset) { index, line in
                HStack(alignment: .firstTextBaseline, spacing: 12) {
                    Text("\(index + 1)")
                        .font(Typo.bodyStrong)
                        .foregroundStyle(Theme.accent)
                        .frame(width: 18, alignment: .leading)
                    Text(line).bodyStyle()
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
    }
}

// MARK: - Lock your Mac account

private struct LockMacSheet: View {
    @ObservedObject var model: SiteBlockerModel
    let onClose: () -> Void

    var body: some View {
        let unfinished = model.vaultEntry(.macAdmin).phase == .unsealed
        let command = SiteBlockerModel.lockdownCommand + (unfinished ? " --resume" : "")
        SheetFrame(onClose: onClose) {
            Text("Lock your Mac account")
                .font(Typo.title)
                .foregroundStyle(Theme.ink)
            VStack(alignment: .leading, spacing: 6) {
                Text("A hidden admin gets a random password.").bodyStyle()
                Text("You become a Standard user.").bodyStyle()
                Text("Admin again? Request it here, wait 24 hours.").bodyStyle()
            }
            if model.vaultEntry(.macScreenTime).phase != .sealed {
                Text("Do Mac Screen Time first. It's easier while you're admin.")
                    .bodyStyle(Theme.muted)
                    .fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 10) {
                Text("Paste this in Terminal:").labelStyle()
                CommandBox(command: command)
                if unfinished {
                    Text("Stopped halfway last time, so this finishes it.").labelStyle()
                } else {
                    Text("Want a test first? Add --dry-run.").labelStyle()
                }
            }
            HStack(spacing: 12) {
                Button("Open Terminal") { model.openTerminal() }
                    .buttonStyle(SecondaryButtonStyle(fullWidth: true, height: Metrics.bigButtonHeight))
                Button("Copy command") { model.copyLockdownCommand(resume: unfinished) }
                    .buttonStyle(PrimaryButtonStyle(fullWidth: true, height: Metrics.bigButtonHeight))
            }
        }
    }
}

// MARK: - Screen Time setup + digit guide

private struct ScreenTimeSetupSheet: View {
    enum Step: Equatable {
        case intro
        /// `pass` 1 = enter, 2 = confirm. `digit` 0...3.
        case guide(pass: Int, digit: Int)
        case finish
    }

    @ObservedObject var model: SiteBlockerModel
    let id: VaultEntryID
    let onClose: () -> Void

    @State private var step: Step = .intro
    /// Held only while this sheet is open.
    @State private var code: String?
    @State private var working = false

    var body: some View {
        SheetFrame(onClose: close, closeTitle: step == .intro ? "Not now" : "Close") {
            switch step {
            case .intro: intro
            case let .guide(pass, digit): guide(pass: pass, digit: digit)
            case .finish: finish
            }
        }
        .task {
            // Already made, not sealed: go straight to the digits.
            if model.vaultEntry(id).phase == .unsealed, code == nil {
                await loadExisting()
            }
        }
        .onDisappear { code = nil }
    }

    private var isMac: Bool { id == .macScreenTime }

    @ViewBuilder private var intro: some View {
        Text(isMac ? "Set up Mac Screen Time" : "Set up iPhone Screen Time")
            .font(Typo.title)
            .foregroundStyle(Theme.ink)
        if isMac {
            Steps(lines: [
                "Open System Settings, then Screen Time.",
                "Scroll down. Turn on \"Lock Screen Time Settings\".",
                "If asked, pick \"Allow this user to administer this computer\".",
                "When it asks for a passcode, come back here."
            ])
        } else {
            Steps(lines: [
                "On your iPhone: Settings, then Screen Time.",
                "Tap \"Lock Screen Time Settings\". Newer iOS: inside \"Passcode & Management\".",
                "When it asks for a passcode, come back here."
            ])
            Text("Honest note: iPhone can reset this code with your Apple Account password.")
                .bodyStyle(Theme.muted)
                .fixedSize(horizontal: false, vertical: true)
        }
        Text("You'll see your code one digit at a time.").bodyStyle(Theme.muted)
        Button(working ? "Making it…" : "Make my code") { Task { await makeNew() } }
            .buttonStyle(PrimaryButtonStyle(fullWidth: true, height: Metrics.bigButtonHeight))
            .disabled(working)
    }

    @ViewBuilder private func guide(pass: Int, digit: Int) -> some View {
        let digits = Array(code ?? "")
        let total = max(digits.count, 1)
        ThinProgress(value: Double((pass - 1) * total + digit + 1) / Double(total * 2))
        Text(pass == 1 ? "Type it" : "Again, to confirm").labelStyle()
        Text("Type digit \(digit + 1) of \(total)")
            .font(Typo.title)
            .foregroundStyle(Theme.ink)
        Text(verbatim: digit < digits.count ? String(digits[digit]) : "–")
            .font(Font.system(size: 120, weight: .light, design: .monospaced))
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, alignment: .center)
            .padding(.vertical, 8)
            .accessibilityLabel(digit < digits.count ? "Digit \(String(digits[digit]))" : "No digit")
            .id("\(pass)-\(digit)")
            .transition(.opacity)
        HStack(spacing: 12) {
            Button("Start over") { withAnimation(Motion.spring) { step = .guide(pass: 1, digit: 0) } }
                .buttonStyle(SecondaryButtonStyle(fullWidth: true, height: Metrics.bigButtonHeight))
            Button(nextTitle(pass: pass, digit: digit, total: total)) {
                withAnimation(Motion.spring) { step = next(pass: pass, digit: digit, total: total) }
            }
            .buttonStyle(PrimaryButtonStyle(fullWidth: true, height: Metrics.bigButtonHeight))
            .keyboardShortcut(.defaultAction)
        }
    }

    @ViewBuilder private var finish: some View {
        Text("Did Screen Time take it?")
            .font(Typo.title)
            .foregroundStyle(Theme.ink)
        Text("Yes? Seal it. After that, it takes 24 hours to see.").bodyStyle(Theme.muted)
        Button("Done, seal it") {
            model.vaultSeal(id)
            close()
        }
        .buttonStyle(PrimaryButtonStyle(fullWidth: true, height: Metrics.bigButtonHeight))
        HStack(spacing: 12) {
            Button("Show digits again") { withAnimation(Motion.spring) { step = .guide(pass: 1, digit: 0) } }
                .buttonStyle(SecondaryButtonStyle(fullWidth: true, height: Metrics.bigButtonHeight))
            Button(working ? "Making it…" : "Make a new code") { Task { await makeNew() } }
                .buttonStyle(SecondaryButtonStyle(fullWidth: true, height: Metrics.bigButtonHeight))
                .disabled(working)
        }
    }

    private func nextTitle(pass: Int, digit: Int, total: Int) -> String {
        guard digit == total - 1 else { return "Next" }
        return pass == 1 ? "Now confirm" : "Done typing"
    }

    private func next(pass: Int, digit: Int, total: Int) -> Step {
        if digit < total - 1 { return .guide(pass: pass, digit: digit + 1) }
        return pass == 1 ? .guide(pass: 2, digit: 0) : .finish
    }

    private func makeNew() async {
        working = true
        defer { working = false }
        if let made = await model.vaultMakeCode(id) {
            code = made
            withAnimation(Motion.spring) { step = .guide(pass: 1, digit: 0) }
        }
    }

    private func loadExisting() async {
        if let existing = await model.vaultSetupCode(id) {
            code = existing
            step = .guide(pass: 1, digit: 0)
        }
    }

    private func close() {
        code = nil
        onClose()
    }
}

// MARK: - Reveal

private struct RevealSheet: View {
    @ObservedObject var model: SiteBlockerModel
    let id: VaultEntryID
    let onClose: () -> Void

    /// Held only while this sheet is open; gone when it hides.
    @State private var secret: VaultSecret?
    @State private var loading = true

    var body: some View {
        SheetFrame(onClose: hide, closeTitle: "Hide") {
            Text(id.title)
                .font(Typo.title)
                .foregroundStyle(Theme.ink)
            if let secret, let until = secret.visibleUntil {
                TimelineView(.periodic(from: .now, by: 1)) { context in
                    VStack(alignment: .leading, spacing: 20) {
                        Text(verbatim: Self.spaced(secret.secret))
                            .font(Font.system(size: secret.secret.count > 8 ? 40 : 88, weight: .regular, design: .monospaced))
                            .foregroundStyle(Theme.ink)
                            .textSelection(.enabled)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .accessibilityLabel(secret.secret.map(String.init).joined(separator: " "))
                        if id == .macAdmin {
                            Text("Type it without spaces. All capitals.").bodyStyle(Theme.muted)
                        }
                        Text("Hides in \(VaultTime.clock(until: until, now: context.date))")
                            .font(Typo.bodyStrong)
                            .foregroundStyle(Theme.accent)
                            .monospacedDigit()
                    }
                    .onChange(of: context.date >= until) { expired in
                        if expired { hide() }
                    }
                }
                Button("Done, seal it again") {
                    model.vaultCancel(id)
                    hide()
                }
                .buttonStyle(SecondaryButtonStyle(fullWidth: true, height: Metrics.bigButtonHeight))
            } else if loading {
                Text("Opening…").bodyStyle(Theme.muted)
            } else {
                Text("Not open right now.").bodyStyle(Theme.muted)
            }
        }
        .task {
            secret = await model.vaultReveal(id)
            loading = false
        }
        .onDisappear { secret = nil }
    }

    /// "K7MP Q2XR 9TBW …" for long passwords. Short codes stay as is.
    static func spaced(_ text: String) -> String {
        guard text.count > 8 else { return text }
        var groups: [String] = []
        var current = ""
        for character in text {
            current.append(character)
            if current.count == 4 {
                groups.append(current)
                current = ""
            }
        }
        if !current.isEmpty { groups.append(current) }
        return groups.joined(separator: " ")
    }

    private func hide() {
        secret = nil
        onClose()
    }
}
