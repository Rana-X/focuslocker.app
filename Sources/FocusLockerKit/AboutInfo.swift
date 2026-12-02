import AppKit

/// Version, copyright and licenses for the About panel and Settings.
@MainActor
enum AboutInfo {
    static var version: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "2.0.0"
    }

    static var build: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
    }

    /// "2.0.0 (200)"
    static var versionWithBuild: String {
        build.isEmpty ? version : "\(version) (\(build))"
    }

    static let copyright = "© 2026 Focus Locker. All rights reserved."

    /// THIRD_PARTY_NOTICES.md bundled in the app's Resources.
    static var noticesURL: URL? {
        Bundle.main.url(forResource: "THIRD_PARTY_NOTICES", withExtension: "md")
    }

    /// Opens the license notices in TextEdit (plain, always installed).
    static func openLicenses() {
        guard let url = noticesURL else { return }
        let textEdit = URL(fileURLWithPath: "/System/Applications/TextEdit.app")
        if FileManager.default.fileExists(atPath: textEdit.path) {
            NSWorkspace.shared.open([url], withApplicationAt: textEdit, configuration: NSWorkspace.OpenConfiguration())
        } else {
            NSWorkspace.shared.open(url)
        }
    }

    /// Standard About panel: icon, name, "Version 2.0.0 (200)", copyright (NSHumanReadableCopyright),
    /// and a "Third-party licenses" link.
    static func showAboutPanel() {
        let credits = NSMutableAttributedString()
        let paragraph = NSMutableParagraphStyle()
        paragraph.alignment = .center
        let base: [NSAttributedString.Key: Any] = [
            .font: NSFont.systemFont(ofSize: 11),
            .foregroundColor: NSColor.secondaryLabelColor,
            .paragraphStyle: paragraph
        ]
        if let url = noticesURL {
            var link = base
            link[.link] = url
            credits.append(NSAttributedString(string: "Third-party licenses", attributes: link))
        }
        NSApp.activate(ignoringOtherApps: true)
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Focus Locker",
            .applicationVersion: version,
            .version: build,
            .credits: credits
        ])
    }
}
