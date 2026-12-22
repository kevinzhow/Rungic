import APNSCore
import Foundation

/// The `rl` object of a call push.
public struct RLCall: Codable, Sendable, Equatable {
    public var v: Int
    public var kind: String
    public var call: String
    public var sealed: String?
}

/// The `rl` object of an SMS push.
public struct RLSMS: Codable, Sendable, Equatable {
    public var v: Int
    public var kind: String
    public var count: Int
    public var sealed: String?
}

public struct CallPayload: Codable, Sendable, Equatable {
    public var rl: RLCall
}

public struct SMSPayload: Codable, Sendable, Equatable {
    public var rl: RLSMS
}

/// Builds the two notifications the relay sends. Payloads come only from these types.
public enum RelayNotifications {
    public static let smsTitle = "Rungic Link"
    public static let smsExpiry = 24 * 3600

    public static func smsBody(count: Int) -> String {
        count == 1 ? "新短信" : "\(count) 条新短信"
    }

    /// VoIP push: topic `<appTopic>.voip`, priority 10, expiration 0.
    public static func call(
        appTopic: String, call: String, sealed: String?, apnsID: UUID
    ) -> APNSVoIPNotification<CallPayload> {
        APNSVoIPNotification(
            expiration: .immediately,
            priority: .immediately,
            appID: appTopic,
            payload: CallPayload(rl: RLCall(v: 1, kind: "call", call: call, sealed: sealed)),
            apnsID: apnsID
        )
    }

    /// Alert push for new SMS: no collapse id, so each SMS stays its own notification.
    public static func sms(
        appTopic: String, count: Int, sealed: String?, now: Date, apnsID: UUID
    ) -> APNSAlertNotification<SMSPayload> {
        APNSAlertNotification(
            alert: APNSAlertNotificationContent(
                title: .raw(smsTitle),
                body: .raw(smsBody(count: count))
            ),
            expiration: .timeIntervalSince1970InSeconds(Int(now.timeIntervalSince1970) + smsExpiry),
            priority: .immediately,
            topic: appTopic,
            payload: SMSPayload(rl: RLSMS(v: 1, kind: "sms", count: count, sealed: sealed)),
            sound: .default,
            threadID: "sms",
            mutableContent: 1,
            apnsID: apnsID
        )
    }
}

/// The APNs clients, one per environment. Production wraps VaporAPNS clients; tests pass a fake
/// `APNSClientProtocol` that records the requests.
public struct APNSClients: Sendable {
    public var production: any APNSClientProtocol
    public var sandbox: any APNSClientProtocol

    public init(production: any APNSClientProtocol, sandbox: any APNSClientProtocol) {
        self.production = production
        self.sandbox = sandbox
    }

    public func client(for environment: PushEnvironment) -> any APNSClientProtocol {
        switch environment {
        case .production: production
        case .sandbox: sandbox
        }
    }
}

/// The outcome of one APNs send, reduced to what the relay answers and logs.
public enum PushOutcome: Sendable, Equatable {
    case sent(apnsID: String)
    /// APNs answered with an error status. `reason` is the APNs reason string, if any.
    case rejected(status: Int, reason: String?)
    /// No answer from APNs (connection, TLS, timeout, ...).
    case unreachable

    /// Reasons that mean the token itself is dead for this topic.
    public static let invalidTokenReasons: Set<String> = ["BadDeviceToken", "Unregistered", "DeviceTokenNotForTopic"]
}

enum PushSender {
    static func outcome(_ body: () async throws -> APNSResponse, fallbackID: UUID) async -> PushOutcome {
        do {
            let response = try await body()
            return .sent(apnsID: (response.apnsID ?? fallbackID).uuidString.lowercased())
        } catch let error as APNSError {
            return .rejected(status: error.responseStatus, reason: error.reason?.reason)
        } catch {
            return .unreachable
        }
    }

    static func sendCall(
        _ notification: APNSVoIPNotification<CallPayload>, token: String, client: any APNSClientProtocol
    ) async -> PushOutcome {
        await outcome({ try await client.sendVoIPNotification(notification, deviceToken: token) },
                      fallbackID: notification.apnsID ?? UUID())
    }

    static func sendSMS(
        _ notification: APNSAlertNotification<SMSPayload>, token: String, client: any APNSClientProtocol
    ) async -> PushOutcome {
        await outcome({ try await client.sendAlertNotification(notification, deviceToken: token) },
                      fallbackID: notification.apnsID ?? UUID())
    }
}
