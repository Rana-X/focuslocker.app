import Foundation

/// The sites blocked on first install.
public enum DefaultBlocklist {
    public static let domains: [String] = [
        "youtube.com",
        "m.youtube.com",
        "music.youtube.com",
        "youtu.be",
        "youtube-nocookie.com",
        "youtubei.googleapis.com",
        "youtube.googleapis.com",
        "ytimg.com",
        "i.ytimg.com",
        "googlevideo.com"
    ]
}

public enum DomainNormalizationError: Error, Equatable, LocalizedError {
    case empty
    case invalid(String)

    public var errorDescription: String? {
        switch self {
        case .empty:
            return "Type a website, like youtube.com."
        case let .invalid(input):
            return "\"\(input)\" is not a website name."
        }
    }
}

/// Turns user input like "https://WWW.YouTube.com/watch?v=x" into "youtube.com".
public enum DomainNormalizer {
    /// Domains that must never be blocked because blocking them breaks the Mac or this tool.
    public static let protectedDomains: Set<String> = [
        "localhost", "apple.com", "icloud.com", "local"
    ]

    public static func normalize(_ rawInput: String) throws -> String {
        var text = rawInput.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !text.isEmpty else { throw DomainNormalizationError.empty }

        // Strip a scheme such as https:// or a bare //.
        if let schemeRange = text.range(of: "://") {
            text = String(text[schemeRange.upperBound...])
        } else if text.hasPrefix("//") {
            text = String(text.dropFirst(2))
        }

        // Cut at the first path, query, or fragment character.
        if let cut = text.firstIndex(where: { $0 == "/" || $0 == "?" || $0 == "#" }) {
            text = String(text[..<cut])
        }

        // Drop user info (user:pass@host).
        if let at = text.lastIndex(of: "@") {
            text = String(text[text.index(after: at)...])
        }

        // Drop a port.
        if let colon = text.lastIndex(of: ":") {
            let port = text[text.index(after: colon)...]
            guard port.allSatisfy(\.isNumber) else {
                throw DomainNormalizationError.invalid(rawInput)
            }
            text = String(text[..<colon])
        }

        // Wildcards like *.youtube.com mean the same thing as youtube.com for us.
        while text.hasPrefix("*.") { text.removeFirst(2) }
        while text.hasPrefix(".") { text.removeFirst() }
        while text.hasSuffix(".") { text.removeLast() }

        if text.hasPrefix("www.") {
            text.removeFirst(4)
        }

        guard isValidHostname(text) else {
            throw DomainNormalizationError.invalid(rawInput)
        }

        return text
    }

    /// Normalizes and de-duplicates a list, preserving the first-seen order.
    public static func normalizeList(_ inputs: [String]) -> (valid: [String], rejected: [String]) {
        var seen = Set<String>()
        var valid: [String] = []
        var rejected: [String] = []
        for input in inputs {
            do {
                let domain = try normalize(input)
                if seen.insert(domain).inserted {
                    valid.append(domain)
                }
            } catch {
                rejected.append(input)
            }
        }
        return (valid, rejected)
    }

    static func isValidHostname(_ host: String) -> Bool {
        guard host.count <= 253 else { return false }
        guard !protectedDomains.contains(host) else { return false }

        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        // Need at least name + TLD, e.g. youtube.com.
        guard labels.count >= 2 else { return false }

        // Reject raw IP addresses: the hosts file cannot block those.
        if labels.allSatisfy({ $0.allSatisfy(\.isNumber) }) { return false }

        let allowed = Set("abcdefghijklmnopqrstuvwxyz0123456789-")
        for label in labels {
            guard !label.isEmpty, label.count <= 63 else { return false }
            guard label.allSatisfy({ allowed.contains($0) }) else { return false }
            guard label.first != "-", label.last != "-" else { return false }
        }

        // TLD must contain a letter.
        guard let tld = labels.last, tld.contains(where: \.isLetter) else { return false }
        return true
    }
}
