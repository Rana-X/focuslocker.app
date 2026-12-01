import BlockerCore
import SwiftUI

/// Website blocking screen. Big text, short labels.
struct SiteBlockerView: View {
    @ObservedObject var model: SiteBlockerModel

    @State private var pendingAction: LockedAction?
    @State private var showingPasscodeSheet = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                StatusCard(model: model)

                if let message = model.message {
                    Text(message)
                        .font(.title3.weight(.semibold))
                        .foregroundStyle(model.messageIsError ? Color.red : Color.green)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if model.connection == .installed, let status = model.status {
                    AddSiteCard(model: model)
                    SiteListCard(domains: status.domains, unlockOpen: model.unlockIsOpen) { domain in
                        pendingAction = .remove(domain)
                    }
                    UnlockTimerCard(status: status, model: model)
                    FriendPasscodeCard(status: status) { showingPasscodeSheet = true }
                    PauseCard(status: status, model: model) { minutes in
                        pendingAction = .pause(minutes)
                    }
                }
            }
            .padding(24)
        }
        .onAppear { model.startPolling() }
        .onDisappear { model.stopPolling() }
        .sheet(item: $pendingAction) { action in
            LockedActionSheet(
                action: action,
                unlockOpen: model.unlockIsOpen,
                passcodeSet: model.status?.passcodeSet ?? false
            ) { passcode in
                switch action {
                case let .remove(domain):
                    model.removeSite(domain, passcode: passcode)
                case let .pause(minutes):
                    model.pause(minutes: minutes, passcode: passcode)
                }
                pendingAction = nil
            } onCancel: {
                pendingAction = nil
            }
        }
        .sheet(isPresented: $showingPasscodeSheet) {
            SetPasscodeSheet(
                hasPasscode: model.status?.passcodeSet ?? false,
                unlockOpen: model.unlockIsOpen
            ) { newPasscode, currentPasscode in
                model.setPasscode(newPasscode, currentPasscode: currentPasscode)
                showingPasscodeSheet = false
            } onCancel: {
                showingPasscodeSheet = false
            }
        }
    }
}

enum LockedAction: Identifiable {
    case remove(String)
    case pause(Int)

    var id: String {
        switch self {
        case let .remove(domain): return "remove-\(domain)"
        case let .pause(minutes): return "pause-\(minutes)"
        }
    }

    var title: String {
        switch self {
        case let .remove(domain): return "Unblock \(domain)?"
        case let .pause(minutes): return "Pause for \(minutes) min?"
        }
    }
}

// MARK: - Cards

private struct Card<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            content
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(
            RoundedRectangle(cornerRadius: 14, style: .continuous)
                .fill(Color(nsColor: .controlBackgroundColor))
        )
    }
}

private struct StatusCard: View {
    @ObservedObject var model: SiteBlockerModel

    var body: some View {
        Card {
            switch model.connection {
            case .checking:
                HStack(spacing: 12) {
                    ProgressView()
                    Text("Checking…").font(.title2.weight(.semibold))
                }
            case .installed:
                if let status = model.status, status.protectionActive {
                    Label("Protected", systemImage: "checkmark.shield.fill")
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(.green)
                    Text("\(status.domains.count) sites blocked in every browser.")
                        .font(.title3)
                } else if let paused = model.status?.pausedUntil {
                    Label("Paused", systemImage: "pause.circle.fill")
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(.orange)
                    Text("Back on at \(paused.formatted(date: .omitted, time: .shortened)).")
                        .font(.title3)
                    Button("Turn blocking back on") { model.resume() }
                        .controlSize(.large)
                        .buttonStyle(.borderedProminent)
                } else {
                    Label("Not blocking", systemImage: "exclamationmark.shield.fill")
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(.orange)
                    Text("Add a site below.").font(.title3)
                }
                if let errors = model.status?.lastErrors, !errors.isEmpty {
                    Text(errors.joined(separator: "\n"))
                        .font(.callout)
                        .foregroundStyle(.red)
                }
            case .notInstalled:
                Label("Not installed", systemImage: "xmark.shield.fill")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(.red)
                Text("Install once. It needs your Mac password.")
                    .font(.title3)
                VStack(alignment: .leading, spacing: 8) {
                    Text("1. Click **Copy command**.")
                    Text("2. Click **Open Terminal**. Paste. Press Return.")
                    Text("3. Type your Mac password. Press Return.")
                    Text("4. Come back. Click **Check again**.")
                }
                .font(.title3)
                Text(model.installCommand)
                    .font(.system(.body, design: .monospaced))
                    .textSelection(.enabled)
                    .padding(8)
                    .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
                HStack(spacing: 10) {
                    Button("Copy command") { model.copyInstallCommand() }
                        .buttonStyle(.borderedProminent)
                    Button("Open Terminal") { model.openTerminal() }
                    Button("Check again") { model.refresh() }
                }
                .controlSize(.large)
            }
        }
    }
}

private struct AddSiteCard: View {
    @ObservedObject var model: SiteBlockerModel

    var body: some View {
        Card {
            Text("Block a site").font(.title2.weight(.bold))
            Text("Adding is always free.").font(.title3).foregroundStyle(.secondary)
            HStack(spacing: 10) {
                TextField("example.com", text: $model.newSiteText)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
                    .onSubmit { model.addSite() }
                Button("Block") { model.addSite() }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                    .controlSize(.large)
                    .disabled(model.isBusy)
            }
        }
    }
}

private struct SiteListCard: View {
    let domains: [String]
    let unlockOpen: Bool
    let onRemove: (String) -> Void

    var body: some View {
        Card {
            Text("Blocked sites").font(.title2.weight(.bold))
            if domains.isEmpty {
                Text("None yet.").font(.title3).foregroundStyle(.secondary)
            }
            ForEach(domains, id: \.self) { domain in
                HStack {
                    Image(systemName: "nosign")
                        .foregroundStyle(.red)
                    Text(domain).font(.title3.weight(.medium))
                    Spacer()
                    Button {
                        onRemove(domain)
                    } label: {
                        Label("Remove", systemImage: unlockOpen ? "lock.open" : "lock.fill")
                    }
                    .controlSize(.large)
                }
                .padding(.vertical, 2)
                Divider()
            }
        }
    }
}

private struct UnlockTimerCard: View {
    let status: EnforcerStatus
    @ObservedObject var model: SiteBlockerModel

    var body: some View {
        Card {
            Text("24-hour unlock").font(.title2.weight(.bold))
            switch status.unlockState {
            case .none:
                Text("Want to remove a site? Start the timer. Wait 24 hours.")
                    .font(.title3)
                Button("Start 24-hour timer") { model.requestUnlock() }
                    .controlSize(.large)
            case .waiting:
                if let opensAt = status.unlockOpensAt {
                    Text("Opens \(opensAt.formatted(date: .abbreviated, time: .shortened)).")
                        .font(.title3.weight(.semibold))
                    Text(opensAt, style: .relative).font(.title3).foregroundStyle(.secondary)
                }
                Button("Stop timer") { model.cancelUnlock() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            case .open:
                Text("Unlocked now. You can remove sites.")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.orange)
                if let closesAt = status.unlockClosesAt {
                    Text("Locks again at \(closesAt.formatted(date: .omitted, time: .shortened)).")
                        .font(.title3)
                }
                Button("Lock again now") { model.cancelUnlock() }
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
        }
    }
}

private struct FriendPasscodeCard: View {
    let status: EnforcerStatus
    let onSet: () -> Void

    var body: some View {
        Card {
            Text("Friend passcode").font(.title2.weight(.bold))
            if status.passcodeSet {
                Label("Set. Only your friend knows it.", systemImage: "checkmark.circle.fill")
                    .font(.title3)
                    .foregroundStyle(.green)
                Button("Change passcode", action: onSet)
                    .controlSize(.large)
            } else {
                Text("Not set. Hand the Mac to a friend. They type it. Don't watch.")
                    .font(.title3)
                Button("Friend: set passcode", action: onSet)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
            }
            if let lockedUntil = status.passcodeLockedUntil {
                Text("Too many wrong tries. Wait until \(lockedUntil.formatted(date: .omitted, time: .shortened)).")
                    .font(.title3)
                    .foregroundStyle(.red)
            }
        }
    }
}

private struct PauseCard: View {
    let status: EnforcerStatus
    @ObservedObject var model: SiteBlockerModel
    let onPause: (Int) -> Void

    var body: some View {
        Card {
            Text("Pause").font(.title2.weight(.bold))
            Text("Needs the friend passcode or the 24-hour timer.")
                .font(.title3)
                .foregroundStyle(.secondary)
            HStack(spacing: 10) {
                Button("15 min") { onPause(15) }
                Button("1 hour") { onPause(60) }
            }
            .controlSize(.large)
            .disabled(status.pausedUntil != nil)
        }
    }
}

// MARK: - Sheets

private struct LockedActionSheet: View {
    let action: LockedAction
    let unlockOpen: Bool
    let passcodeSet: Bool
    let onConfirm: (String) -> Void
    let onCancel: () -> Void

    @State private var passcode = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(action.title).font(.title.weight(.bold))
            if unlockOpen {
                Text("The 24-hour timer is done. No passcode needed.")
                    .font(.title3)
            } else if passcodeSet {
                Text("Friend types the passcode.").font(.title3)
                SecureField("Friend passcode", text: $passcode)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
                    .onSubmit { onConfirm(passcode) }
                Text("No friend nearby? Cancel. Start the 24-hour timer.")
                    .font(.body)
                    .foregroundStyle(.secondary)
            } else {
                Text("Locked. No friend passcode is set.").font(.title3)
                Text("Start the 24-hour timer first.").font(.title3)
            }
            HStack {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if unlockOpen || passcodeSet {
                    Button("Confirm") { onConfirm(passcode) }
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                }
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 440)
    }
}

private struct SetPasscodeSheet: View {
    let hasPasscode: Bool
    let unlockOpen: Bool
    let onSave: (String, String) -> Void
    let onCancel: () -> Void

    @State private var current = ""
    @State private var newPasscode = ""
    @State private var confirm = ""

    private var mismatch: Bool { !confirm.isEmpty && confirm != newPasscode }
    private var canSave: Bool {
        newPasscode.count >= PasscodeHasher.minimumLength && newPasscode == confirm
            && (!hasPasscode || unlockOpen || !current.isEmpty)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(hasPasscode ? "Change passcode" : "Friend: set passcode")
                .font(.title.weight(.bold))
            Text("Friend only. Use \(PasscodeHasher.minimumLength)+ characters. Don't tell.")
                .font(.title3)

            if hasPasscode && !unlockOpen {
                SecureField("Current passcode", text: $current)
                    .textFieldStyle(.roundedBorder)
                    .font(.title3)
            }
            SecureField("New passcode", text: $newPasscode)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
            SecureField("Type it again", text: $confirm)
                .textFieldStyle(.roundedBorder)
                .font(.title3)
            if mismatch {
                Text("They don't match.").foregroundStyle(.red).font(.title3)
            }
            HStack {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                Button("Save") { onSave(newPasscode, current) }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!canSave)
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 440)
    }
}
