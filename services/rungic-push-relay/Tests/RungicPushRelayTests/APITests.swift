import Foundation
import XCTVapor
@testable import RungicPushRelay

// covers: desktop.rungic-link-push/E5
final class APITests: XCTestCase {
    var h: Harness!

    override func setUp() async throws {
        h = try await Harness()
    }

    override func tearDown() async throws {
        try await h.shutdown()
        h = nil
    }

    func testHealth() async throws {
        let res = try await h.send(.GET, "/v1/health")
        XCTAssertEqual(res.status, .ok)
        XCTAssertEqual(try res.content.decode([String: Bool].self), ["ok": true])
        let snapshot = await h.store.snapshot()
        XCTAssertTrue(snapshot.gateways.isEmpty, "health must not register a gateway")
    }

    func testPutCreatesGatewayAndDevice() async throws {
        let res = try await h.putDevice(environment: "sandbox")
        XCTAssertEqual(res.status, .noContent)
        let snapshot = await h.store.snapshot()
        XCTAssertEqual(snapshot.gateways.map(\.id), [gwA])
        XCTAssertEqual(snapshot.devices.count, 1)
        let record = try XCTUnwrap(snapshot.devices.first)
        XCTAssertEqual(record.gateway, gwA)
        XCTAssertEqual(record.device, devX)
        XCTAssertEqual(record.voipToken, voipTok)
        XCTAssertEqual(record.alertToken, alertTok)
        XCTAssertEqual(record.topic, testTopic)
        XCTAssertEqual(record.environment, .sandbox)

        // Upsert replaces the tokens; uppercase hex is stored lowercase.
        let res2 = try await h.putDevice(voip: nil, alert: alertTok.uppercased())
        XCTAssertEqual(res2.status, .noContent)
        let record2 = await h.store.device(gateway: gwA, device: devX)
        XCTAssertNil(record2?.voipToken)
        XCTAssertEqual(record2?.alertToken, alertTok)
        XCTAssertEqual(record2?.environment, .production)
    }

    func testDeleteIsIdempotent() async throws {
        try await h.putDevice()
        let res = try await h.send(.DELETE, "/v1/devices/\(devX)")
        XCTAssertEqual(res.status, .noContent)
        let gone = await h.store.device(gateway: gwA, device: devX)
        XCTAssertNil(gone)
        let again = try await h.send(.DELETE, "/v1/devices/\(devX)")
        XCTAssertEqual(again.status, .noContent)
    }

    func testValidationErrors() async throws {
        let badDevices = [
            String(devX.dropLast()),            // 63 chars
            devX + "0",                          // 65 chars
            devX.uppercased(),                   // uppercase
            String(devX.dropLast()) + "g",       // not hex
        ]
        for device in badDevices {
            let res = try await h.putDevice(device: device)
            XCTAssertEqual(res.status, .badRequest, device)
            XCTAssertEqual(errorCode(res), "invalid", device)
        }

        let badTokens: [(String?, String?)] = [
            (nil, nil),                                        // none present
            (String(repeating: "a", count: 33), nil),          // odd length
            (String(repeating: "ab", count: 15), nil),         // 30 chars, too short
            (String(repeating: "ab", count: 201), nil),        // 402 chars, too long
            (nil, String(repeating: "zz", count: 16)),         // not hex
            (voipTok, "xyz"),                                  // second token bad
        ]
        for (voip, alert) in badTokens {
            let res = try await h.putDevice(voip: voip, alert: alert)
            XCTAssertEqual(res.status, .badRequest, "\(String(describing: voip)) \(String(describing: alert))")
            XCTAssertEqual(errorCode(res), "invalid")
        }
        // Boundaries are accepted.
        let low = try await h.putDevice(voip: String(repeating: "ab", count: 16), alert: nil)
        XCTAssertEqual(low.status, .noContent)
        let high = try await h.putDevice(voip: nil, alert: String(repeating: "ab", count: 200))
        XCTAssertEqual(high.status, .noContent)

        var wrongTopic = PutBody(voipToken: voipTok)
        wrongTopic.topic = "com.example.other"
        let topicRes = try await h.send(.PUT, "/v1/devices/\(devX)", json: wrongTopic)
        XCTAssertEqual(topicRes.status, .badRequest)
        XCTAssertEqual(errorCode(topicRes), "invalid")

        let envRes = try await h.putDevice(environment: "development")
        XCTAssertEqual(envRes.status, .badRequest)
        XCTAssertEqual(errorCode(envRes), "invalid")

        let malformed = try await h.send(.PUT, "/v1/devices/\(devX)", rawBody: "{not json")
        XCTAssertEqual(malformed.status, .badRequest)
        XCTAssertEqual(errorCode(malformed), "invalid")

        // Push bodies.
        try await h.putDevice()
        let longCall = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: String(repeating: "c", count: 129)))
        XCTAssertEqual(longCall.status, .badRequest)
        let emptyCall = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: ""))
        XCTAssertEqual(emptyCall.status, .badRequest)
        let notBase64 = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c1", sealed: "not base64!"))
        XCTAssertEqual(notBase64.status, .badRequest)
        let bigSealed = String(repeating: "A", count: 3004)
        let tooBig = try await h.send(.POST, "/v1/devices/\(devX)/sms", json: SMSReq(count: 1, sealed: bigSealed))
        XCTAssertEqual(tooBig.status, .badRequest)
        for count in [0, 100] {
            let res = try await h.send(.POST, "/v1/devices/\(devX)/sms", json: SMSReq(count: count))
            XCTAssertEqual(res.status, .badRequest)
            XCTAssertEqual(errorCode(res), "invalid")
        }
        XCTAssertTrue(h.production.sent.isEmpty)
    }

    func testValidationFailureDoesNotRegisterGateway() async throws {
        let res = try await h.putDevice(gateway: gwB, voip: nil, alert: nil)
        XCTAssertEqual(res.status, .badRequest)
        let exists = await h.store.gatewayExists(gwB)
        XCTAssertFalse(exists)
    }

    func testMissingIdentityIs401() async throws {
        let res = try await h.send(.PUT, "/v1/devices/\(devX)", gateway: nil, json: PutBody(voipToken: voipTok))
        XCTAssertEqual(res.status, .unauthorized)
        XCTAssertEqual(errorCode(res), "unauthorized")
    }

    func testGatewayIsolation() async throws {
        try await h.putDevice(gateway: gwA)

        // B pushing to A's device: not found, nothing sent.
        let call = try await h.send(.POST, "/v1/devices/\(devX)/call", gateway: gwB, json: CallReq(call: "c1"))
        XCTAssertEqual(call.status, .notFound)
        XCTAssertEqual(errorCode(call), "not_found")
        let sms = try await h.send(.POST, "/v1/devices/\(devX)/sms", gateway: gwB, json: SMSReq(count: 1))
        XCTAssertEqual(sms.status, .notFound)
        XCTAssertEqual(errorCode(sms), "not_found")
        XCTAssertTrue(h.production.sent.isEmpty)

        // B deleting A's device: B has no such device, so DELETE is a no-op (204 per API) and A keeps it.
        let delete = try await h.send(.DELETE, "/v1/devices/\(devX)", gateway: gwB)
        XCTAssertEqual(delete.status, .noContent)
        let stillThere = await h.store.device(gateway: gwA, device: devX)
        XCTAssertNotNil(stillThere)

        // B registering the same device id makes a separate record; A's is untouched.
        try await h.putDevice(gateway: gwB, voip: String(repeating: "dd", count: 32), alert: nil)
        let recordA = await h.store.device(gateway: gwA, device: devX)
        let recordB = await h.store.device(gateway: gwB, device: devX)
        XCTAssertEqual(recordA?.voipToken, voipTok)
        XCTAssertEqual(recordB?.voipToken, String(repeating: "dd", count: 32))
        let ok = try await h.send(.POST, "/v1/devices/\(devX)/call", gateway: gwB, json: CallReq(call: "c1"))
        XCTAssertEqual(ok.status, .ok)
        XCTAssertEqual(h.production.sent.last?.deviceToken, String(repeating: "dd", count: 32))
    }

    func testCallPush() async throws {
        try await h.putDevice(environment: "sandbox")
        let res = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c-in-3", sealed: sealedValue))
        XCTAssertEqual(res.status, .ok)
        let apnsId = try res.content.decode([String: String].self)["apnsId"]

        XCTAssertTrue(h.production.sent.isEmpty, "sandbox record must use the sandbox client")
        XCTAssertEqual(h.sandbox.sent.count, 1)
        let sent = try XCTUnwrap(h.sandbox.sent.first)
        XCTAssertEqual(sent.deviceToken, voipTok)
        XCTAssertEqual(sent.pushType, "voip")
        XCTAssertEqual(sent.headers["apns-push-type"], "voip")
        XCTAssertEqual(sent.headers["apns-topic"], testTopic + ".voip")
        XCTAssertEqual(sent.headers["apns-priority"], "10")
        XCTAssertEqual(sent.headers["apns-expiration"], "0")
        XCTAssertNil(sent.headers["apns-collapse-id"])
        XCTAssertEqual(sent.headers["apns-id"], apnsId)

        let json = sent.json
        XCTAssertEqual(Set(json.keys), ["rl"])
        let rl = try XCTUnwrap(json["rl"] as? [String: Any])
        XCTAssertEqual(rl["v"] as? Int, 1)
        XCTAssertEqual(rl["kind"] as? String, "call")
        XCTAssertEqual(rl["call"] as? String, "c-in-3")
        XCTAssertEqual(rl["sealed"] as? String, sealedValue)
        XCTAssertEqual(Set(rl.keys), ["v", "kind", "call", "sealed"])

        // Without sealed the key is absent.
        let res2 = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c-in-4"))
        XCTAssertEqual(res2.status, .ok)
        let rl2 = try XCTUnwrap(h.sandbox.sent.last?.json["rl"] as? [String: Any])
        XCTAssertEqual(Set(rl2.keys), ["v", "kind", "call"])
    }

    func testSMSPush() async throws {
        try await h.putDevice()
        for (count, text) in [(1, "新短信"), (3, "3 条新短信")] {
            let sealed: String? = count == 1 ? sealedValue : nil
            let res = try await h.send(.POST, "/v1/devices/\(devX)/sms", json: SMSReq(count: count, sealed: sealed))
            XCTAssertEqual(res.status, .ok)
            let apnsId = try res.content.decode([String: String].self)["apnsId"]
            let sent = try XCTUnwrap(h.production.sent.last)
            XCTAssertEqual(sent.deviceToken, alertTok)
            XCTAssertEqual(sent.pushType, "alert")
            XCTAssertEqual(sent.headers["apns-topic"], testTopic)
            XCTAssertEqual(sent.headers["apns-priority"], "10")
            XCTAssertEqual(sent.headers["apns-expiration"], String(Int(h.clock.now.timeIntervalSince1970) + 86400))
            XCTAssertNil(sent.headers["apns-collapse-id"], "each SMS is its own notification")
            XCTAssertEqual(sent.headers["apns-id"], apnsId)

            let json = sent.json
            XCTAssertEqual(Set(json.keys), ["aps", "rl"])
            let aps = try XCTUnwrap(json["aps"] as? [String: Any])
            let alert = try XCTUnwrap(aps["alert"] as? [String: Any])
            XCTAssertEqual(alert["title"] as? String, "Rungic Link")
            XCTAssertEqual(alert["body"] as? String, text)
            XCTAssertEqual(aps["sound"] as? String, "default")
            XCTAssertEqual(aps["thread-id"] as? String, "sms")
            XCTAssertEqual((aps["mutable-content"] as? NSNumber)?.intValue, 1)
            XCTAssertEqual(Set(aps.keys), ["alert", "sound", "thread-id", "mutable-content"])
            let rl = try XCTUnwrap(json["rl"] as? [String: Any])
            XCTAssertEqual(rl["v"] as? Int, 1)
            XCTAssertEqual(rl["kind"] as? String, "sms")
            XCTAssertEqual(rl["count"] as? Int, count)
            XCTAssertEqual(rl["sealed"] as? String, sealed)
        }
        XCTAssertEqual(h.production.sent.count, 2)
    }

    func testPushNeedsMatchingToken() async throws {
        try await h.putDevice(voip: nil, alert: alertTok)
        let call = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c1"))
        XCTAssertEqual(call.status, .notFound)
        XCTAssertEqual(errorCode(call), "not_found")

        try await h.putDevice(voip: voipTok, alert: nil)
        let sms = try await h.send(.POST, "/v1/devices/\(devX)/sms", json: SMSReq(count: 1))
        XCTAssertEqual(sms.status, .notFound)
        XCTAssertTrue(h.production.sent.isEmpty)
    }

    func testInvalidTokenIsRemoved() async throws {
        try await h.putDevice()
        h.production.setBehavior(.reject(status: 410, reason: "Unregistered"))
        let res = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c1"))
        XCTAssertEqual(res.status, .gone)
        XCTAssertEqual(errorCode(res), "token_invalid")
        XCTAssertEqual(errorMessage(res), "Unregistered")
        let record = await h.store.device(gateway: gwA, device: devX)
        XCTAssertNil(record?.voipToken)
        XCTAssertEqual(record?.alertToken, alertTok)

        // The last token going away deletes the record.
        h.production.setBehavior(.reject(status: 400, reason: "BadDeviceToken"))
        let res2 = try await h.send(.POST, "/v1/devices/\(devX)/sms", json: SMSReq(count: 1))
        XCTAssertEqual(res2.status, .gone)
        XCTAssertEqual(errorMessage(res2), "BadDeviceToken")
        let gone = await h.store.device(gateway: gwA, device: devX)
        XCTAssertNil(gone)

        // DeviceTokenNotForTopic is treated the same way.
        try await h.putDevice(voip: voipTok, alert: nil)
        h.production.setBehavior(.reject(status: 400, reason: "DeviceTokenNotForTopic"))
        let res3 = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c2"))
        XCTAssertEqual(res3.status, .gone)
        let gone3 = await h.store.device(gateway: gwA, device: devX)
        XCTAssertNil(gone3)
    }

    func testOtherAPNsErrorsKeepToken() async throws {
        try await h.putDevice()
        h.production.setBehavior(.reject(status: 403, reason: "InvalidProviderToken"))
        let res = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c1"))
        XCTAssertEqual(res.status, .badGateway)
        XCTAssertEqual(errorCode(res), "apns_error")
        XCTAssertEqual(errorMessage(res), "InvalidProviderToken")

        h.production.setBehavior(.reject(status: 429, reason: "TooManyRequests"))
        let res2 = try await h.send(.POST, "/v1/devices/\(devX)/sms", json: SMSReq(count: 2))
        XCTAssertEqual(res2.status, .badGateway)
        XCTAssertEqual(errorMessage(res2), "TooManyRequests")

        h.production.setBehavior(.networkFailure)
        let res3 = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c1"))
        XCTAssertEqual(res3.status, .serviceUnavailable)
        XCTAssertEqual(errorCode(res3), "unavailable")

        let record = await h.store.device(gateway: gwA, device: devX)
        XCTAssertEqual(record?.voipToken, voipTok)
        XCTAssertEqual(record?.alertToken, alertTok)
    }

    func testAPNSCheckUsesInvalidToken() async throws {
        let clients = APNSClients(production: h.production, sandbox: h.sandbox)
        h.sandbox.setBehavior(.reject(status: 400, reason: "BadDeviceToken"))
        let result = await APNSCheckCommand.check(environment: .sandbox, kind: "voip", topic: testTopic, clients: clients)
        XCTAssertEqual(result, APNSCheckResult(environment: "sandbox", kind: "voip", status: 400, reason: "BadDeviceToken"))
        XCTAssertEqual(h.sandbox.sent.first?.deviceToken, String(repeating: "0", count: 64))
        XCTAssertEqual(h.sandbox.sent.first?.headers["apns-topic"], testTopic + ".voip")

        h.production.setBehavior(.reject(status: 403, reason: "InvalidProviderToken"))
        let bad = await APNSCheckCommand.check(environment: .production, kind: "alert", topic: testTopic, clients: clients)
        XCTAssertEqual(bad, APNSCheckResult(environment: "production", kind: "alert", status: 403, reason: "InvalidProviderToken"))
        XCTAssertEqual(h.production.sent.first?.pushType, "alert")
    }

    func testUnknownRouteUsesErrorShape() async throws {
        let res = try await h.send(.GET, "/v1/nothing")
        XCTAssertEqual(res.status, .notFound)
        XCTAssertEqual(errorCode(res), "not_found")
    }
}
