import Foundation

/// Everything the root daemon remembers. Lives in a root-only file.
public struct EnforcerState: Codable, Equatable, Sendable {
    public var version: Int
    public var domains: [String]
    public var passcode: PasscodeRecord?
    public var unlockRequest: UnlockRequest?
    public var pausedUntil: Date?
    public var uninstallAuthorizedUntil: Date?
    public var failedPasscodeAttempts: Int
    public var passcodeLockedUntil: Date?

    public init(
        version: Int = 1,
        domains: [String],
        passcode: PasscodeRecord? = nil,
        unlockRequest: UnlockRequest? = nil,
        pausedUntil: Date? = nil,
        uninstallAuthorizedUntil: Date? = nil,
        failedPasscodeAttempts: Int = 0,
        passcodeLockedUntil: Date? = nil
    ) {
        self.version = version
        self.domains = domains
        self.passcode = passcode
        self.unlockRequest = unlockRequest
        self.pausedUntil = pausedUntil
        self.uninstallAuthorizedUntil = uninstallAuthorizedUntil
        self.failedPasscodeAttempts = failedPasscodeAttempts
        self.passcodeLockedUntil = passcodeLockedUntil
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
