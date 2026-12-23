import Foundation

/// Settings read from the environment (see README).
public struct RelayConfig: Sendable {
    public var port: Int
    public var tlsCertPath: String
    public var tlsKeyPath: String
    public var apnsKeyPath: String
    public var apnsKeyID: String
    public var apnsTeamID: String
    /// The app bundle id; VoIP pushes use `topic + ".voip"`.
    public var topic: String
    public var dataDirectory: String
    /// The FCM service-account key file (Android pushes); nil: no Android pushes.
    public var fcmServiceAccountPath: String?
    /// The Android app's package (an Android registration's `topic`).
    public var androidPackage: String

    public static let defaultAndroidPackage = "com.rungic.link"
    /// Where the deployment mounts the service account (read-only, like the APNs key).
    public static let defaultFCMServiceAccount = "/opt/rungic-push-relay/fcm-service-account.json"

    public init(
        port: Int = 47400,
        tlsCertPath: String = "",
        tlsKeyPath: String = "",
        apnsKeyPath: String = "",
        apnsKeyID: String = "",
        apnsTeamID: String = "",
        topic: String,
        dataDirectory: String = "/data",
        fcmServiceAccountPath: String? = nil,
        androidPackage: String = RelayConfig.defaultAndroidPackage
    ) {
        self.port = port
        self.tlsCertPath = tlsCertPath
        self.tlsKeyPath = tlsKeyPath
        self.apnsKeyPath = apnsKeyPath
        self.apnsKeyID = apnsKeyID
        self.apnsTeamID = apnsTeamID
        self.topic = topic
        self.dataDirectory = dataDirectory
        self.fcmServiceAccountPath = fcmServiceAccountPath
        self.androidPackage = androidPackage
    }

    public struct MissingSetting: Error, CustomStringConvertible {
        public let name: String
        public var description: String { "environment variable \(name) is required" }
    }

    /// Reads the configuration. `needServer` is false for commands that only talk to APNs.
    public static func fromEnvironment(
        _ env: [String: String] = ProcessInfo.processInfo.environment,
        needServer: Bool = true
    ) throws -> RelayConfig {
        func required(_ name: String) throws -> String {
            guard let value = env[name], !value.isEmpty else { throw MissingSetting(name: name) }
            return value
        }
        var config = RelayConfig(
            apnsKeyPath: try required("APNS_KEY_PATH"),
            apnsKeyID: try required("APNS_KEY_ID"),
            apnsTeamID: try required("APNS_TEAM_ID"),
            topic: try required("APNS_TOPIC")
        )
        if let port = env["RELAY_PORT"], !port.isEmpty {
            guard let value = Int(port), (1...65535).contains(value) else { throw MissingSetting(name: "RELAY_PORT (1...65535)") }
            config.port = value
        }
        if let data = env["RELAY_DATA"], !data.isEmpty {
            config.dataDirectory = data
        }
        // FCM_SERVICE_ACCOUNT names the key file (it must then be readable); "off" turns Android
        // pushes off; unset: the default path when that file exists.
        switch env["FCM_SERVICE_ACCOUNT"] {
        case "off":
            config.fcmServiceAccountPath = nil
        case let path? where !path.isEmpty:
            config.fcmServiceAccountPath = path
        default:
            config.fcmServiceAccountPath = FileManager.default.fileExists(atPath: defaultFCMServiceAccount)
                ? defaultFCMServiceAccount : nil
        }
        if let package = env["FCM_PACKAGE"], !package.isEmpty {
            config.androidPackage = package
        }
        if needServer {
            config.tlsCertPath = try required("RELAY_TLS_CERT")
            config.tlsKeyPath = try required("RELAY_TLS_KEY")
        }
        return config
    }
}

/// Request limits. Fixed windows, kept in memory (a restart resets them).
public struct RelayLimits: Sendable {
    public var callsPerMinute = 10
    public var callsPerDay = 200
    public var smsPerMinute = 30
    public var smsPerDay = 500
    /// PUT and DELETE together.
    public var deviceChangesPerHour = 30
    public var newGatewaysPerIPPerHour = 10
    public var pushesPerSecond = 50

    public init() {}
}
