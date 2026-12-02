import Foundation

/// Everything the root daemon remembers. Lives in a root-only file.
///
/// Older versions stored keys that are now ignored on load and dropped on the next save:
/// - v1: a friend passcode hash (`passcode`, `failedPasscodeAttempts`, `passcodeLockedUntil`).
/// - v1, v2: `unlockRequest`, the 24-hour site-unlock timer (removed in daemon 3.2.0).
///   A saved timer, even an open one, unlocks nothing: only the tap challenge does.
public struct EnforcerState: Codable, Equatable, Sendable {
    public static let currentVersion = 3

    public var version: Int
    public var domains: [String]
    public var pausedUntil: Date?
    public var uninstallAuthorizedUntil: Date?

    public init(
        version: Int = EnforcerState.currentVersion,
        domains: [String],
        pausedUntil: Date? = nil,
        uninstallAuthorizedUntil: Date? = nil
    ) {
        self.version = version
        self.domains = domains
        self.pausedUntil = pausedUntil
        self.uninstallAuthorizedUntil = uninstallAuthorizedUntil
    }

    public static func initial() -> EnforcerState {
        EnforcerState(domains: DefaultBlocklist.domains)
    }
}

/// Loads and saves the daemon state. A missing or broken file falls back to
/// the default block list (fail closed), never to "nothing blocked".
public final class EnforcerStateStore: @unchecked Sendable {
    public let url: URL
    private let fileManager: FileManager

    public init(url: URL, fileManager: FileManager = .default) {
        self.url = url
        self.fileManager = fileManager
    }

    public func load() -> EnforcerState {
        guard let data = try? Data(contentsOf: url) else {
            return .initial()
        }
        do {
            var state = try JSONCoding.decoder.decode(EnforcerState.self, from: data)
            state.domains = DomainNormalizer.normalizeList(state.domains).valid
            state.version = EnforcerState.currentVersion
            return state
        } catch {
            let backup = url.deletingLastPathComponent()
                .appendingPathComponent("state.corrupt-\(Int(Date().timeIntervalSince1970)).json")
            try? fileManager.moveItem(at: url, to: backup)
            return .initial()
        }
    }

    public func save(_ state: EnforcerState) throws {
        let directory = url.deletingLastPathComponent()
        try fileManager.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        let data = try JSONCoding.encoder.encode(state)
        try data.write(to: url, options: .atomic)
        try fileManager.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
    }
}

public enum JSONCoding {
    public static var encoder: JSONEncoder {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        encoder.dateEncodingStrategy = .iso8601
        encoder.dataEncodingStrategy = .base64
        return encoder
    }

    public static var decoder: JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        decoder.dataDecodingStrategy = .base64
        return decoder
    }
}
