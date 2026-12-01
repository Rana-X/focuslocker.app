import BlockerCore
import SwiftUI

/// Website blocking screen. Status first, then the list, then ways to unlock.
struct SiteBlockerView: View {
    @ObservedObject var model: SiteBlockerModel
    @ObservedObject var navigation: ManagerNavigation

    @State private var pendingAction: LockedAction?

    var body: some View {
        Page {
            StatusHero(model: model)

            if let message = model.message {
                MessageLine(text: message, isError: model.messageIsError)
            }

            switch model.connection {
            case .checking:
                EmptyView()
            case .notInstalled:
                InstallCard(model: model)
            case .installed:
                if let status = model.status {
                    if model.daemonIsOld {
                        UpdateCard(model: model)
                    }
                    if status.lockedActionsAllowed {
                        UnlockedCard(status: status, model: model)
                    }
                    AddSiteRow(model: model)
                    VStack(alignment: .leading, spacing: 12) {
                        SectionLabel("Blocked sites")
                        SiteListCard(domains: status.domains, unlockOpen: model.unlockIsOpen) { domain in
                            pendingAction = .remove(domain)
                        }
                    }
                    VStack(alignment: .leading, spacing: 12) {
                        SectionLabel("Need a change?")
                        UnlockOptionsCard(status: status, model: model, onStartTapping: {
                            navigation.showTapChallenge = true
                        }, onPause: { minutes in
                            pendingAction = .pause(minutes)
                        })
                    }
                }
            }
        }
        .task(id: model.message) {
            // Results fade away on their own.
            guard let shown = model.message else { return }
            try? await Task.sleep(nanoseconds: 6_000_000_000)
            if model.message == shown {
                withAnimation(Motion.spring) { model.message = nil }
            }
        }
        .sheet(item: $pendingAction) { action in
            LockedActionSheet(
                action: action,
                unlockOpen: model.unlockIsOpen,
                tapWindowOpen: model.tap?.windowOpen ?? false
            ) {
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
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) { navigation.showTapChallenge = true }
            } onCancel: {
                pendingAction = nil
            }
        }
        .sheet(isPresented: $navigation.showTapChallenge) {
            TapChallengeSheet(model: model) { navigation.showTapChallenge = false }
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
        case let .pause(minutes): return "Pause for \(LockedAction.duration(minutes))?"
        }
    }

    var confirmTitle: String {
        switch self {
        case .remove: return "Unblock"
        case .pause: return "Pause"
        }
    }

    static func duration(_ minutes: Int) -> String {
        if minutes % 60 == 0 {
            let hours = minutes / 60
            return hours == 1 ? "1 hour" : "\(hours) hours"
        }
        return "\(minutes) minutes"
    }
}

// MARK: - Status hero

private struct StatusHero: View {
    @ObservedObject var model: SiteBlockerModel

    var body: some View {
        HStack(alignment: .center, spacing: 32) {
            LockGlyph(size: 104, open: glyphOpen, tint: glyphTint)
                .padding(.leading, 8)

            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(title)
                        .font(Typo.hero)
                        .kerning(-0.5)
                        .foregroundStyle(Theme.ink)
                        .accessibilityAddTraits(.isHeader)
                    subtitle
                }

                if let status = model.status, model.connection == .installed, !status.domains.isEmpty,
                   status.pausedUntil == nil {
                    Chip(text: "\(status.domains.count) sites · all browsers", accent: status.protectionActive)
                }

                if let errors = model.status?.lastErrors, !errors.isEmpty {
                    Text("Some parts need a retry. \(errors.first ?? "")")
                        .labelStyle()
                        .lineLimit(2)
                }

                if model.status?.pausedUntil != nil {
                    Button("Turn back on") { model.resume() }
                        .buttonStyle(PrimaryButtonStyle())
                }
            }
            Spacer(minLength: 0)
        }
        .heroCard()
        .accessibilityElement(children: .contain)
    }

    private var glyphOpen: Bool {
        switch model.connection {
        case .checking: return false
        case .notInstalled: return true
        case .installed:
            guard let status = model.status else { return false }
            return status.lockedActionsAllowed || status.pausedUntil != nil || !status.protectionActive
        }
    }

    private var glyphTint: Color {
        switch model.connection {
        case .installed:
            return (model.status?.protectionActive ?? false) ? Theme.accent : Theme.muted
        case .checking, .notInstalled:
            return Theme.muted
        }
    }

    private var title: String {
        switch model.connection {
        case .checking: return "Checking…"
        case .notInstalled: return "Not set up yet"
        case .installed:
            guard let status = model.status else { return "Checking…" }
            if status.lockedActionsAllowed { return "Unlocked" }
            if status.pausedUntil != nil { return "Paused" }
            return status.protectionActive ? "Protected" : "Not blocking yet"
        }
    }

    @ViewBuilder
    private var subtitle: some View {
        switch model.connection {
        case .checking:
            Text("One moment.").bodyStyle(Theme.muted)
        case .notInstalled:
            Text("Install once. It takes a minute.").bodyStyle(Theme.muted)
        case .installed:
            if let status = model.status {
                if status.tap?.windowOpen == true {
                    Text("One change, then it locks again.").bodyStyle(Theme.muted)
                } else if status.unlockState == .open {
                    Text(lockAgainLine(status.unlockClosesAt)).bodyStyle(Theme.muted)
                } else if let paused = status.pausedUntil {
                    Text("Back on at \(paused.formatted(date: .omitted, time: .shortened)).")
                        .bodyStyle(Theme.muted)
                } else if status.protectionActive {
                    Text(protectedLine(status.domains)).bodyStyle(Theme.muted)
                } else {
                    Text("Add a site below to start.").bodyStyle(Theme.muted)
                }
            }
        }
    }

    private func protectedLine(_ domains: [String]) -> String {
        domains.contains("youtube.com") ? "YouTube is blocked everywhere." : "Your sites are blocked everywhere."
    }

    private func lockAgainLine(_ date: Date?) -> String {
        guard let date else { return "Change what you need." }
        return "Locks again at \(date.formatted(date: .omitted, time: .shortened))."
    }
}

// MARK: - Cards

private struct InstallCard: View {
    @ObservedObject var model: SiteBlockerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 20) {
            Text("Set up website blocking")
                .font(Typo.title)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 14) {
                StepRow(number: 1, text: "Copy the command.")
                StepRow(number: 2, text: "Paste it in Terminal. Press Return.")
                StepRow(number: 3, text: "Type your Mac password.")
                StepRow(number: 4, text: "Come back. Check again.")
            }
            CommandBox(command: model.installCommand)
            HStack(spacing: 12) {
                Button("Copy command") { model.copyInstallCommand() }
                    .buttonStyle(PrimaryButtonStyle())
                Button("Open Terminal") { model.openTerminal() }
                    .buttonStyle(SecondaryButtonStyle())
                Spacer(minLength: 0)
                Button("Check again") { model.refresh() }
                    .buttonStyle(QuietButtonStyle(font: Font.system(size: 17, weight: .medium)))
            }
        }
        .card(padding: 24)
    }
}

private struct StepRow: View {
    let number: Int
    let text: String

    var body: some View {
        HStack(alignment: .center, spacing: 14) {
            Text("\(number)")
                .font(Typo.label.weight(.semibold))
                .foregroundStyle(Theme.accent)
                .frame(width: 30, height: 30)
                .background(Circle().fill(Theme.accentSoft))
            Text(text).bodyStyle()
        }
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Step \(number). \(text)")
    }
}

private struct UpdateCard: View {
    @ObservedObject var model: SiteBlockerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Update needed")
                    .font(Typo.title)
                    .foregroundStyle(Theme.ink)
                    .accessibilityAddTraits(.isHeader)
                Text("Protection is out of date. Install again.").bodyStyle(Theme.muted)
            }
            CommandBox(command: model.installCommand)
            Button("Copy command") { model.copyInstallCommand() }
                .buttonStyle(PrimaryButtonStyle())
        }
        .card(padding: 24)
    }
}

/// Shown while locked actions are allowed (tap window or 24h hour).
private struct UnlockedCard: View {
    let status: EnforcerStatus
    @ObservedObject var model: SiteBlockerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            VStack(alignment: .leading, spacing: 6) {
                if let closesAt = status.tap?.windowClosesAt {
                    Text("You have one change")
                        .font(Typo.title)
                        .foregroundStyle(Theme.ink)
                    Text("Remove a site, pause, or uninstall.").bodyStyle(Theme.muted)
                    HStack(spacing: 6) {
                        Text("Locks in").bodyStyle(Theme.muted)
                        Text(closesAt, style: .timer)
                            .font(Typo.bodyStrong.monospacedDigit())
                            .foregroundStyle(Theme.accent)
                    }
                    .accessibilityElement(children: .combine)
                } else {
                    Text("Unlocked for now")
                        .font(Typo.title)
                        .foregroundStyle(Theme.ink)
                    if let closesAt = status.unlockClosesAt {
                        Text("Locks again at \(closesAt.formatted(date: .omitted, time: .shortened)).")
                            .bodyStyle(Theme.muted)
                    }
                }
            }
            HStack(spacing: 12) {
                Button("Lock now") { model.cancelUnlock() }
                    .buttonStyle(PrimaryButtonStyle())
                Button("Copy uninstall command") { model.copyUninstallCommand() }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
        .card(padding: 24)
        .riseIn()
    }
}

private struct AddSiteRow: View {
    @ObservedObject var model: SiteBlockerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 12) {
                BigField(placeholder: "Add a site, like reddit.com", text: $model.newSiteText,
                         systemImage: "plus") {
                    model.addSite()
                }
                // While unlocked, "Lock now" is the one blue button.
                Group {
                    if model.unlockIsOpen {
                        Button("Add") { model.addSite() }.buttonStyle(SecondaryButtonStyle())
                    } else {
                        Button("Add") { model.addSite() }.buttonStyle(PrimaryButtonStyle())
                    }
                }
                    .disabled(model.isBusy)
                    .accessibilityLabel("Add site")
            }
            Text("Adding is always free.").labelStyle().padding(.leading, 4)
        }
    }
}

private struct SiteListCard: View {
    let domains: [String]
    let unlockOpen: Bool
    let onRemove: (String) -> Void

    var body: some View {
        VStack(spacing: 0) {
            if domains.isEmpty {
                Text("Nothing blocked yet.")
                    .bodyStyle(Theme.muted)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 16)
            }
            ForEach(Array(domains.enumerated()), id: \.element) { index, domain in
                if index > 0 { Hairline() }
                HStack {
                    Text(domain)
                        .font(Typo.body)
                        .foregroundStyle(Theme.ink)
                        .textSelection(.enabled)
                    Spacer(minLength: 16)
                    Button("Remove") { onRemove(domain) }
                        .buttonStyle(QuietButtonStyle())
                        .accessibilityLabel("Remove \(domain)")
                        .accessibilityHint(unlockOpen ? "Unlocked. Removes it now." : "Locked. Needs an unlock.")
                }
                .padding(.vertical, 12)
            }
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Theme.surface))
    }
}

/// Ways to unlock: tap 1000 times, 24-hour timer, then pause.
private struct UnlockOptionsCard: View {
    let status: EnforcerStatus
    @ObservedObject var model: SiteBlockerModel
    let onStartTapping: () -> Void
    let onPause: (Int) -> Void

    var body: some View {
        VStack(spacing: 0) {
            OptionRow(title: "Tap 1000 times", detail: "Unlocks one change for 2 minutes.") {
                Button("Start", action: onStartTapping)
                    .buttonStyle(SecondaryButtonStyle())
                    .disabled(status.tap == nil || status.tap?.windowOpen == true)
                    .accessibilityLabel("Start tapping")
            }
            Hairline()
            timerRow
            Hairline()
            OptionRow(title: "Pause blocking",
                      detail: status.pausedUntil != nil ? "Paused right now." : "Needs an unlock first.") {
                HStack(spacing: 8) {
                    Button("15 min") { onPause(15) }
                        .accessibilityLabel("Pause 15 minutes")
                    Button("1 hour") { onPause(60) }
                        .accessibilityLabel("Pause 1 hour")
                }
                .buttonStyle(SecondaryButtonStyle())
                .disabled(status.pausedUntil != nil)
            }
        }
        .padding(.horizontal, Metrics.cardPadding)
        .padding(.vertical, 4)
        .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Theme.surface))
    }

    @ViewBuilder
    private var timerRow: some View {
        switch status.unlockState {
        case .none:
            OptionRow(title: "Wait 24 hours", detail: "Then unlocked for 1 hour.") {
                Button("Start timer") { model.requestUnlock() }
                    .buttonStyle(SecondaryButtonStyle())
            }
        case .waiting:
            OptionRow(title: "Timer running", detail: waitingLine) {
                Button("Stop timer") { model.cancelUnlock() }
                    .buttonStyle(SecondaryButtonStyle())
            }
        case .open:
            OptionRow(title: "Timer is open", detail: openLine) {
                Button("Lock now") { model.cancelUnlock() }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
    }

    private var waitingLine: String {
        guard let opensAt = status.unlockOpensAt else { return "Opens in 24 hours." }
        return "Opens \(opensAt.formatted(.dateTime.weekday(.abbreviated).hour().minute()))."
    }

    private var openLine: String {
        guard let closesAt = status.unlockClosesAt else { return "Unlocked now." }
        return "Unlocked until \(closesAt.formatted(date: .omitted, time: .shortened))."
    }
}

private struct OptionRow<Trailing: View>: View {
    let title: String
    let detail: String
    @ViewBuilder var trailing: Trailing

    var body: some View {
        HStack(alignment: .center, spacing: 16) {
            VStack(alignment: .leading, spacing: 4) {
                Text(title).font(Typo.bodyStrong).foregroundStyle(Theme.ink)
                Text(detail).labelStyle()
            }
            .accessibilityElement(children: .combine)
            Spacer(minLength: 16)
            trailing
        }
        .padding(.vertical, 16)
    }
}

// MARK: - Sheets

private struct LockedActionSheet: View {
    let action: LockedAction
    let unlockOpen: Bool
    let tapWindowOpen: Bool
    let onConfirm: () -> Void
    let onStartTapping: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            LockGlyph(size: 52, open: unlockOpen)
            VStack(alignment: .leading, spacing: 8) {
                Text(action.title)
                    .font(Typo.title)
                    .foregroundStyle(Theme.ink)
                    .fixedSize(horizontal: false, vertical: true)
                Text(detail).bodyStyle(Theme.muted)
            }
            HStack(spacing: 12) {
                Button("Not now", action: onCancel)
                    .buttonStyle(SecondaryButtonStyle(fullWidth: true, height: Metrics.bigButtonHeight))
                    .keyboardShortcut(.cancelAction)
                if unlockOpen {
                    Button(action.confirmTitle, action: onConfirm)
                        .buttonStyle(PrimaryButtonStyle(fullWidth: true, height: Metrics.bigButtonHeight))
                } else {
                    Button("Start tapping", action: onStartTapping)
                        .buttonStyle(PrimaryButtonStyle(fullWidth: true, height: Metrics.bigButtonHeight))
                }
            }
        }
        .padding(32)
        .frame(width: 480)
        .background(Theme.bg)
    }

    private var detail: String {
        if !unlockOpen { return "It's locked. Tap 1000 times first." }
        return tapWindowOpen ? "This uses your one change." : "You're in your unlocked hour."
    }
}

/// White screen. Huge counter. One soft "Tap" pill that jumps after every tap.
/// No keyboard shortcut: holding Return must not count.
private struct TapChallengeSheet: View {
    @ObservedObject var model: SiteBlockerModel
    let onClose: () -> Void

    private static let buttonSize = CGSize(width: 168, height: 64)

    /// Button center as a fraction of the play area (0...1).
    @State private var spot = CGPoint(x: 0.5, y: 0.5)
    @State private var hovering = false
    private let ticker = Timer.publish(every: 2, on: .main, in: .common).autoconnect()

    var body: some View {
        let count = model.tap?.count ?? 0
        let required = max(model.tap?.required ?? 1000, 1)

        VStack(alignment: .leading, spacing: 0) {
            ThinProgress(value: model.tap?.windowOpen == true ? 1 : Double(count) / Double(required))

            Button("I'm good", action: onClose)
                .buttonStyle(QuietButtonStyle(font: Font.system(size: 17, weight: .medium)))
                .keyboardShortcut(.cancelAction)
                .padding(.horizontal, 24)
                .padding(.top, 16)
                .accessibilityLabel("I'm good. Close.")

            if let closesAt = model.tap?.windowClosesAt {
                unlocked(closesAt: closesAt)
            } else {
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .firstTextBaseline, spacing: 10) {
                        Text(verbatim: "\(count)")
                            .font(Typo.counter)
                            .foregroundStyle(Theme.ink)
                        Text(verbatim: "/ \(required)")
                            .font(Typo.title)
                            .foregroundStyle(Theme.muted)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("\(count) of \(required) taps")
                    Text("The urge passes. Keep going or leave.").bodyStyle(Theme.muted)
                    Text(model.tapNote ?? " ")
                        .font(Typo.bodyStrong)
                        .foregroundStyle(Theme.ink)
                        .accessibilityHidden(model.tapNote == nil)
                }
                .padding(.horizontal, 40)
                .padding(.top, 8)

                playArea
                    .padding(24)
            }
        }
        .frame(minWidth: 900, minHeight: 680)
        .background(Theme.bg)
        .onAppear { model.startTapping() }
        .onReceive(ticker) { _ in model.refreshQuietly() }
    }

    private var playArea: some View {
        GeometryReader { geometry in
            let area = geometry.size
            let half = CGSize(width: Self.buttonSize.width / 2, height: Self.buttonSize.height / 2)
            let usable = CGSize(width: max(area.width - Self.buttonSize.width, 0),
                                height: max(area.height - Self.buttonSize.height, 0))
            Text("Tap")
                .font(.system(size: 24, weight: .semibold))
                .foregroundStyle(hovering ? Theme.accent : Theme.ink)
                .frame(width: Self.buttonSize.width, height: Self.buttonSize.height)
                .background(Capsule(style: .continuous).fill(hovering ? Theme.accentSoft : Theme.surface))
                .overlay(Capsule(style: .continuous).strokeBorder(Theme.hairline, lineWidth: 1))
                .contentShape(Capsule(style: .continuous))
                .onHover { hovering = $0 }
                .onTapGesture {
                    if model.tapDisable() { jump() }
                }
                .position(x: half.width + spot.x * usable.width,
                          y: half.height + spot.y * usable.height)
                .accessibilityAddTraits(.isButton)
                .accessibilityLabel("Tap")
                .accessibilityHint("Counts one tap toward unlock.")
        }
    }

    private func unlocked(closesAt: Date) -> some View {
        VStack(spacing: 20) {
            Spacer()
            LockGlyph(size: 96, open: true)
            Text("Unlocked")
                .font(Typo.hero)
                .kerning(-0.5)
                .foregroundStyle(Theme.ink)
            Text("Two minutes. One change.").bodyStyle(Theme.muted)
            HStack(spacing: 6) {
                Text("Locks in").bodyStyle(Theme.muted)
                Text(closesAt, style: .timer)
                    .font(Typo.bodyStrong.monospacedDigit())
                    .foregroundStyle(Theme.accent)
            }
            .accessibilityElement(children: .combine)
            Button("Done", action: onClose)
                .buttonStyle(PrimaryButtonStyle(fullWidth: true, height: Metrics.bigButtonHeight))
                .frame(width: 260)
                .padding(.top, 8)
            Spacer()
        }
        .frame(maxWidth: .infinity)
        .riseIn()
    }

    /// New random spot, far enough away that the mouse has to move.
    private func jump() {
        var next = spot
        for _ in 0..<20 {
            next = CGPoint(x: CGFloat.random(in: 0...1), y: CGFloat.random(in: 0...1))
            if hypot(next.x - spot.x, next.y - spot.y) > 0.35 { break }
        }
        withAnimation(Motion.jump) { spot = next }
        hovering = false
    }
}
