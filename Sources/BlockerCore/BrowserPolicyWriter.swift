import Foundation

/// Chromium-family browsers that read mandatory policy from
/// /Library/Managed Preferences/<bundle id>.plist.
public struct ChromiumBrowser: Equatable, Sendable {
    public let name: String
    public let bundleID: String

    public static let all: [ChromiumBrowser] = [
        ChromiumBrowser(name: "Google Chrome", bundleID: "com.google.Chrome"),
        ChromiumBrowser(name: "Chrome Beta", bundleID: "com.google.Chrome.beta"),
        ChromiumBrowser(name: "Chrome Canary", bundleID: "com.google.Chrome.canary"),
        ChromiumBrowser(name: "Brave", bundleID: "com.brave.Browser"),
        ChromiumBrowser(name: "Microsoft Edge", bundleID: "com.microsoft.Edge"),
        ChromiumBrowser(name: "Chromium", bundleID: "org.chromium.Chromium"),
        ChromiumBrowser(name: "Vivaldi", bundleID: "com.vivaldi.Vivaldi"),
        ChromiumBrowser(name: "Arc", bundleID: "company.thebrowser.Browser")
    ]
}

/// Builds and merges browser policy documents. Pure functions, no disk access.
public enum BrowserPolicy {
    /// Policy keys Focus Locker owns in Chromium plists.
    public static let chromiumKeys = ["URLBlocklist", "DnsOverHttpsMode", "BuiltInDnsClientEnabled"]

    /// Mandatory Chromium policy values.
    /// URLBlocklist: a bare domain blocks that domain and every subdomain.
    /// DnsOverHttpsMode "off" + BuiltInDnsClientEnabled false: Chrome must use the system resolver,
    /// which reads /etc/hosts.
    public static func chromiumPolicy(domains: [String]) -> [String: Any] {
        [
            "URLBlocklist": domains,
            "DnsOverHttpsMode": "off",
            "BuiltInDnsClientEnabled": false
        ]
    }

    /// Merges our keys into an existing policy dictionary (other keys stay).
    public static func mergedChromium(existing: [String: Any], domains: [String]) -> [String: Any] {
        var merged = existing
        for (key, value) in chromiumPolicy(domains: domains) {
            merged[key] = value
        }
        return merged
    }

    /// Removes our keys. Returns nil when nothing else is left (file can be deleted).
    public static func strippedChromium(existing: [String: Any]) -> [String: Any]? {
        var stripped = existing
        for key in chromiumKeys { stripped.removeValue(forKey: key) }
        return stripped.isEmpty ? nil : stripped
    }

    /// Firefox WebsiteFilter patterns for a domain and its subdomains.
    public static func firefoxPatterns(for domain: String) -> [String] {
        ["*://\(domain)/*", "*://*.\(domain)/*"]
    }

    /// Merges our Firefox policies into an existing policies.json document.
    public static func mergedFirefox(existing: [String: Any], domains: [String]) -> [String: Any] {
        var document = existing
        var policies = document["policies"] as? [String: Any] ?? [:]
        policies["WebsiteFilter"] = ["Block": domains.flatMap(firefoxPatterns(for:))]
        policies["DNSOverHTTPS"] = ["Enabled": false, "Locked": true]
        document["policies"] = policies
        return document
    }

    public static func strippedFirefox(existing: [String: Any]) -> [String: Any]? {
        var document = existing
        var policies = document["policies"] as? [String: Any] ?? [:]
        policies.removeValue(forKey: "WebsiteFilter")
        policies.removeValue(forKey: "DNSOverHTTPS")
        if policies.isEmpty {
            document.removeValue(forKey: "policies")
        } else {
            document["policies"] = policies
        }
        return document.isEmpty ? nil : document
    }
}
