import Foundation

/// Where the engine reads and writes. Tests point these at a temp folder.
public struct EnforcementPaths: Sendable {
    public var hostsURL: URL
    public var managedPreferencesURL: URL
    public var firefoxAppURL: URL
    public var stateURL: URL

    public init(hostsURL: URL, managedPreferencesURL: URL, firefoxAppURL: URL, stateURL: URL) {
        self.hostsURL = hostsURL
        self.managedPreferencesURL = managedPreferencesURL
        self.firefoxAppURL = firefoxAppURL
        self.stateURL = stateURL
    }

    public static let system = EnforcementPaths(
        hostsURL: URL(fileURLWithPath: "/private/etc/hosts"),
        managedPreferencesURL: URL(fileURLWithPath: "/Library/Managed Preferences", isDirectory: true),
        firefoxAppURL: URL(fileURLWithPath: "/Applications/Firefox.app", isDirectory: true),
        stateURL: URL(fileURLWithPath: "/Library/Application Support/FocusLocker/state.json")
    )

    /// Time Vault secrets. Same root-only folder as the state. Never deleted by uninstall.
    public var vaultURL: URL {
        stateURL.deletingLastPathComponent().appendingPathComponent("vault.json")
    }

    public var firefoxPoliciesURL: URL {
        firefoxAppURL.appendingPathComponent("Contents/Resources/distribution/policies.json")
    }

    public func chromiumPolicyURL(for browser: ChromiumBrowser) -> URL {
        managedPreferencesURL.appendingPathComponent("\(browser.bundleID).plist")
    }
}

/// Runs a system command (DNS flush). Tests inject a recorder.
public protocol CommandRunning: Sendable {
    func run(_ path: String, _ arguments: [String])
}

public struct ProcessCommandRunner: CommandRunning {
    public init() {}

    public func run(_ path: String, _ arguments: [String]) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        do {
            try process.run()
            process.waitUntilExit()
        } catch {
            // Best effort.
        }
    }
}

public struct ApplyReport: Equatable, Sendable {
    public var hostsChanged = false
    public var changedPolicyFiles: [String] = []
    public var errors: [String] = []

    public var changedAnything: Bool { hostsChanged || !changedPolicyFiles.isEmpty }
}

/// Writes (or removes) the hosts block and the browser policies.
/// Only writes when the content differs, so running it every 30 seconds is cheap
/// and does not cause a write -> file event -> write loop.
public final class EnforcementEngine: @unchecked Sendable {
    public let paths: EnforcementPaths
    private let runner: CommandRunning
    private let fileManager: FileManager

    public init(paths: EnforcementPaths, runner: CommandRunning = ProcessCommandRunner(), fileManager: FileManager = .default) {
        self.paths = paths
        self.runner = runner
        self.fileManager = fileManager
    }

    @discardableResult
    public func apply(domains: [String]) -> ApplyReport {
        var report = ApplyReport()
        do {
            report.hostsChanged = try writeHosts(domains: domains)
        } catch {
            report.errors.append("hosts: \(error.localizedDescription)")
        }

        for browser in ChromiumBrowser.all {
            let url = paths.chromiumPolicyURL(for: browser)
            do {
                let existing = readPlist(at: url) ?? [:]
                let merged = BrowserPolicy.mergedChromium(existing: existing, domains: domains)
                if try writePlistIfChanged(merged, existing: existing, to: url) {
                    report.changedPolicyFiles.append(url.path)
                }
            } catch {
                report.errors.append("\(browser.name): \(error.localizedDescription)")
            }
        }

        if fileManager.fileExists(atPath: paths.firefoxAppURL.path) {
            let url = paths.firefoxPoliciesURL
            do {
                let existing = readJSON(at: url) ?? [:]
                let merged = BrowserPolicy.mergedFirefox(existing: existing, domains: domains)
                if try writeJSONIfChanged(merged, existing: existing, to: url) {
                    report.changedPolicyFiles.append(url.path)
                }
            } catch {
                report.errors.append("Firefox: \(error.localizedDescription)")
            }
        }

        if report.hostsChanged {
            flushDNS()
        }
        return report
    }

    /// Removes everything Focus Locker wrote. Other content stays.
    @discardableResult
    public func teardown() -> ApplyReport {
        var report = ApplyReport()
        do {
            report.hostsChanged = try writeHosts(domains: [])
        } catch {
            report.errors.append("hosts: \(error.localizedDescription)")
        }

        for browser in ChromiumBrowser.all {
            let url = paths.chromiumPolicyURL(for: browser)
            guard let existing = readPlist(at: url) else { continue }
            do {
                if let remaining = BrowserPolicy.strippedChromium(existing: existing) {
                    if try writePlistIfChanged(remaining, existing: existing, to: url) {
                        report.changedPolicyFiles.append(url.path)
                    }
                } else {
                    try fileManager.removeItem(at: url)
                    report.changedPolicyFiles.append(url.path)
                }
            } catch {
                report.errors.append("\(browser.name): \(error.localizedDescription)")
            }
        }

        let firefoxURL = paths.firefoxPoliciesURL
        if let existing = readJSON(at: firefoxURL) {
            do {
                if let remaining = BrowserPolicy.strippedFirefox(existing: existing) {
                    if try writeJSONIfChanged(remaining, existing: existing, to: firefoxURL) {
                        report.changedPolicyFiles.append(firefoxURL.path)
                    }
                } else {
                    try fileManager.removeItem(at: firefoxURL)
                    report.changedPolicyFiles.append(firefoxURL.path)
                }
            } catch {
                report.errors.append("Firefox: \(error.localizedDescription)")
            }
        }

        if report.hostsChanged {
            flushDNS()
        }
        return report
    }

    /// True when the hosts file currently contains exactly our block for these domains.
    public func hostsIsCurrent(domains: [String]) -> Bool {
        let existing = (try? String(contentsOf: paths.hostsURL, encoding: .utf8)) ?? ""
        return HostsSection.render(existing: existing, domains: domains) == existing
    }

    // MARK: - Hosts

    private func writeHosts(domains: [String]) throws -> Bool {
        let existing = (try? String(contentsOf: paths.hostsURL, encoding: .utf8)) ?? ""
        let updated = HostsSection.render(existing: existing, domains: domains)
        guard updated != existing else { return false }
        try writeAtomically(Data(updated.utf8), to: paths.hostsURL, permissions: 0o644)
        return true
    }

    private func flushDNS() {
        runner.run("/usr/bin/dscacheutil", ["-flushcache"])
        runner.run("/usr/bin/killall", ["-HUP", "mDNSResponder"])
    }

    // MARK: - Files

    private func readPlist(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? PropertyListSerialization.propertyList(from: data, format: nil)) as? [String: Any]
    }

    private func readJSON(at url: URL) -> [String: Any]? {
        guard let data = try? Data(contentsOf: url) else { return nil }
        return (try? JSONSerialization.jsonObject(with: data)) as? [String: Any]
    }

    private func writePlistIfChanged(_ value: [String: Any], existing: [String: Any], to url: URL) throws -> Bool {
        let fileExists = fileManager.fileExists(atPath: url.path)
        if fileExists, NSDictionary(dictionary: value).isEqual(to: existing) {
            try enforcePermissions(url, 0o644)
            return false
        }
        let data = try PropertyListSerialization.data(fromPropertyList: value, format: .xml, options: 0)
        try writeAtomically(data, to: url, permissions: 0o644)
        return true
    }

    private func writeJSONIfChanged(_ value: [String: Any], existing: [String: Any], to url: URL) throws -> Bool {
        if fileManager.fileExists(atPath: url.path), NSDictionary(dictionary: value).isEqual(to: existing) {
            return false
        }
        let data = try JSONSerialization.data(withJSONObject: value, options: [.prettyPrinted, .sortedKeys])
        try writeAtomically(data, to: url, permissions: 0o644)
        return true
    }

    private func writeAtomically(_ data: Data, to url: URL, permissions: Int) throws {
        let directory = url.deletingLastPathComponent()
        if !fileManager.fileExists(atPath: directory.path) {
            try fileManager.createDirectory(
                at: directory,
                withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o755]
            )
        }
        try data.write(to: url, options: .atomic)
        try enforcePermissions(url, permissions)
    }

    /// Makes the file read-only for normal users (root:wheel when running as root).
    private func enforcePermissions(_ url: URL, _ permissions: Int) throws {
        var attributes: [FileAttributeKey: Any] = [.posixPermissions: permissions]
        if getuid() == 0 {
            attributes[.ownerAccountID] = 0
            attributes[.groupOwnerAccountID] = 0
        }
        try fileManager.setAttributes(attributes, ofItemAtPath: url.path)
    }
}
