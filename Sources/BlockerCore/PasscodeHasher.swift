import CommonCrypto
import Foundation
import Security

/// A salted PBKDF2-HMAC-SHA256 hash. The passcode itself is never stored.
public struct PasscodeRecord: Codable, Equatable, Sendable {
    public var algorithm: String
    public var iterations: Int
    public var salt: Data
    public var hash: Data

    public init(algorithm: String = "pbkdf2-sha256", iterations: Int, salt: Data, hash: Data) {
        self.algorithm = algorithm
        self.iterations = iterations
        self.salt = salt
        self.hash = hash
    }
}

public enum PasscodeError: Error, Equatable, LocalizedError {
    case tooShort(minimum: Int)
    case derivationFailed

    public var errorDescription: String? {
        switch self {
        case let .tooShort(minimum):
            return "Passcode needs at least \(minimum) characters."
        case .derivationFailed:
            return "Could not secure the passcode."
        }
    }
}

public struct PasscodeHasher: Sendable {
    public static let minimumLength = 4
    public static let defaultIterations = 310_000

    public let iterations: Int

    public init(iterations: Int = PasscodeHasher.defaultIterations) {
        self.iterations = iterations
    }

    public func makeRecord(for passcode: String) throws -> PasscodeRecord {
        guard passcode.count >= Self.minimumLength else {
            throw PasscodeError.tooShort(minimum: Self.minimumLength)
        }
        let salt = Self.randomBytes(count: 16)
        let hash = try Self.derive(passcode: passcode, salt: salt, iterations: iterations)
        return PasscodeRecord(iterations: iterations, salt: salt, hash: hash)
    }

    public func verify(_ passcode: String, against record: PasscodeRecord) -> Bool {
        guard record.algorithm == "pbkdf2-sha256", record.iterations > 0 else { return false }
        guard let candidate = try? Self.derive(passcode: passcode, salt: record.salt, iterations: record.iterations) else {
            return false
        }
        return Self.constantTimeEquals(candidate, record.hash)
    }

    static func derive(passcode: String, salt: Data, iterations: Int) throws -> Data {
        let password = Array(passcode.utf8).map { Int8(bitPattern: $0) }
        var derived = [UInt8](repeating: 0, count: 32)
        let status = salt.withUnsafeBytes { saltBuffer -> Int32 in
            CCKeyDerivationPBKDF(
                CCPBKDFAlgorithm(kCCPBKDF2),
                password,
                password.count,
                saltBuffer.bindMemory(to: UInt8.self).baseAddress,
                salt.count,
                CCPseudoRandomAlgorithm(kCCPRFHmacAlgSHA256),
                UInt32(iterations),
                &derived,
                derived.count
            )
        }
        guard status == kCCSuccess else { throw PasscodeError.derivationFailed }
        return Data(derived)
    }

    static func randomBytes(count: Int) -> Data {
        var bytes = [UInt8](repeating: 0, count: count)
        let status = SecRandomCopyBytes(kSecRandomDefault, count, &bytes)
        if status != errSecSuccess {
            for index in bytes.indices { bytes[index] = UInt8.random(in: 0...255) }
        }
        return Data(bytes)
    }

    static func constantTimeEquals(_ lhs: Data, _ rhs: Data) -> Bool {
        guard lhs.count == rhs.count else { return false }
        var difference: UInt8 = 0
        for (a, b) in zip(lhs, rhs) { difference |= a ^ b }
        return difference == 0
    }
}
