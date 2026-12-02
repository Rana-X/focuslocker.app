import AppKit
import SwiftUI

enum ManagerTab: String, CaseIterable, Identifiable {
    case websites, apps, vault, settings

    var id: String { rawValue }

    var title: String {
        switch self {
        case .websites: return "Websites"
        case .apps: return "Apps"
        case .vault: return "Vault"
        case .settings: return "Settings"
        }
    }

    var systemImage: String {
        switch self {
        case .websites: return "globe"
        case .apps: return "square.grid.2x2"
        case .vault: return "lock.shield"
        case .settings: return "gearshape"
        }
    }
}

/// Which screen is showing. Shared with the main menu (⌘1–⌘4).
@MainActor
final class ManagerNavigation: ObservableObject {
    @Published var tab: ManagerTab = .websites
    @Published var showTapChallenge = false
    @Published var vaultSheet: VaultSheet?
}

struct ManagerView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var siteModel: SiteBlockerModel
    @ObservedObject var navigation: ManagerNavigation

    var body: some View {
        HStack(spacing: 0) {
            Sidebar(navigation: navigation, siteModel: siteModel)
                .frame(width: 228)
            Rectangle()
                .fill(Theme.hairline)
                .frame(width: 1)
            Group {
                switch navigation.tab {
                case .websites:
                    SiteBlockerView(model: siteModel, navigation: navigation)
                case .apps:
                    AppLockerView(model: model)
                case .vault:
                    VaultView(model: siteModel, navigation: navigation)
                case .settings:
                    SettingsView(model: model, siteModel: siteModel)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .background(Theme.bg)
        }
        .background(Theme.bg)
        .ignoresSafeArea()
        .frame(minWidth: 820, minHeight: 640)
        .onAppear { siteModel.startPolling() }
    }
}

// MARK: - Sidebar

private struct Sidebar: View {
    @ObservedObject var navigation: ManagerNavigation
    @ObservedObject var siteModel: SiteBlockerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 12) {
                LockGlyph(size: 30)
                Text("Focus Locker")
                    .font(.system(size: 18, weight: .semibold))
                    .foregroundStyle(Theme.ink)
            }
            .padding(.horizontal, 12)
            .padding(.top, 56)
            .padding(.bottom, 24)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Focus Locker")

            ForEach(ManagerTab.allCases) { tab in
                SidebarRow(tab: tab, selected: navigation.tab == tab) {
                    withAnimation(Motion.spring) { navigation.tab = tab }
                }
            }

            Spacer()

            HStack(spacing: 10) {
                Circle()
                    .fill(siteModel.isProtected ? Theme.accent : Theme.muted)
                    .frame(width: 8, height: 8)
                Text(siteModel.shortStatus)
                    .font(Typo.label)
                    .foregroundStyle(Theme.muted)
            }
            .padding(.horizontal, 12)
            .padding(.bottom, 24)
            .accessibilityElement(children: .combine)
            .accessibilityLabel("Website blocking: \(siteModel.shortStatus)")
        }
        .padding(.horizontal, 12)
        .frame(maxHeight: .infinity, alignment: .top)
        .background(Theme.surface)
    }
}

private struct SidebarRow: View {
    let tab: ManagerTab
    let selected: Bool
    let action: () -> Void

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            HStack(spacing: 12) {
                Image(systemName: tab.systemImage)
                    .font(.system(size: 16, weight: .medium))
                    .foregroundStyle(selected ? Theme.accent : Theme.muted)
                    .frame(width: 22)
                Text(tab.title)
                    .font(.system(size: 17, weight: selected ? .semibold : .medium))
                    .foregroundStyle(selected ? Theme.ink : Theme.muted)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 12)
            .frame(height: 42)
            .background(
                RoundedRectangle(cornerRadius: Metrics.chipRadius, style: .continuous)
                    .fill(selected ? Theme.bg : (hovering ? Theme.hairline.opacity(0.6) : .clear))
            )
            .overlay(
                RoundedRectangle(cornerRadius: Metrics.chipRadius, style: .continuous)
                    .strokeBorder(selected ? Theme.hairline : .clear, lineWidth: 1)
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .accessibilityLabel(tab.title)
        .accessibilityAddTraits(selected ? [.isSelected] : [])
    }
}

// MARK: - Page

/// Scrolling page with one calm content column.
struct Page<Content: View>: View {
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: Metrics.blockGap) {
                content
            }
            .frame(maxWidth: Metrics.contentWidth, alignment: .leading)
            .padding(.horizontal, 40)
            .padding(.top, 56)
            .padding(.bottom, 48)
            .frame(maxWidth: .infinity)
        }
        .background(Theme.bg)
    }
}

struct PageHeader: View {
    let title: String
    let subtitle: String

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title)
                .font(Typo.hero)
                .kerning(-0.5)
                .foregroundStyle(Theme.ink)
                .accessibilityAddTraits(.isHeader)
            Text(subtitle).bodyStyle(Theme.muted)
        }
    }
}

// MARK: - Apps

struct AppLockerView: View {
    @ObservedObject var model: AppModel

    var body: some View {
        Page {
            PageHeader(title: "Apps", subtitle: "Lock apps you want kept closed.")

            if model.hasActiveLocks {
                HelperStatusCard(model: model)
            }

            HStack(spacing: 12) {
                BigField(placeholder: "Search apps", text: $model.searchText, systemImage: "magnifyingglass")
                Button {
                    model.refreshCatalog()
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .font(.system(size: 17, weight: .semibold))
                }
                .buttonStyle(SecondaryButtonStyle())
                .help("Refresh app list")
                .accessibilityLabel("Refresh app list")
            }

            let apps = model.displayedApps
            if apps.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    Text("No apps found.").font(Typo.bodyStrong).foregroundStyle(Theme.ink)
                    Text("Try a different search.").bodyStyle(Theme.muted)
                }
                .card()
            } else {
                VStack(alignment: .leading, spacing: 12) {
                    SectionLabel(model.hasActiveLocks ? "\(model.lockedBundleIDs.count) locked" : "All apps")
                    LazyVStack(spacing: 0) {
                        ForEach(Array(apps.enumerated()), id: \.element.id) { index, app in
                            if index > 0 { Hairline() }
                            AppRowView(
                                app: app,
                                isLocked: model.isLocked(bundleID: app.bundleID),
                                isLockable: model.isLockable(app),
                                toggleLock: { model.toggleLock(for: app) }
                            )
                        }
                    }
                    .padding(.horizontal, Metrics.cardPadding)
                    .padding(.vertical, 4)
                    .background(
                        RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous)
                            .fill(Theme.surface)
                    )
                }
            }
        }
    }
}

private struct HelperStatusCard: View {
    @ObservedObject var model: AppModel

    var body: some View {
        let status = model.backgroundAgentStatus
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .top, spacing: 14) {
                LockGlyph(size: 34, tint: status == .running ? Theme.accent : Theme.muted)
                VStack(alignment: .leading, spacing: 4) {
                    Text(status.title).font(Typo.bodyStrong).foregroundStyle(Theme.ink)
                    Text(status.detail).bodyStyle(Theme.muted)
                }
            }
            .accessibilityElement(children: .combine)
            HStack(spacing: 12) {
                if status.showsRecoveryAction {
                    Button("Try again") { model.retryBackgroundHelper?() }
                        .buttonStyle(PrimaryButtonStyle())
                }
                Button("Turn off all app locks") { model.disableAllLocks() }
                    .buttonStyle(SecondaryButtonStyle())
            }
        }
        .card()
    }
}

private struct AppRowView: View {
    let app: AppCatalogEntry
    let isLocked: Bool
    let isLockable: Bool
    let toggleLock: () -> Void

    var body: some View {
        HStack(spacing: 14) {
            Group {
                if let icon = app.icon {
                    Image(nsImage: icon)
                        .resizable()
                        .interpolation(.high)
                } else {
                    Image(systemName: "app")
                        .resizable()
                        .scaledToFit()
                        .foregroundStyle(Theme.muted)
                        .padding(6)
                }
            }
            .frame(width: 36, height: 36)
            .accessibilityHidden(true)

            VStack(alignment: .leading, spacing: 2) {
                Text(app.displayName)
                    .font(Typo.body)
                    .foregroundStyle(Theme.ink)
                    .lineLimit(1)
                Text(isLocked ? "Locked" : app.bundleID)
                    .font(Typo.label)
                    .foregroundStyle(isLocked ? Theme.ink : Theme.muted)
                    .lineLimit(1)
                    .truncationMode(.middle)
            }

            Spacer(minLength: 12)

            if isLockable {
                Toggle(isOn: Binding(get: { isLocked }, set: { _ in toggleLock() })) {
                    Text("Lock \(app.displayName)")
                }
                .toggleStyle(CalmSwitchStyle())
                .accessibilityLabel("Lock \(app.displayName)")
            } else {
                Text("Can't lock").labelStyle()
            }
        }
        .padding(.vertical, 12)
    }
}

/// Simple switch: accent when on, hairline when off.
struct CalmSwitchStyle: ToggleStyle {
    func makeBody(configuration: Configuration) -> some View {
        Button {
            configuration.isOn.toggle()
        } label: {
            ZStack(alignment: configuration.isOn ? .trailing : .leading) {
                Capsule()
                    .fill(configuration.isOn ? Theme.accent : Theme.hairline)
                    .frame(width: 48, height: 28)
                Circle()
                    .fill(Color.white)
                    .shadow(color: .black.opacity(0.12), radius: 1.5, y: 1)
                    .frame(width: 24, height: 24)
                    .padding(2)
            }
            .animation(Motion.spring, value: configuration.isOn)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .accessibilityElement()
        .accessibilityAddTraits(.isButton)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}

// MARK: - Settings

struct SettingsView: View {
    @ObservedObject var model: AppModel
    @ObservedObject var siteModel: SiteBlockerModel

    var body: some View {
        Page {
            PageHeader(title: "Settings", subtitle: "How Focus Locker keeps you safe.")

            if let message = siteModel.message {
                MessageLine(text: message, isError: siteModel.messageIsError)
            }

            VStack(alignment: .leading, spacing: 12) {
                SectionLabel("Website blocking")
                VStack(spacing: 0) {
                    InfoRow(title: "Status", value: siteModel.shortStatus)
                    if let status = siteModel.status {
                        Hairline()
                        InfoRow(title: "Sites", value: "\(status.domains.count)")
                        Hairline()
                        InfoRow(title: "Browsers", value: browserList(status.coveredBrowsers))
                        if let applied = status.lastAppliedAt {
                            Hairline()
                            InfoRow(title: "Last check", value: applied.formatted(date: .omitted, time: .shortened))
                        }
                        Hairline()
                        InfoRow(title: "Version", value: status.daemonVersion)
                    }
                }
                .padding(.horizontal, Metrics.cardPadding)
                .padding(.vertical, 4)
                .background(RoundedRectangle(cornerRadius: Metrics.cardRadius, style: .continuous).fill(Theme.surface))
            }

            VStack(alignment: .leading, spacing: 12) {
                SectionLabel("Install and remove")
                VStack(alignment: .leading, spacing: 16) {
                    Text("Both need your Mac password.").bodyStyle(Theme.muted)
                    HStack(spacing: 12) {
                        Button("Copy install command") { siteModel.copyInstallCommand() }
                            .buttonStyle(SecondaryButtonStyle())
                        Button("Copy uninstall command") { siteModel.copyUninstallCommand() }
                            .buttonStyle(SecondaryButtonStyle())
                    }
                    Text("Uninstall works only while unlocked.").labelStyle()
                }
                .card()
            }

            VStack(alignment: .leading, spacing: 12) {
                SectionLabel("App locking")
                VStack(alignment: .leading, spacing: 16) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(model.backgroundAgentStatus.title).font(Typo.bodyStrong).foregroundStyle(Theme.ink)
                        Text(model.backgroundAgentStatus.detail).bodyStyle(Theme.muted)
                    }
                    .accessibilityElement(children: .combine)
                    HStack(spacing: 12) {
                        if model.backgroundAgentStatus.showsRecoveryAction {
                            Button("Try again") { model.retryBackgroundHelper?() }
                                .buttonStyle(SecondaryButtonStyle())
                        }
                        Button("Turn off all app locks") { model.disableAllLocks() }
                            .buttonStyle(SecondaryButtonStyle())
                            .disabled(!model.hasActiveLocks)
                    }
                }
                .card()
            }

            VStack(alignment: .leading, spacing: 12) {
                SectionLabel("About")
                HStack {
                    Text("Focus Locker \(AboutInfo.version)").bodyStyle()
                    Spacer()
                    if let check = model.checkForUpdates {
                        Button("Check for updates", action: check)
                            .buttonStyle(QuietButtonStyle(font: Font.system(size: 17, weight: .medium)))
                    }
                }
                .card()
            }

            HStack(spacing: 8) {
                Text("Version \(AboutInfo.versionWithBuild) · \(AboutInfo.copyright)").labelStyle()
                Button("Licenses") { AboutInfo.openLicenses() }
                    .buttonStyle(QuietButtonStyle())
                    .accessibilityHint("Opens third-party licenses")
            }
            .padding(.horizontal, 4)
        }
    }

    private func browserList(_ browsers: [String]) -> String {
        browsers.isEmpty ? "All browsers" : browsers.joined(separator: ", ")
    }
}

private struct InfoRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 16) {
            Text(title).bodyStyle()
            Spacer(minLength: 16)
            Text(value)
                .bodyStyle(Theme.muted)
                .multilineTextAlignment(.trailing)
        }
        .padding(.vertical, 14)
        .accessibilityElement(children: .combine)
    }
}

/// One calm line for results. Accent dot for done, muted dot for problems.
struct MessageLine: View {
    let text: String
    let isError: Bool

    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            Circle()
                .fill(isError ? Theme.muted : Theme.accent)
                .frame(width: 8, height: 8)
                .alignmentGuide(.firstTextBaseline) { $0[.bottom] - 1 }
            Text(text).bodyStyle()
                .fixedSize(horizontal: false, vertical: true)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 14)
        .background(RoundedRectangle(cornerRadius: Metrics.chipRadius, style: .continuous).fill(Theme.surface))
        .riseIn()
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.updatesFrequently)
    }
}
