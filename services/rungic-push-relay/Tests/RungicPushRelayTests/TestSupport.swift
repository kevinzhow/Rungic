import APNSCore
import Foundation
import NIOConcurrencyHelpers
import XCTVapor
@testable import RungicPushRelay

let testTopic = "com.kevinzhow.rungiclink"
let gwA = String(repeating: "a1", count: 32)
let gwB = String(repeating: "b2", count: 32)
let devX = String(repeating: "0123456789abcdef", count: 4)
let voipTok = String(repeating: "c0ffee", count: 11) + "00"  // 68 hex chars
let alertTok = String(repeating: "beef", count: 16)  // 64 hex chars
let sealedValue = Data((0..<200).map { UInt8($0) }).base64EncodedString()

/// Test-only identity: the gateway id and source IP come from headers (no TLS in XCTVapor).
struct HeaderIdentity: ClientIdentifying {
    func context(for request: Request) -> ClientContext {
        ClientContext(
            gatewayID: request.headers.first(name: "x-test-gateway"),
            sourceIP: request.headers.first(name: "x-test-ip")
        )
    }
}

final class LogCapture: LogSink {
    private let box = NIOLockedValueBox<[String]>([])
    func write(line: String) { box.withLockedValue { $0.append(line) } }
    var lines: [String] { box.withLockedValue { $0 } }

    func decoded() throws -> [RequestLogLine] {
        try lines.map { try JSONDecoder().decode(RequestLogLine.self, from: Data($0.utf8)) }
    }
}

final class TestClock: Sendable {
    private let box: NIOLockedValueBox<Date>
    init(_ start: Date = Date(timeIntervalSince1970: 1_800_000_000)) { box = .init(start) }
    var now: Date { box.withLockedValue { $0 } }
    func advance(_ seconds: TimeInterval) { box.withLockedValue { $0 += seconds } }
}

/// Records what would go to APNs and answers with a scripted outcome.
final class FakeAPNS: APNSClientProtocol {
    struct Sent: Sendable {
        var deviceToken: String
        var pushType: String
        var headers: [String: String]
        var body: Data

        var json: [String: Any] {
            (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:]
        }
    }

    enum Behavior: Sendable {
        case accept
        case reject(status: Int, reason: String)
        case networkFailure
    }

    struct NetworkFailure: Error {}

    private let sentBox = NIOLockedValueBox<[Sent]>([])
    private let behaviorBox = NIOLockedValueBox<Behavior>(.accept)

    var sent: [Sent] { sentBox.withLockedValue { $0 } }
    func setBehavior(_ behavior: Behavior) { behaviorBox.withLockedValue { $0 = behavior } }

    func send(_ request: APNSRequest<some APNSMessage>) async throws -> APNSResponse {
        let body = try JSONEncoder().encode(request.message)
        sentBox.withLockedValue {
            $0.append(Sent(
                deviceToken: request.deviceToken,
                pushType: request.headers["apns-push-type"] ?? "",
                headers: request.headers,
                body: body
            ))
        }
        switch behaviorBox.withLockedValue({ $0 }) {
        case .accept:
            return APNSResponse(apnsID: request.apnsID)
        case .reject(let status, let reason):
            let response = try JSONDecoder().decode(
                APNSErrorResponse.self, from: JSONEncoder().encode(["reason": reason])
            )
            throw APNSError(responseStatus: status, apnsID: request.apnsID, apnsResponse: response)
        case .networkFailure:
            throw NetworkFailure()
        }
    }

    func shutdown() async throws {}
}

struct PutBody: Encodable {
    var voipToken: String?
    var alertToken: String?
    var topic: String = testTopic
    var environment: String = "production"
}

struct CallReq: Encodable {
    var call: String
    var sealed: String?
}

struct SMSReq: Encodable {
    var count: Int
    var sealed: String?
}

struct ErrorReply: Decodable {
    struct Detail: Decodable {
        var code: String
        var message: String
    }
    var error: Detail
}

/// One relay instance on a fresh temp directory with fake APNs and header identity.
final class Harness: @unchecked Sendable {
    let app: Application
    let directory: String
    let store: RelayStore
    let production = FakeAPNS()
    let sandbox = FakeAPNS()
    let logs = LogCapture()
    let clock = TestClock()

    init(limits: RelayLimits = RelayLimits(), fcm: (any FCMSending)? = nil) async throws {
        directory = NSTemporaryDirectory() + "relay-test-" + UUID().uuidString
        store = try RelayStore(directory: directory)
        app = try await Application.make(.testing)
        let clock = self.clock
        let service = RelayService(
            topic: testTopic,
            limits: limits,
            store: store,
            clients: APNSClients(production: production, sandbox: sandbox),
            fcm: fcm,
            identity: HeaderIdentity(),
            sink: logs,
            now: { clock.now }
        )
        installRelay(on: app, service: service)
    }

    func shutdown() async throws {
        try await app.asyncShutdown()
        try? FileManager.default.removeItem(atPath: directory)
    }

    @discardableResult
    func send(
        _ method: HTTPMethod,
        _ path: String,
        gateway: String? = gwA,
        ip: String = "198.51.100.77",
        json: (any Encodable)? = nil,
        rawBody: String? = nil
    ) async throws -> TestingHTTPResponse {
        var headers = HTTPHeaders()
        if let gateway { headers.add(name: "x-test-gateway", value: gateway) }
        headers.add(name: "x-test-ip", value: ip)
        var body = ByteBuffer()
        if let json {
            body = ByteBuffer(data: try JSONEncoder().encode(json))
            headers.contentType = .json
        } else if let rawBody {
            body = ByteBuffer(string: rawBody)
            headers.contentType = .json
        }
        return try await app.testable().performTest(
            request: TestingHTTPRequest(method: method, url: URI(path: path), headers: headers, body: body)
        )
    }

    @discardableResult
    func putDevice(
        gateway: String = gwA, device: String = devX, voip: String? = voipTok, alert: String? = alertTok,
        environment: String = "production", ip: String = "198.51.100.77"
    ) async throws -> TestingHTTPResponse {
        try await send(.PUT, "/v1/devices/\(device)", gateway: gateway, ip: ip,
                       json: PutBody(voipToken: voip, alertToken: alert, environment: environment))
    }
}

func errorCode(_ response: TestingHTTPResponse) -> String? {
    try? response.content.decode(ErrorReply.self).error.code
}

func errorMessage(_ response: TestingHTTPResponse) -> String? {
    try? response.content.decode(ErrorReply.self).error.message
}

/// A valid gateway id made from a number.
func numberedGateway(_ n: Int) -> String {
    let digits = String(n, radix: 16)
    return String(repeating: "0", count: 64 - digits.count) + digits
}
