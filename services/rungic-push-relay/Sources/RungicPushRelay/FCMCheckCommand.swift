import Foundation
import Vapor

/// Thrown by `fcm-check` when FCM did not refuse the made-up token as invalid; the entrypoint exits 1.
public struct FCMCheckFailed: Error, CustomStringConvertible {
    public var description: String { "fcm-check: FCM did not answer INVALID_ARGUMENT or UNREGISTERED" }
}

public struct FCMCheckResult: Codable, Sendable, Equatable {
    public var status: Int?
    public var reason: String?

    public var passed: Bool { reason.map(FCMCheckCommand.accepted.contains) ?? false }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(status, forKey: .status)
        try c.encode(reason, forKey: .reason)
    }
}

/// `fcm-check`: sends one data message to a made-up registration token with the configured service
/// account, as `apns-check` does for APNs. An account whose OAuth2 token FCM accepts gets the token
/// refused (INVALID_ARGUMENT or UNREGISTERED); a bad key gets `oauth: …`, a project the account
/// may not send for gets PERMISSION_DENIED or SENDER_ID_MISMATCH.
public struct FCMCheckCommand: AsyncCommand {
    public struct Signature: CommandSignature {
        public init() {}
    }

    public static let invalidToken = "fcm-check:" + String(repeating: "0", count: 64)
    public static let accepted: Set<String> = ["INVALID_ARGUMENT", "UNREGISTERED"]

    let fcm: any FCMSending

    public init(fcm: any FCMSending) {
        self.fcm = fcm
    }

    public var help: String { "Send one FCM message to an invalid token to prove the service account works." }

    public func run(using context: CommandContext, signature: Signature) async throws {
        let result = await Self.check(fcm)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        FileHandle.standardOutput.write(Data((String(decoding: try encoder.encode(result), as: UTF8.self) + "\n").utf8))
        guard result.passed else { throw FCMCheckFailed() }
    }

    public static func check(_ fcm: any FCMSending) async -> FCMCheckResult {
        switch await fcm.send(AndroidNotifications.call(token: invalidToken, call: "fcm-check", sealed: nil)) {
        case .sent:
            return FCMCheckResult(status: 200, reason: nil)
        case .rejected(let status, let reason):
            return FCMCheckResult(status: status, reason: reason)
        case .unreachable:
            return FCMCheckResult(status: nil, reason: "unreachable")
        }
    }
}
