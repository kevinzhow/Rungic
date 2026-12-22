import APNSCore
import Foundation
import Vapor

/// Thrown by `apns-check` when APNs did not answer `BadDeviceToken`; the entrypoint exits 1.
public struct APNSCheckFailed: Error, CustomStringConvertible {
    public var description: String { "apns-check: APNs did not answer BadDeviceToken" }
}

public struct APNSCheckResult: Codable, Sendable, Equatable {
    public var environment: String
    public var kind: String
    public var status: Int?
    public var reason: String?

    public func encode(to encoder: Encoder) throws {
        var c = encoder.container(keyedBy: CodingKeys.self)
        try c.encode(environment, forKey: .environment)
        try c.encode(kind, forKey: .kind)
        try c.encode(status, forKey: .status)
        try c.encode(reason, forKey: .reason)
    }
}

/// `apns-check --environment production|sandbox --kind alert|voip`: sends one push to a token of
/// 64 zeros. A key that APNs accepts gets `BadDeviceToken` back; a bad key, team or topic gets
/// another reason (e.g. InvalidProviderToken, TopicDisallowed).
public struct APNSCheckCommand: AsyncCommand {
    public struct Signature: CommandSignature {
        @Option(name: "environment", help: "production or sandbox")
        var environment: String?

        @Option(name: "kind", help: "alert or voip")
        var kind: String?

        public init() {}
    }

    public static let invalidToken = String(repeating: "00", count: 32)

    let topic: String
    let clients: APNSClients

    public init(topic: String, clients: APNSClients) {
        self.topic = topic
        self.clients = clients
    }

    public var help: String { "Send one push to an invalid token to prove APNs authentication works." }

    public func run(using context: CommandContext, signature: Signature) async throws {
        guard let environment = PushEnvironment(rawValue: signature.environment ?? "") else {
            throw StartupError(description: "--environment must be production or sandbox")
        }
        guard let kind = signature.kind, kind == "alert" || kind == "voip" else {
            throw StartupError(description: "--kind must be alert or voip")
        }
        let result = await Self.check(environment: environment, kind: kind, topic: topic, clients: clients)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let line = String(decoding: try encoder.encode(result), as: UTF8.self)
        FileHandle.standardOutput.write(Data((line + "\n").utf8))
        guard result.reason == "BadDeviceToken" else { throw APNSCheckFailed() }
    }

    public static func check(
        environment: PushEnvironment, kind: String, topic: String, clients: APNSClients
    ) async -> APNSCheckResult {
        let client = clients.client(for: environment)
        let outcome: PushOutcome
        if kind == "voip" {
            let notification = RelayNotifications.call(appTopic: topic, call: "apns-check", sealed: nil, apnsID: UUID())
            outcome = await PushSender.sendCall(notification, token: invalidToken, client: client)
        } else {
            let notification = RelayNotifications.sms(appTopic: topic, count: 1, sealed: nil, now: Date(), apnsID: UUID())
            outcome = await PushSender.sendSMS(notification, token: invalidToken, client: client)
        }
        switch outcome {
        case .sent:
            return APNSCheckResult(environment: environment.rawValue, kind: kind, status: 200, reason: nil)
        case .rejected(let status, let reason):
            return APNSCheckResult(environment: environment.rawValue, kind: kind, status: status, reason: reason)
        case .unreachable:
            return APNSCheckResult(environment: environment.rawValue, kind: kind, status: nil, reason: "unreachable")
        }
    }
}
