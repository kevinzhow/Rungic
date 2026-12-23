import APNSCore
import Foundation
import Vapor

/// Everything the routes need. Built once at startup (or per test).
public final class RelayService: Sendable {
    public let topic: String
    public let limits: RelayLimits
    public let store: RelayStore
    public let limiter: RateLimiter
    public let clients: APNSClients
    /// Android pushes; nil when the relay has no FCM service account (registrations are kept, pushes
    /// answer 503 until it has one).
    public let fcm: (any FCMSending)?
    /// The Android app's package, the `topic` of an Android registration.
    public let androidPackage: String
    public let identity: any ClientIdentifying
    public let sink: any LogSink
    public let now: @Sendable () -> Date

    public init(
        topic: String,
        limits: RelayLimits = RelayLimits(),
        store: RelayStore,
        limiter: RateLimiter = RateLimiter(),
        clients: APNSClients,
        fcm: (any FCMSending)? = nil,
        androidPackage: String = RelayConfig.defaultAndroidPackage,
        identity: any ClientIdentifying,
        sink: any LogSink = StdoutSink(),
        now: @escaping @Sendable () -> Date = { Date() }
    ) {
        self.topic = topic
        self.limits = limits
        self.store = store
        self.limiter = limiter
        self.clients = clients
        self.fcm = fcm
        self.androidPackage = androidPackage
        self.identity = identity
        self.sink = sink
        self.now = now
    }
}

/// Installs the middleware (request log + JSON errors, no Vapor route logging) and the routes.
public func installRelay(on app: Application, service: RelayService) {
    app.middleware = Middlewares()
    app.middleware.use(RequestLogMiddleware(sink: service.sink, now: service.now))
    app.middleware.use(RelayErrorMiddleware())
    RelayRoutes(service: service).register(on: app)
}

// MARK: - Bodies

/// An iPhone: `voipToken` and/or `alertToken`, the app's bundle id and the APNs environment.
/// An Android app: `fcmToken` and its package; no APNs tokens, no environment.
struct DeviceBody: Content {
    var voipToken: String?
    var alertToken: String?
    var fcmToken: String?
    var topic: String
    var environment: String?
}

struct CallBody: Content {
    var call: String
    var sealed: String?
}

struct SMSBody: Content {
    var count: Int
    var sealed: String?
}

/// `apnsId` for an iPhone, `fcmId` (FCM's message name) for an Android app.
struct PushResult: Content {
    var apnsId: String?
    var fcmId: String?
}

struct HealthBody: Content {
    var ok: Bool
}

// MARK: - Validation

enum Validate {
    static let maxSealed = 3000

    static func isLowerHex(_ s: String) -> Bool {
        s.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
    }

    static func device(_ raw: String?) throws -> String {
        guard let raw, raw.utf8.count == 64, isLowerHex(raw) else {
            throw RelayError.invalid("device must be 64 lowercase hex characters")
        }
        return raw
    }

    /// Hex, even length, 32...400 characters. Stored lowercase.
    static func token(_ raw: String?, name: String) throws -> String? {
        guard let raw else { return nil }
        let lower = raw.lowercased()
        guard (32...400).contains(lower.utf8.count), lower.utf8.count % 2 == 0, isLowerHex(lower) else {
            throw RelayError.invalid("\(name) must be hex, even length, 32 to 400 characters")
        }
        return lower
    }

    /// FCM registration tokens are opaque: URL-safe base64 characters and ':', 32...4096 characters.
    static func fcmToken(_ raw: String) throws -> String {
        let allowed = raw.utf8.allSatisfy {
            (0x30...0x39).contains($0) || (0x41...0x5a).contains($0) || (0x61...0x7a).contains($0)
                || $0 == 0x2d || $0 == 0x5f || $0 == 0x3a
        }
        guard (32...4096).contains(raw.utf8.count), allowed else {
            throw RelayError.invalid("fcmToken must be 32 to 4096 characters of A-Z a-z 0-9 - _ :")
        }
        return raw
    }

    static func sealed(_ raw: String?) throws -> String? {
        guard let raw else { return nil }
        guard !raw.isEmpty, raw.utf8.count <= maxSealed, Data(base64Encoded: raw) != nil else {
            throw RelayError.invalid("sealed must be base64, at most \(maxSealed) characters")
        }
        return raw
    }
}

// MARK: - Routes

struct RelayRoutes: Sendable {
    let service: RelayService

    func register(on app: Application) {
        let v1 = app.grouped("v1")
        v1.get("health", use: health)
        let device = v1.grouped("devices", ":device")
        device.put(use: putDevice)
        device.delete(use: deleteDevice)
        device.post("call", use: call)
        device.post("sms", use: sms)
    }

    @Sendable func health(_ req: Request) async throws -> HealthBody {
        let context = service.identity.context(for: req)
        req.logInfo.update {
            $0.route = .health
            $0.gateway = context.gatewayID
        }
        return HealthBody(ok: true)
    }

    @Sendable func putDevice(_ req: Request) async throws -> HTTPStatus {
        req.logInfo.update { $0.route = .put }
        let gateway = try authenticate(req)
        let device = try deviceParameter(req)
        let body = try req.content.decode(DeviceBody.self)
        if let fcm = body.fcmToken {
            guard body.voipToken == nil, body.alertToken == nil else {
                throw RelayError.invalid("an Android device has fcmToken only")
            }
            let token = try Validate.fcmToken(fcm)
            guard body.topic == service.androidPackage else {
                throw RelayError.invalid("topic does not match this relay's Android package")
            }
            try await admit(req, gateway: gateway)
            try await limit(req, [deviceChangeRule(gateway)])
            try await service.store.upsert(DeviceRecord(
                gateway: gateway, device: device, voipToken: nil, alertToken: nil, fcmToken: token,
                topic: body.topic, environment: .production, updated: service.now()
            ))
            return .noContent
        }
        let voip = try Validate.token(body.voipToken, name: "voipToken")
        let alert = try Validate.token(body.alertToken, name: "alertToken")
        guard voip != nil || alert != nil else {
            throw RelayError.invalid("at least one of voipToken and alertToken is required")
        }
        guard body.topic == service.topic else {
            throw RelayError.invalid("topic does not match this relay")
        }
        guard let environment = body.environment.flatMap(PushEnvironment.init(rawValue:)) else {
            throw RelayError.invalid("environment must be production or sandbox")
        }
        try await admit(req, gateway: gateway)
        try await limit(req, [deviceChangeRule(gateway)])
        try await service.store.upsert(DeviceRecord(
            gateway: gateway, device: device, voipToken: voip, alertToken: alert,
            topic: body.topic, environment: environment, updated: service.now()
        ))
        return .noContent
    }

    @Sendable func deleteDevice(_ req: Request) async throws -> HTTPStatus {
        req.logInfo.update { $0.route = .delete }
        let gateway = try authenticate(req)
        let device = try deviceParameter(req)
        try await admit(req, gateway: gateway)
        try await limit(req, [deviceChangeRule(gateway)])
        try await service.store.deleteDevice(gateway: gateway, device: device)
        return .noContent
    }

    @Sendable func call(_ req: Request) async throws -> PushResult {
        req.logInfo.update { $0.route = .call }
        let gateway = try authenticate(req)
        let device = try deviceParameter(req)
        let body = try req.content.decode(CallBody.self)
        guard (1...128).contains(body.call.utf8.count) else {
            throw RelayError.invalid("call must be 1 to 128 characters")
        }
        let sealed = try Validate.sealed(body.sealed)
        try await admit(req, gateway: gateway)
        guard let record = await service.store.device(gateway: gateway, device: device),
              let token = record.voipToken ?? record.fcmToken
        else { throw RelayError.notFound }
        let limits = service.limits
        try await limit(req, [
            .init(key: "call-m|\(gateway)", limit: limits.callsPerMinute, window: 60),
            .init(key: "call-d|\(gateway)", limit: limits.callsPerDay, window: 86400),
            globalRule(),
        ])
        if record.isAndroid {
            return try await sendFCM(req, AndroidNotifications.call(token: token, call: body.call, sealed: sealed), record: record)
        }
        let notification = RelayNotifications.call(appTopic: service.topic, call: body.call, sealed: sealed, apnsID: UUID())
        let outcome = await PushSender.sendCall(notification, token: token, client: service.clients.client(for: record.environment))
        return try await finish(req, outcome: outcome, record: record, kind: .voip, token: token)
    }

    @Sendable func sms(_ req: Request) async throws -> PushResult {
        req.logInfo.update { $0.route = .sms }
        let gateway = try authenticate(req)
        let device = try deviceParameter(req)
        let body = try req.content.decode(SMSBody.self)
        guard (1...99).contains(body.count) else {
            throw RelayError.invalid("count must be 1 to 99")
        }
        let sealed = try Validate.sealed(body.sealed)
        try await admit(req, gateway: gateway)
        guard let record = await service.store.device(gateway: gateway, device: device),
              let token = record.alertToken ?? record.fcmToken
        else { throw RelayError.notFound }
        let limits = service.limits
        try await limit(req, [
            .init(key: "sms-m|\(gateway)", limit: limits.smsPerMinute, window: 60),
            .init(key: "sms-d|\(gateway)", limit: limits.smsPerDay, window: 86400),
            globalRule(),
        ])
        if record.isAndroid {
            return try await sendFCM(req, AndroidNotifications.sms(token: token, count: body.count, sealed: sealed), record: record)
        }
        let notification = RelayNotifications.sms(
            appTopic: service.topic, count: body.count, sealed: sealed, now: service.now(), apnsID: UUID()
        )
        let outcome = await PushSender.sendSMS(notification, token: token, client: service.clients.client(for: record.environment))
        return try await finish(req, outcome: outcome, record: record, kind: .alert, token: token)
    }

    // MARK: Helpers

    private func authenticate(_ req: Request) throws -> String {
        let context = service.identity.context(for: req)
        req.logInfo.update { $0.sourceIP = context.sourceIP }
        guard let gateway = context.gatewayID else { throw RelayError.unauthorized }
        req.logInfo.update { $0.gateway = gateway }
        return gateway
    }

    private func deviceParameter(_ req: Request) throws -> String {
        let device = try Validate.device(req.parameters.get("device"))
        req.logInfo.update { $0.device = device }
        return device
    }

    /// Plan A registration: an unknown gateway is created on its first valid request,
    /// at most `newGatewaysPerIPPerHour` per source IP.
    private func admit(_ req: Request, gateway: String) async throws {
        let now = service.now()
        if await service.store.gatewayExists(gateway) {
            try await service.store.touchGateway(gateway, now: now)
            return
        }
        let ip = req.logInfo.snapshot.sourceIP ?? "unknown"
        try await limit(req, [.init(key: "newgw|\(ip)", limit: service.limits.newGatewaysPerIPPerHour, window: 3600)])
        if try await service.store.createGateway(gateway, now: now) {
            req.logInfo.update { $0.newGateway = true }
        }
    }

    private func limit(_ req: Request, _ rules: [RateLimiter.Rule]) async throws {
        if let retryAfter = await service.limiter.acquire(rules, now: service.now()) {
            req.logInfo.update { $0.limited = true }
            throw RelayError.rateLimited(retryAfter)
        }
    }

    private func deviceChangeRule(_ gateway: String) -> RateLimiter.Rule {
        .init(key: "change-h|\(gateway)", limit: service.limits.deviceChangesPerHour, window: 3600)
    }

    private func globalRule() -> RateLimiter.Rule {
        .init(key: "global-s", limit: service.limits.pushesPerSecond, window: 1)
    }

    /// One FCM message; a token FCM no longer takes is dropped as APNs' are (410 `token_invalid`).
    private func sendFCM(_ req: Request, _ message: FCMMessage, record: DeviceRecord) async throws -> PushResult {
        guard let fcm = service.fcm else {
            throw RelayError(.serviceUnavailable, "unavailable", "this relay has no FCM service account")
        }
        switch await fcm.send(message) {
        case .sent(let name):
            req.logInfo.update { $0.fcmStatus = 200 }
            return PushResult(apnsId: nil, fcmId: name)
        case .rejected(let status, let reason):
            req.logInfo.update {
                $0.fcmStatus = status
                $0.apnsReason = reason
            }
            if let reason, FCMClient.invalidTokenCodes.contains(reason) {
                try await service.store.removeToken(gateway: record.gateway, device: record.device, kind: .fcm, token: message.token)
                throw RelayError(.gone, "token_invalid", reason)
            }
            throw RelayError(.badGateway, "fcm_error", reason ?? "FCM HTTP \(status)")
        case .unreachable:
            throw RelayError(.serviceUnavailable, "unavailable", "FCM unreachable")
        }
    }

    private func finish(
        _ req: Request, outcome: PushOutcome, record: DeviceRecord, kind: TokenKind, token: String
    ) async throws -> PushResult {
        switch outcome {
        case .sent(let apnsID):
            req.logInfo.update {
                $0.apnsStatus = 200
                $0.apnsID = apnsID
            }
            return PushResult(apnsId: apnsID, fcmId: nil)
        case .rejected(let status, let reason):
            req.logInfo.update {
                $0.apnsStatus = status
                $0.apnsReason = reason
            }
            if let reason, PushOutcome.invalidTokenReasons.contains(reason) {
                try await service.store.removeToken(gateway: record.gateway, device: record.device, kind: kind, token: token)
                throw RelayError(.gone, "token_invalid", reason)
            }
            throw RelayError(.badGateway, "apns_error", reason ?? "APNs HTTP \(status)")
        case .unreachable:
            throw RelayError(.serviceUnavailable, "unavailable", "APNs unreachable")
        }
    }
}
