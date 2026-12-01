#if DEBUG
import AppKit
import BlockerCore

/// DEBUG only. Launch with fake daemon state for design review and screenshots.
///
///     FocusLocker -FLDemo protected [-FLTab apps|vault] [-FLSheet tap|lock|setup|digit|reveal]
///                 [-FLVault mixed|fresh|setup] [-FLAppearance dark] [-FLSnapshot /path.png]
///
/// States: protected, tapping, unlocked, waiting, paused, empty, notInstalled, update.
/// Vault: mixed (sealed / waiting / visible), fresh (nothing set up), setup (Screen Time code unsealed).
@MainActor
struct DemoMode {
    let state: String
    let tab: ManagerTab
    let showTapSheet: Bool
    let vaultState: String
    /// `-FLAbout`: open the About panel and snapshot it instead of the main window.
    let showAbout: Bool
    /// `-FLMenuIcon /path.png`: render the menu bar icon on light + dark bars, then quit.
    let menuIconPath: String?
    let vaultSheet: VaultSheet?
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
            vaultState: value("-FLVault") ?? "mixed",
            showAbout: arguments.contains("-FLAbout"),
            menuIconPath: value("-FLMenuIcon"),
            vaultSheet: {
                switch value("-FLSheet") {
                case "lock": return .lockMac
                case "setup", "digit": return .screenTime(.macScreenTime)
                case "reveal": return .reveal(.macAdmin)
                default: return nil
                }
            }(),
            appearance: appearance,
            snapshotPath: value("-FLSnapshot")
        )
    }

    func lockedApps(in available: [String]) -> Set<String> {
        let wanted = ["com.apple.MobileSMS", "com.apple.Music", "com.apple.TV", "com.apple.news", "com.apple.Safari"]
        return Set(wanted.filter(available.contains).prefix(3))
    }

    var vault: VaultStatus {
        let now = Date()
        func entry(_ id: VaultEntryID, _ phase: VaultEntryStatus.Phase, opens: Date? = nil, closes: Date? = nil) -> VaultEntryStatus {
            VaultEntryStatus(id: id, phase: phase, opensAt: opens, closesAt: closes)
        }
        let entries: [VaultEntryStatus]
        switch vaultState {
        case "fresh":
            entries = VaultEntryID.allCases.map { entry($0, .notSetUp) }
        case "setup":
            entries = [entry(.macAdmin, .notSetUp), entry(.macScreenTime, .unsealed), entry(.iphoneScreenTime, .notSetUp)]
        default:
            entries = [
                entry(.macAdmin, .waiting, opens: now.addingTimeInterval(23 * 3600 + 12 * 60 + 30)),
                entry(.macScreenTime, .visible, closes: now.addingTimeInterval(9 * 60 + 40)),
                entry(.iphoneScreenTime, .sealed)
            ]
        }
        return VaultStatus(entries: entries, delay: 24 * 3600, revealWindow: 600)
    }

    func apply(to model: SiteBlockerModel) {
        let now = Date()
        let vault = self.vault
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
                           lastErrors: [], coveredBrowsers: browsers, daemonVersion: "3.1.0", vault: vault)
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
    static func snapshotAboutPanel(to path: String) {
        guard let panel = NSApp.windows.first(where: { $0 is NSPanel && $0.isVisible }) else { return }
        write(window: panel, to: URL(fileURLWithPath: path))
    }

    static func snapshot(window: NSWindow, to path: String) {
        write(window: window, to: URL(fileURLWithPath: path))
        if let sheet = window.attachedSheet {
            let url = URL(fileURLWithPath: path)
            let sheetURL = url.deletingPathExtension().appendingPathExtension("sheet")
                .appendingPathExtension(url.pathExtension)
            write(window: sheet, to: sheetURL)
        }
    }

    /// Menu bar icon preview: light bar (top) and dark bar (bottom); 16 and 18 pt; locked and open.
    /// Rendered at 2x the way macOS tints a template image. Not a screen capture of the real menu bar.
    static func renderMenuIconPreview(to path: String) {
        let scale: CGFloat = 4
        let size = NSSize(width: 220, height: 64)
        let pixels = NSSize(width: size.width * scale, height: size.height * scale)
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(pixels.width), pixelsHigh: Int(pixels.height),
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return }
        rep.size = size
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        context.cgContext.scaleBy(x: scale, y: scale)
        context.imageInterpolation = .none
        let bars: [(NSColor, NSColor, CGFloat)] = [
            (NSColor(white: 0.93, alpha: 1), NSColor(white: 0, alpha: 0.85), 32),   // light menu bar
            (NSColor(white: 0.12, alpha: 1), NSColor(white: 1, alpha: 0.9), 0)      // dark menu bar
        ]
        for (background, ink, y) in bars {
            background.setFill()
            NSRect(x: 0, y: y, width: size.width, height: 32).fill()
            var x: CGFloat = 16
            for (points, open) in [(16, false), (18, false), (16, true), (18, true)] as [(CGFloat, Bool)] {
                let icon = NSImage.lockTemplate(size: points, open: open)
                let rect = NSRect(x: x, y: y + (32 - points) / 2, width: points, height: points)
                let tinted = NSImage(size: icon.size, flipped: false) { bounds in
                    icon.draw(in: bounds)
                    ink.set()
                    bounds.fill(using: .sourceAtop)
                    return true
                }
                tinted.draw(in: rect)
                x += 50
            }
        }
        NSGraphicsContext.restoreGraphicsState()
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
    }

    private static func write(window: NSWindow, to url: URL) {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
#endif
