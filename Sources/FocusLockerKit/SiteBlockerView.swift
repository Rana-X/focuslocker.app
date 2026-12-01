import BlockerCore
import SwiftUI

/// Website blocking screen. Big text, short labels.
struct SiteBlockerView: View {
    @ObservedObject var model: SiteBlockerModel

    @State private var pendingAction: LockedAction?
    @State private var showingTapChallenge = false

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
                    if model.daemonIsOld {
                        OldDaemonCard(model: model)
                    }
                    AddSiteCard(model: model)
                    UnlockCard(status: status, model: model) { showingTapChallenge = true }
                    SiteListCard(domains: status.domains, unlockOpen: model.unlockIsOpen) { domain in
                        pendingAction = .remove(domain)
                    }
                    PauseCard(status: status) { minutes in
                        pendingAction = .pause(minutes)
                    }
                    UnlockTimerCard(status: status, model: model)
                }
            }
            .padding(24)
        }
        .onAppear { model.startPolling() }
        .onDisappear { model.stopPolling() }
        .sheet(item: $pendingAction) { action in
            LockedActionSheet(action: action, unlockOpen: model.unlockIsOpen) {
                switch action {
                case let .remove(domain):
                    model.removeSite(domain)
                case let .pause(minutes):
                    model.pause(minutes: minutes)
                }
                pendingAction = nil
            } onStartTapping: {
                pendingAction = nil
                // Let the first sheet close before opening the next.
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { showingTapChallenge = true }
            } onCancel: {
                pendingAction = nil
            }
        }
        .sheet(isPresented: $showingTapChallenge) {
            TapChallengeSheet(model: model) { showingTapChallenge = false }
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

private struct OldDaemonCard: View {
    @ObservedObject var model: SiteBlockerModel

    var body: some View {
        Card {
            Text("Update needed").font(.title2.weight(.bold)).foregroundStyle(.orange)
            Text("Protection is an old version. Run the install again.").font(.title3)
            Text(model.installCommand)
                .font(.system(.body, design: .monospaced))
                .textSelection(.enabled)
            Button("Copy command") { model.copyInstallCommand() }
                .controlSize(.large)
        }
    }
}

/// Main way to unlock: tap Disable 1000 times.
private struct UnlockCard: View {
    let status: EnforcerStatus
    @ObservedObject var model: SiteBlockerModel
    let onStartTapping: () -> Void

    var body: some View {
        Card {
            if let closesAt = status.tap?.windowClosesAt {
                Label("Unlocked", systemImage: "lock.open.fill")
                    .font(.largeTitle.weight(.bold))
                    .foregroundStyle(.orange)
                Text("One action. Remove a site, pause, or uninstall.")
                    .font(.title3.weight(.semibold))
                HStack(spacing: 6) {
                    Text("Locks in").font(.title3)
                    Text(closesAt, style: .timer).font(.title3.monospacedDigit().weight(.bold))
                }
                Text("Uninstall: copy, paste in Terminal.").font(.title3)
                HStack(spacing: 10) {
                    Button("Copy uninstall command") { model.copyUninstallCommand() }
                    Button("Lock now") { model.cancelUnlock() }
                        .buttonStyle(.borderedProminent)
                }
                .controlSize(.large)
            } else {
                Text("Disable").font(.title2.weight(.bold))
                Text("To remove a site or pause: tap Disable 1000 times.")
                    .font(.title3)
                Button("Start tapping", action: onStartTapping)
                    .controlSize(.large)
                    .disabled(status.tap == nil)
            }
        }
    }
}

private struct UnlockTimerCard: View {
    let status: EnforcerStatus
    @ObservedObject var model: SiteBlockerModel

    var body: some View {
        Card {
            Text("Or: 24-hour timer").font(.title2.weight(.bold))
            switch status.unlockState {
            case .none:
                Text("Start it. Wait 24 hours. Then 1 hour unlocked.")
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

private struct PauseCard: View {
    let status: EnforcerStatus
    let onPause: (Int) -> Void

    var body: some View {
        Card {
            Text("Pause").font(.title2.weight(.bold))
            Text("Needs 1000 taps first.")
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
    let onConfirm: () -> Void
    let onStartTapping: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(action.title).font(.title.weight(.bold))
            if unlockOpen {
                Text("Unlocked. This uses it up.").font(.title3)
            } else {
                Text("Locked.").font(.title3.weight(.semibold))
                Text("Tap Disable 1000 times first.").font(.title3)
            }
            HStack {
                Button("Cancel", action: onCancel)
                    .keyboardShortcut(.cancelAction)
                Spacer()
                if unlockOpen {
                    Button("Yes, do it", action: onConfirm)
                        .buttonStyle(.borderedProminent)
                } else {
                    Button("Start tapping", action: onStartTapping)
                }
            }
            .controlSize(.large)
        }
        .padding(24)
        .frame(width: 440)
    }
}

/// Big area. One big Disable button that jumps after every tap.
/// No keyboard shortcut: holding Return must not count.
private struct TapChallengeSheet: View {
    @ObservedObject var model: SiteBlockerModel
    let onClose: () -> Void

    private static let buttonSize = CGSize(width: 200, height: 80)

    /// Button center as a fraction of the play area (0...1).
    @State private var spot = CGPoint(x: 0.5, y: 0.5)
    private let ticker = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        VStack(spacing: 12) {
            HStack {
                Spacer()
                Button("Quit", action: onClose)
                    .keyboardShortcut(.cancelAction)
                    .controlSize(.large)
            }

            if let tap = model.tap, let closesAt = tap.windowClosesAt {
                Spacer()
                Label("Unlocked", systemImage: "lock.open.fill")
                    .font(.system(size: 56, weight: .heavy))
                    .foregroundStyle(.orange)
                Text("2 minutes. One action.")
                    .font(.title.weight(.semibold))
                Text("Remove a site, pause, or uninstall.")
                    .font(.title2)
                HStack(spacing: 6) {
                    Text("Locks in").font(.title2)
                    Text(closesAt, style: .timer).font(.title2.monospacedDigit().weight(.bold))
                }
                Button("Done", action: onClose)
                    .buttonStyle(.borderedProminent)
                    .controlSize(.large)
                Spacer()
            } else {
                Text("\(model.tap?.count ?? 0) / \(model.tap?.required ?? 1000)")
                    .font(.system(size: 72, weight: .heavy).monospacedDigit())
                Text("Urge passes. Keep tapping or quit.")
                    .font(.title2.weight(.semibold))
                Text(model.tapNote ?? " ")
                    .font(.title3.weight(.semibold))
                    .foregroundStyle(.red)

                GeometryReader { geometry in
                    let area = geometry.size
                    let half = CGSize(width: Self.buttonSize.width / 2, height: Self.buttonSize.height / 2)
                    let usable = CGSize(width: max(area.width - Self.buttonSize.width, 0),
                                        height: max(area.height - Self.buttonSize.height, 0))
                    Text("Disable")
                        .font(.system(size: 34, weight: .bold))
                        .foregroundStyle(.white)
                        .frame(width: Self.buttonSize.width, height: Self.buttonSize.height)
                        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Color.red))
                        .contentShape(Rectangle())
                        .onTapGesture {
                            if model.tapDisable() { jump() }
                        }
                        .position(x: half.width + spot.x * usable.width,
                                  y: half.height + spot.y * usable.height)
                        .accessibilityAddTraits(.isButton)
                        .accessibilityLabel("Disable")
                }
                .background(
                    RoundedRectangle(cornerRadius: 14, style: .continuous)
                        .fill(Color(nsColor: .controlBackgroundColor))
                )
            }
        }
        .padding(24)
        .frame(minWidth: 900, minHeight: 680)
        .onAppear { model.startTapping() }
        .onReceive(ticker) { _ in model.refreshQuietly() }
    }

    /// New random spot, far enough away that the mouse has to move.
    private func jump() {
        var next = spot
        for _ in 0..<20 {
            next = CGPoint(x: CGFloat.random(in: 0...1), y: CGFloat.random(in: 0...1))
            if hypot(next.x - spot.x, next.y - spot.y) > 0.35 { break }
        }
        spot = next
    }
}
