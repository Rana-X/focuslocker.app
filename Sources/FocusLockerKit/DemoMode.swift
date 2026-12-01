#if DEBUG
import AppKit
import BlockerCore

/// DEBUG only. Launch with fake daemon state for design review and screenshots.
///
///     FocusLocker -FLDemo protected [-FLTab apps] [-FLSheet tap] [-FLAppearance dark] [-FLSnapshot /path.png]
///
/// States: protected, tapping, unlocked, waiting, paused, empty, notInstalled, update.
@MainActor
struct DemoMode {
    let state: String
    let tab: ManagerTab
    let showTapSheet: Bool
    let appearance: NSAppearance.Name?
    let snapshotPath: String?

    static func fromLaunchArguments(_ arguments: [String] = ProcessInfo.processInfo.arguments) -> DemoMode? {
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), index + 1 < arguments.count else { return nil }
            return arguments[index + 1]
        }
        guard let state = value("-FLDemo") else { return nil }
        let appearance: NSAppearance.Name? = switch value("-FLAppearance") {
        case "dark": .darkAqua
        case "light": .aqua
        default: nil
        }
        return DemoMode(
            state: state,
            tab: value("-FLTab").flatMap(ManagerTab.init(rawValue:)) ?? .websites,
            showTapSheet: value("-FLSheet") == "tap",
            appearance: appearance,
            snapshotPath: value("-FLSnapshot")
        )
    }

    func lockedApps(in available: [String]) -> Set<String> {
        let wanted = ["com.apple.MobileSMS", "com.apple.Music", "com.apple.TV", "com.apple.news", "com.apple.Safari"]
        return Set(wanted.filter(available.contains).prefix(3))
    }

    func apply(to model: SiteBlockerModel) {
        let now = Date()
        let browsers = ["Chrome", "Brave", "Edge", "Firefox", "Safari"]
        func status(
            domains: [String] = DefaultBlocklist.domains,
            unlock: EnforcerStatus.UnlockState = .none,
            opensAt: Date? = nil,
            closesAt: Date? = nil,
            paused: Date? = nil,
            tap: TapStatus? = TapStatus(count: 0, required: 1000, nonce: "demo", windowClosesAt: nil, lastResult: nil),
            active: Bool = true
        ) -> EnforcerStatus {
            EnforcerStatus(domains: domains, unlockState: unlock, unlockOpensAt: opensAt, unlockClosesAt: closesAt,
                           pausedUntil: paused, tap: tap, protectionActive: active, lastAppliedAt: now,
                           lastErrors: [], coveredBrowsers: browsers, daemonVersion: "2")
        }

        switch state {
        case "notInstalled":
            model.applyDemo(status: nil, connection: .notInstalled)
        case "tapping":
            model.applyDemo(status: status(tap: TapStatus(count: 412, required: 1000, nonce: "demo",
                                                          windowClosesAt: nil, lastResult: .counted)),
                            connection: .installed)
        case "unlocked":
            model.applyDemo(status: status(tap: TapStatus(count: 1000, required: 1000, nonce: nil,
                                                          windowClosesAt: now.addingTimeInterval(102),
                                                          lastResult: .unlocked)),
                            connection: .installed)
        case "waiting":
            model.applyDemo(status: status(unlock: .waiting, opensAt: now.addingTimeInterval(23 * 3600)),
                            connection: .installed)
        case "paused":
            model.applyDemo(status: status(paused: now.addingTimeInterval(40 * 60), active: false),
                            connection: .installed)
        case "empty":
            model.applyDemo(status: status(domains: [], active: false), connection: .installed)
        case "update":
            model.applyDemo(status: status(tap: nil), connection: .installed)
        default:
            model.applyDemo(status: status(), connection: .installed)
        }
    }

    /// Saves the window (and an open sheet, as `<name>-sheet.png`) without screen recording access.
    static func snapshot(window: NSWindow, to path: String) {
        write(window: window, to: URL(fileURLWithPath: path))
        if let sheet = window.attachedSheet {
            let url = URL(fileURLWithPath: path)
            let sheetURL = url.deletingPathExtension().appendingPathExtension("sheet")
                .appendingPathExtension(url.pathExtension)
            write(window: sheet, to: sheetURL)
        }
    }

    private static func write(window: NSWindow, to url: URL) {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif
