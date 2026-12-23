import Foundation
#if canImport(Glibc)
import Glibc
#elseif canImport(Musl)
import Musl
#elseif canImport(Darwin)
import Darwin
#endif

public enum PushEnvironment: String, Codable, Sendable, CaseIterable {
    case production
    case sandbox
}

public struct GatewayRecord: Codable, Sendable, Equatable {
    public var id: String
    public var created: Date
    public var lastSeen: Date
}

public struct DeviceRecord: Codable, Sendable, Equatable {
    public var gateway: String
    public var device: String
    public var voipToken: String?
    public var alertToken: String?
    /// An Android app's FCM registration token (`topic` is then its package; `environment` is
    /// production and unused). A record holds either APNs tokens or this.
    public var fcmToken: String?
    public var topic: String
    public var environment: PushEnvironment
    public var updated: Date

    enum CodingKeys: String, CodingKey {
        case gateway, device, voipToken, alertToken, fcmToken, topic, environment, updated
    }

    public init(
        gateway: String, device: String, voipToken: String?, alertToken: String?, fcmToken: String? = nil,
        topic: String, environment: PushEnvironment, updated: Date
    ) {
        self.gateway = gateway
        self.device = device
        self.voipToken = voipToken
        self.alertToken = alertToken
        self.fcmToken = fcmToken
        self.topic = topic
        self.environment = environment
        self.updated = updated
    }

    public var isAndroid: Bool { fcmToken != nil }

    // Absent APNs tokens are written as explicit nulls so the file shows every field; fcmToken only
    // when there is one (files written before Android stay byte-for-byte the same).
    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(gateway, forKey: .gateway)
        try c.encode(device, forKey: .device)
        try c.encode(voipToken, forKey: .voipToken)
        try c.encode(alertToken, forKey: .alertToken)
        try c.encodeIfPresent(fcmToken, forKey: .fcmToken)
        try c.encode(topic, forKey: .topic)
        try c.encode(environment, forKey: .environment)
        try c.encode(updated, forKey: .updated)
    }
}

public enum TokenKind: Sendable {
    case voip
    case alert
    case fcm
}

/// The contents of `relay.json`.
public struct StoreFile: Codable, Sendable, Equatable {
    public var version: Int
    public var gateways: [GatewayRecord]
    public var devices: [DeviceRecord]
}

public struct StoreError: Error, CustomStringConvertible {
    public let description: String
}

/// Owns `$RELAY_DATA/relay.json`. Every change is written at once (temp file + rename).
public actor RelayStore {
    public static let fileName = "relay.json"
    static let lastSeenInterval: TimeInterval = 3600

    public nonisolated let directory: String
    public nonisolated var path: String { directory + "/" + Self.fileName }

    private var gateways: [String: GatewayRecord] = [:]
    /// Keyed by gateway id, then device id: a device under another gateway is a separate record.
    private var devices: [String: [String: DeviceRecord]] = [:]

    public init(directory: String) throws {
        self.directory = directory
        try Self.prepareDirectory(directory)
        let path = directory + "/" + Self.fileName
        if FileManager.default.fileExists(atPath: path) {
            let data = try Data(contentsOf: URL(fileURLWithPath: path))
            let file = try Self.decoder().decode(StoreFile.self, from: data)
            guard file.version == 1 else {
                throw StoreError(description: "\(path): unsupported version \(file.version)")
            }
            for gateway in file.gateways {
                gateways[gateway.id] = gateway
            }
            for device in file.devices {
                devices[device.gateway, default: [:]][device.device] = device
            }
        }
    }

    // MARK: Gateways

    public func gatewayExists(_ id: String) -> Bool {
        gateways[id] != nil
    }

    /// Creates the gateway if it is new. Returns true when it was created.
    @discardableResult
    public func createGateway(_ id: String, now: Date) throws -> Bool {
        guard gateways[id] == nil else { return false }
        gateways[id] = GatewayRecord(id: id, created: now, lastSeen: now)
        try save()
        return true
    }

    /// Updates `lastSeen`, at most once an hour.
    public func touchGateway(_ id: String, now: Date) throws {
        guard var gateway = gateways[id], now.timeIntervalSince(gateway.lastSeen) >= Self.lastSeenInterval else { return }
        gateway.lastSeen = now
        gateways[id] = gateway
        try save()
    }

    // MARK: Devices

    public func device(gateway: String, device: String) -> DeviceRecord? {
        devices[gateway]?[device]
    }

    public func upsert(_ record: DeviceRecord) throws {
        devices[record.gateway, default: [:]][record.device] = record
        try save()
    }

    /// Deletes the record; returns false when there was none.
    @discardableResult
    public func deleteDevice(gateway: String, device: String) throws -> Bool {
        guard devices[gateway]?[device] != nil else { return false }
        devices[gateway]?[device] = nil
        if devices[gateway]?.isEmpty == true { devices[gateway] = nil }
        try save()
        return true
    }

    /// Removes one token after APNs rejected it, only if the record still holds that token
    /// (a newer PUT may have replaced it meanwhile). Deletes the record when no token is left.
    public func removeToken(gateway: String, device: String, kind: TokenKind, token: String) throws {
        guard var record = devices[gateway]?[device] else { return }
        switch kind {
        case .voip:
            guard record.voipToken == token else { return }
            record.voipToken = nil
        case .alert:
            guard record.alertToken == token else { return }
            record.alertToken = nil
        case .fcm:
            guard record.fcmToken == token else { return }
            record.fcmToken = nil
        }
        if record.voipToken == nil && record.alertToken == nil && record.fcmToken == nil {
            try deleteDevice(gateway: gateway, device: device)
        } else {
            try upsert(record)
        }
    }

    public func snapshot() -> StoreFile {
        StoreFile(
            version: 1,
            gateways: gateways.values.sorted { $0.id < $1.id },
            devices: devices.values.flatMap { $0.values }.sorted {
                ($0.gateway, $0.device) < ($1.gateway, $1.device)
            }
        )
    }

    // MARK: File

    private func save() throws {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let data = try encoder.encode(snapshot())
        try Self.atomicWrite(data, to: path, directory: directory)
    }

    static func decoder() -> JSONDecoder {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }

    static func prepareDirectory(_ directory: String) throws {
        var isDirectory: ObjCBool = false
        if !FileManager.default.fileExists(atPath: directory, isDirectory: &isDirectory) {
            try FileManager.default.createDirectory(
                atPath: directory, withIntermediateDirectories: true,
                attributes: [.posixPermissions: 0o700]
            )
        } else if !isDirectory.boolValue {
            throw StoreError(description: "\(directory) is not a directory")
        }
        guard chmod(directory, 0o700) == 0 else {
            throw StoreError(description: "cannot set mode 0700 on \(directory) (errno \(errno))")
        }
    }

    static func atomicWrite(_ data: Data, to path: String, directory: String) throws {
        let temp = directory + "/." + fileName + ".tmp"
        let fd = open(temp, O_WRONLY | O_CREAT | O_TRUNC | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw StoreError(description: "cannot create \(temp) (errno \(errno))") }
        var ok = fchmod(fd, 0o600) == 0
        if ok {
            ok = data.withUnsafeBytes { raw -> Bool in
                var offset = 0
                while offset < raw.count {
                    let written = write(fd, raw.baseAddress! + offset, raw.count - offset)
                    if written < 0 {
                        if errno == EINTR { continue }
                        return false
                    }
                    offset += written
                }
                return true
            }
        }
        if ok { ok = fsync(fd) == 0 }
        let savedErrno = errno
        close(fd)
        guard ok else {
            unlink(temp)
            throw StoreError(description: "cannot write \(temp) (errno \(savedErrno))")
        }
        guard rename(temp, path) == 0 else {
            let renameErrno = errno
            unlink(temp)
            throw StoreError(description: "cannot rename \(temp) (errno \(renameErrno))")
        }
        // Make the rename durable.
        let dirFD = open(directory, O_RDONLY | O_CLOEXEC)
        if dirFD >= 0 {
            _ = fsync(dirFD)
            close(dirFD)
        }
    }
}
