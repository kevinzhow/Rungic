import Foundation
import NIOConcurrencyHelpers
import NIOCore
import Vapor

/// Where the per-request JSON lines go. Production writes to stdout; tests capture them.
public protocol LogSink: Sendable {
    func write(line: String)
}

public struct StdoutSink: LogSink {
    public init() {}
    public func write(line: String) {
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
    }
}

public enum LogRoute: String, Codable, Sendable {
    case health, put, delete, call, sms
}

/// One line per request. Holds only prefixes of ids and APNs / FCM metadata: never tokens, `sealed`,
/// call ids, certificates or the keys.
public struct RequestLogLine: Codable, Sendable {
    public var t: String
    public var gw: String?
    public var dev: String?
    public var route: LogRoute?
    public var status: Int
    public var apns: Int?
    public var reason: String?
    public var apnsId: String?
    /// FCM's HTTP status, on an Android device's push only (`reason` is then FCM's error code).
    public var fcm: Int?
    public var ms: Int
    public var limited: Bool
    /// Truncated source address (/24 or /48); present only on new-gateway creation and on 429.
    public var ip: String?
    /// Present (true) only on the request that created the gateway.
    public var newGateway: Bool?

    enum CodingKeys: String, CodingKey {
        case t, gw, dev, route, status, apns, reason, apnsId, fcm, ms, limited, ip, newGateway
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(t, forKey: .t)
        try c.encode(gw, forKey: .gw)
        try c.encode(dev, forKey: .dev)
        try c.encode(route, forKey: .route)
        try c.encode(status, forKey: .status)
        try c.encode(apns, forKey: .apns)
        try c.encode(reason, forKey: .reason)
        try c.encode(apnsId, forKey: .apnsId)
        try c.encodeIfPresent(fcm, forKey: .fcm)
        try c.encode(ms, forKey: .ms)
        try c.encode(limited, forKey: .limited)
        try c.encodeIfPresent(ip, forKey: .ip)
        try c.encodeIfPresent(newGateway, forKey: .newGateway)
    }
}

/// Per-request facts collected by the handlers for the log line.
final class RequestLogInfo: Sendable {
    struct Fields {
        var gateway: String?
        var device: String?
        var route: LogRoute?
        var apnsStatus: Int?
        var apnsReason: String?
        var apnsID: String?
        var fcmStatus: Int?
        var limited = false
        var sourceIP: String?
        var newGateway = false
    }

    private let fields = NIOLockedValueBox(Fields())

    func update(_ body: (inout Fields) -> Void) {
        fields.withLockedValue { body(&$0) }
    }

    var snapshot: Fields { fields.withLockedValue { $0 } }
}

struct RequestLogInfoKey: StorageKey {
    typealias Value = RequestLogInfo
}

extension Request {
    var logInfo: RequestLogInfo {
        if let info = storage[RequestLogInfoKey.self] { return info }
        let info = RequestLogInfo()
        storage[RequestLogInfoKey.self] = info
        return info
    }
}

/// Outermost middleware: times the request and writes its line after the error middleware has
/// produced the final status.
struct RequestLogMiddleware: AsyncMiddleware {
    let sink: any LogSink
    let now: @Sendable () -> Date

    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        let info = request.logInfo
        let started = ContinuousClock.now
        let status: Int
        let response: Response
        do {
            response = try await next.respond(to: request)
            status = Int(response.status.code)
        } catch {
            // The error middleware sits inside this one; reaching here is unexpected.
            status = (error as? any AbortError).map { Int($0.status.code) } ?? 500
            write(info.snapshot, status: status, started: started)
            throw error
        }
        write(info.snapshot, status: status, started: started)
        return response
    }

    private func write(_ fields: RequestLogInfo.Fields, status: Int, started: ContinuousClock.Instant) {
        let elapsed = ContinuousClock.now - started
        let ms = Int(elapsed.components.seconds * 1000 + elapsed.components.attoseconds / 1_000_000_000_000_000)
        let showIP = fields.limited || fields.newGateway
        let line = RequestLogLine(
            t: Date.ISO8601FormatStyle(includingFractionalSeconds: true).format(now()),
            gw: fields.gateway.map { String($0.prefix(8)) },
            dev: fields.device.map { String($0.prefix(8)) },
            route: fields.route,
            status: status,
            apns: fields.apnsStatus,
            reason: fields.apnsReason,
            apnsId: fields.apnsID,
            fcm: fields.fcmStatus,
            ms: ms,
            limited: fields.limited,
            ip: showIP ? fields.sourceIP.map(truncatedIP) : nil,
            newGateway: fields.newGateway ? true : nil
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        guard let data = try? encoder.encode(line) else { return }
        sink.write(line: String(decoding: data, as: UTF8.self))
    }
}

/// IPv4 -> a.b.c.0/24, IPv6 -> first 48 bits + "::/48". IPv4-mapped IPv6 is treated as IPv4.
public func truncatedIP(_ address: String) -> String {
    guard let socket = try? SocketAddress(ipAddress: address, port: 0) else { return "invalid" }
    var bytes: [UInt8]
    switch socket {
    case .v4(let v4):
        bytes = withUnsafeBytes(of: v4.address.sin_addr) { Array($0) }
    case .v6(let v6):
        bytes = withUnsafeBytes(of: v6.address.sin6_addr) { Array($0) }
        if bytes[0..<10].allSatisfy({ $0 == 0 }) && bytes[10] == 0xff && bytes[11] == 0xff {
            bytes = Array(bytes[12..<16])
        }
    default:
        return "invalid"
    }
    if bytes.count == 4 {
        return "\(bytes[0]).\(bytes[1]).\(bytes[2]).0/24"
    }
    let groups = stride(from: 0, to: 6, by: 2).map { String(UInt16(bytes[$0]) << 8 | UInt16(bytes[$0 + 1]), radix: 16) }
    return groups.joined(separator: ":") + "::/48"
}
