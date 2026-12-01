import Foundation

/// Pure text editing of the Focus Locker block inside /etc/hosts.
/// Lines outside the managed block are never changed.
public enum HostsSection {
    public static let beginMarker = "# >>> focuslocker (managed by Focus Locker - do not edit) >>>"
    public static let endMarker = "# <<< focuslocker <<<"

    private static let beginPrefix = "# >>> focuslocker"
    private static let endPrefix = "# <<< focuslocker"

    /// The host names written for one domain: the domain plus www. and m. variants.
    public static func hostnames(for domain: String) -> [String] {
        if domain.hasPrefix("www.") || domain.hasPrefix("m.") {
            return [domain]
        }
        return [domain, "www.\(domain)", "m.\(domain)"]
    }

    /// The managed block (markers included) for these domains, or nil if there is nothing to block.
    public static func block(for domains: [String]) -> String? {
        var seen = Set<String>()
        var hosts: [String] = []
        for domain in domains {
            for host in hostnames(for: domain) where seen.insert(host).inserted {
                hosts.append(host)
            }
        }
        guard !hosts.isEmpty else { return nil }

        var lines = [beginMarker]
        for host in hosts {
            lines.append("0.0.0.0 \(host)")
            lines.append(":: \(host)")
        }
        lines.append(endMarker)
        return lines.joined(separator: "\n")
    }

    /// Returns the file contents with the managed block replaced (or added at the end).
    /// Passing an empty list removes the block. Calling it twice gives the same result.
    public static func render(existing: String, domains: [String]) -> String {
        let stripped = removingSection(from: existing)
        guard let block = block(for: domains) else { return stripped }

        var base = stripped
        if !base.isEmpty && !base.hasSuffix("\n") { base += "\n" }
        if !base.isEmpty { base += "\n" }
        return base + block + "\n"
    }

    /// Removes the managed block (including damaged blocks with a missing end marker).
    public static func removingSection(from text: String) -> String {
        guard text.contains(beginPrefix) || text.contains(endPrefix) else { return text }

        let hadTrailingNewline = text.hasSuffix("\n")
        var lines = text.components(separatedBy: "\n")
        if hadTrailingNewline { lines.removeLast() }

        var output: [String] = []
        var index = 0
        while index < lines.count {
            let line = lines[index]
            let trimmed = line.trimmingCharacters(in: .whitespaces)

            if trimmed.hasPrefix(beginPrefix) {
                // Look for the matching end marker.
                var end = index + 1
                var foundEnd = false
                while end < lines.count {
                    let candidate = lines[end].trimmingCharacters(in: .whitespaces)
                    if candidate.hasPrefix(endPrefix) { foundEnd = true; break }
                    if candidate.hasPrefix(beginPrefix) { break }
                    end += 1
                }

                if foundEnd {
                    index = end + 1
                } else {
                    // Damaged block: drop only lines that look like ours.
                    index += 1
                    while index < lines.count, isManagedEntry(lines[index]) {
                        index += 1
                    }
                }

                // Drop the blank separator line we add before the block.
                if output.last?.trimmingCharacters(in: .whitespaces).isEmpty == true {
                    output.removeLast()
                }
                continue
            }

            if trimmed.hasPrefix(endPrefix) {
                // Stray end marker.
                index += 1
                continue
            }

            output.append(line)
            index += 1
        }

        var result = output.joined(separator: "\n")
        if hadTrailingNewline || !result.isEmpty { result += "\n" }
        if result == "\n" { result = "" }
        return result
    }

    private static func isManagedEntry(_ line: String) -> Bool {
        let parts = line.split(whereSeparator: { $0 == " " || $0 == "\t" })
        guard parts.count == 2 else { return false }
        return parts[0] == "0.0.0.0" || parts[0] == "::"
    }
}
