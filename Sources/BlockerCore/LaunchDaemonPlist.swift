import Foundation

/// The LaunchDaemon definition. The daemon re-writes it if it goes missing.
public enum LaunchDaemonPlist {
    public static func dictionary(binaryPath: String = EnforcerConstants.installedBinaryPath) -> [String: Any] {
        [
            "Label": EnforcerConstants.label,
            "ProgramArguments": [binaryPath, "--daemon"],
            "MachServices": [EnforcerConstants.machServiceName: true],
            "RunAtLoad": true,
            "KeepAlive": true,
            "ThrottleInterval": 5,
            "AssociatedBundleIdentifiers": [EnforcerConstants.appBundleID],
            "StandardErrorPath": "/Library/Logs/FocusLocker/enforcer.log",
            "StandardOutPath": "/Library/Logs/FocusLocker/enforcer.log"
        ]
    }

    public static func data(binaryPath: String = EnforcerConstants.installedBinaryPath) throws -> Data {
        try PropertyListSerialization.data(fromPropertyList: dictionary(binaryPath: binaryPath), format: .xml, options: 0)
    }
}
