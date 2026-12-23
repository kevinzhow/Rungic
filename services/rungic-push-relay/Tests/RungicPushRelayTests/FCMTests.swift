import AsyncHTTPClient
import CryptoExtras
import Foundation
import JWTKit
import NIOConcurrencyHelpers
import XCTVapor
@testable import RungicPushRelay

let testPackage = "com.rungic.link"
let fcmTok = "dQw4w9WgXcQ:APA91b" + String(repeating: "Fx-_9", count: 28)   // the shape of an FCM token

/// Google's OAuth2 token endpoint and FCM's messages:send, on 127.0.0.1 over plain HTTP. The token
/// endpoint checks the assertion's RS256 signature against the test key's public half and its claims.
final class FakeGoogle: @unchecked Sendable {
    struct Sent {
        var authorization: String
        var project: String
        var message: FCMMessage
    }

    struct State {
        var assertions: [GoogleAssertion] = []
        var sent: [Sent] = []
        /// Status and body FCM answers with.
        var reply: (HTTPResponseStatus, String) = (.ok, #"{"name":"projects/test-project/messages/0:1"}"#)
        var tokenStatus: HTTPResponseStatus = .ok
        var expiresIn = 3600
    }

    let app: Application
    let state = NIOLockedValueBox(State())
    private(set) var port = 0

    struct TokenForm: Content {
        var grant_type: String
        var assertion: String
    }

    init(publicKey: JWTKit.Insecure.RSA.PublicKey) async throws {
        app = try await Application.make(.testing)
        let keys = JWTKeyCollection()
        await keys.add(rsa: publicKey, digestAlgorithm: .sha256)
        let state = self.state
        app.post("token") { req async throws -> Response in
            let form = try req.content.decode(TokenForm.self)
            guard form.grant_type == "urn:ietf:params:oauth:grant-type:jwt-bearer" else { throw Abort(.badRequest) }
            let claims = try await keys.verify(form.assertion, as: GoogleAssertion.self)
            let (status, expires, count) = state.withLockedValue { s -> (HTTPResponseStatus, Int, Int) in
                s.assertions.append(claims)
                return (s.tokenStatus, s.expiresIn, s.assertions.count)
            }
            let body = status == .ok
                ? #"{"access_token":"access-\#(count)","expires_in":\#(expires),"token_type":"Bearer"}"#
                : #"{"error":"invalid_grant","error_description":"Invalid JWT Signature."}"#
            return Response(status: status, headers: ["Content-Type": "application/json"], body: .init(string: body))
        }
        app.post("v1", "projects", ":project", "messages:send") { req async throws -> Response in
            let body = try req.content.decode(FCMSendBody.self)
            let reply = state.withLockedValue { s -> (HTTPResponseStatus, String) in
                s.sent.append(Sent(authorization: req.headers.first(name: "Authorization") ?? "",
                                   project: req.parameters.get("project") ?? "", message: body.message))
                return s.reply
            }
            return Response(status: reply.0, headers: ["Content-Type": "application/json"], body: .init(string: reply.1))
        }
        try await app.server.start(address: .hostname("127.0.0.1", port: 0))
        port = try XCTUnwrap(app.http.server.shared.localAddress?.port)
    }

    var base: String { "http://127.0.0.1:\(port)" }

    func shutdown() async throws {
        await app.server.shutdown()
        try await app.asyncShutdown()
    }

    func fcmError(status: HTTPResponseStatus, code: String) {
        let body = #"{"error":{"code":\#(status.code),"message":"x","status":"\#(code == "UNREGISTERED" ? "NOT_FOUND" : "INVALID_ARGUMENT")","details":[{"@type":"type.googleapis.com/google.firebase.fcm.v1.FcmError","errorCode":"\#(code)"}]}}"#
        state.withLockedValue { $0.reply = (status, body) }
    }
}

// covers: desktop.rungic-link-push/E6
final class FCMTests: XCTestCase {
    var google: FakeGoogle!
    var tokens: GoogleAccessTokens!
    var h: Harness!
    let clock = TestClock()

    override func setUp() async throws {
        let key = try _RSA.Signing.PrivateKey(keySize: .bits2048)
        let jwtKey = try JWTKit.Insecure.RSA.PrivateKey(backing: key)
        google = try await FakeGoogle(publicKey: jwtKey.publicKey)
        let account = ServiceAccount(projectID: "test-project", clientEmail: "relay@test-project.iam.gserviceaccount.com",
                                     privateKey: key.pkcs8PEMRepresentation, privateKeyID: "test-kid",
                                     tokenURI: google.base + "/token")
        let clock = self.clock
        tokens = try await GoogleAccessTokens(account: account, http: HTTPClient.shared, now: { clock.now })
        let fcm = FCMClient(projectID: "test-project", tokens: tokens, http: HTTPClient.shared, endpoint: google.base)
        h = try await Harness(fcm: fcm)
    }

    override func tearDown() async throws {
        try await h.shutdown()
        try await google.shutdown()
        h = nil
        google = nil
    }

    struct AndroidPut: Encodable {
        var fcmToken: String?
        var voipToken: String?
        var topic: String = testPackage
    }

    @discardableResult
    func putAndroid(_ token: String = fcmTok) async throws -> TestingHTTPResponse {
        try await h.send(.PUT, "/v1/devices/\(devX)", json: AndroidPut(fcmToken: token))
    }

    func testAnAndroidDeviceRegistersAndItsCallAndTextGoToFCMSealedAndHighPriority() async throws {
        let put = try await putAndroid()
        XCTAssertEqual(put.status, .noContent)
        let stored = await h.store.device(gateway: gwA, device: devX)
        let record = try XCTUnwrap(stored)
        XCTAssertEqual(record.fcmToken, fcmTok)
        XCTAssertNil(record.voipToken)
        XCTAssertEqual(record.topic, testPackage)

        let call = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "in-7", sealed: sealedValue))
        XCTAssertEqual(call.status, .ok)
        XCTAssertEqual(try call.content.decode([String: String].self), ["fcmId": "projects/test-project/messages/0:1"])
        let sms = try await h.send(.POST, "/v1/devices/\(devX)/sms", json: SMSReq(count: 1, sealed: sealedValue))
        XCTAssertEqual(sms.status, .ok)

        let sent = google.state.withLockedValue { $0.sent }
        XCTAssertEqual(sent.count, 2)
        XCTAssertEqual(sent.map(\.project), ["test-project", "test-project"])
        XCTAssertEqual(sent.map(\.authorization), ["Bearer access-1", "Bearer access-1"], "one token for both")
        XCTAssertEqual(sent[0].message, FCMMessage(
            token: fcmTok, data: ["v": "1", "kind": "call", "call": "in-7", "sealed": sealedValue],
            android: .init(priority: "HIGH", ttl: "60s")))
        XCTAssertEqual(sent[1].message, FCMMessage(
            token: fcmTok, data: ["v": "1", "kind": "sms", "count": "1", "sealed": sealedValue],
            android: .init(priority: "HIGH", ttl: "86400s")))
        // Data only: no notification block the system would show by itself.
        XCTAssertTrue(h.production.sent.isEmpty && h.sandbox.sent.isEmpty)

        let assertion = try XCTUnwrap(google.state.withLockedValue { $0.assertions.first })
        XCTAssertEqual(assertion.iss, "relay@test-project.iam.gserviceaccount.com")
        XCTAssertEqual(assertion.scope, "https://www.googleapis.com/auth/firebase.messaging")
        XCTAssertEqual(assertion.aud, google.base + "/token")
        XCTAssertEqual(assertion.exp.value.timeIntervalSince(assertion.iat.value), 3600)

        // The log has FCM's status, never the token or the sealed contents.
        let lines = h.logs.lines.joined(separator: "\n")
        XCTAssertFalse(lines.contains(fcmTok) || lines.contains(sealedValue) || lines.contains("access-1"))
        let logged = try h.logs.decoded().filter { $0.route == .call || $0.route == .sms }
        XCTAssertEqual(logged.map(\.fcm), [200, 200])
        XCTAssertEqual(logged.map(\.apns), [nil, nil])
    }

    func testTheAccessTokenIsKeptUntilAMinuteBeforeItExpires() async throws {
        try await putAndroid()
        for _ in 0..<3 {
            let res = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c", sealed: nil))
            XCTAssertEqual(res.status, .ok)
        }
        var fetches = await tokens.fetches
        XCTAssertEqual(fetches, 1)
        clock.advance(3600 - 61)
        _ = try await tokens.token()
        fetches = await tokens.fetches
        XCTAssertEqual(fetches, 1)
        clock.advance(2)
        let fresh = try await tokens.token()
        XCTAssertEqual(fresh, "access-2")
        fetches = await tokens.fetches
        XCTAssertEqual(fetches, 2)
    }

    func testConcurrentPushesFetchOneToken() async throws {
        try await putAndroid()
        let tokens = self.tokens!
        try await withThrowingTaskGroup(of: String.self) { group in
            for _ in 0..<8 { group.addTask { try await tokens.token() } }
            for try await token in group { XCTAssertEqual(token, "access-1") }
        }
        let fetches = await tokens.fetches
        XCTAssertEqual(fetches, 1)
    }

    func testATokenFCMNoLongerTakesIsDropped() async throws {
        for (status, code) in [(HTTPResponseStatus.notFound, "UNREGISTERED"), (.badRequest, "INVALID_ARGUMENT"),
                               (.forbidden, "SENDER_ID_MISMATCH")] {
            try await putAndroid()
            google.fcmError(status: status, code: code)
            let res = try await h.send(.POST, "/v1/devices/\(devX)/sms", json: SMSReq(count: 1, sealed: nil))
            XCTAssertEqual(res.status, .gone, code)
            XCTAssertEqual(errorCode(res), "token_invalid")
            XCTAssertEqual(errorMessage(res), code)
            let gone = await h.store.device(gateway: gwA, device: devX)
            XCTAssertNil(gone, "\(code): the record goes with its only token")
            let again = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c", sealed: nil))
            XCTAssertEqual(again.status, .notFound)
        }
    }

    func testOtherFCMErrorsKeepTheTokenAnd401RefetchesTheAccessToken() async throws {
        try await putAndroid()
        google.fcmError(status: .serviceUnavailable, code: "UNAVAILABLE")
        var res = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c", sealed: nil))
        XCTAssertEqual(res.status, .badGateway)
        XCTAssertEqual(errorCode(res), "fcm_error")
        XCTAssertEqual(errorMessage(res), "UNAVAILABLE")
        google.fcmError(status: .unauthorized, code: "THIRD_PARTY_AUTH_ERROR")
        res = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c", sealed: nil))
        XCTAssertEqual(res.status, .badGateway)
        google.state.withLockedValue { $0.reply = (.ok, #"{"name":"projects/test-project/messages/0:2"}"#) }
        res = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c", sealed: nil))
        XCTAssertEqual(res.status, .ok)
        XCTAssertEqual(google.state.withLockedValue { $0.sent.last?.authorization }, "Bearer access-2")
        let kept = await h.store.device(gateway: gwA, device: devX)
        XCTAssertEqual(kept?.fcmToken, fcmTok)
    }

    func testARefusedServiceAccountOrNoGoogleIsAnError() async throws {
        try await putAndroid()
        google.state.withLockedValue { $0.tokenStatus = .badRequest }
        var res = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c", sealed: nil))
        XCTAssertEqual(res.status, .badGateway)
        XCTAssertEqual(errorMessage(res), "oauth: invalid_grant")
        try await google.shutdown()
        res = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c", sealed: nil))
        XCTAssertEqual(res.status, .serviceUnavailable)
        XCTAssertEqual(errorCode(res), "unavailable")
        google = try await FakeGoogle(publicKey: try JWTKit.Insecure.RSA.PrivateKey(backing: _RSA.Signing.PrivateKey(keySize: .bits2048)).publicKey)
    }

    func testFCMCheckPassesWhenFCMRefusesTheMadeUpTokenAndFailsOnABadAccount() async throws {
        let fcm = FCMClient(projectID: "test-project", tokens: tokens, http: HTTPClient.shared, endpoint: google.base)
        google.fcmError(status: .badRequest, code: "INVALID_ARGUMENT")
        var result = await FCMCheckCommand.check(fcm)
        XCTAssertEqual(result, FCMCheckResult(status: 400, reason: "INVALID_ARGUMENT"))
        XCTAssertTrue(result.passed)
        XCTAssertEqual(google.state.withLockedValue { $0.sent.last?.message.token }, FCMCheckCommand.invalidToken)
        await tokens.invalidate()
        google.state.withLockedValue { $0.tokenStatus = .badRequest }
        result = await FCMCheckCommand.check(fcm)
        XCTAssertEqual(result.reason, "oauth: invalid_grant")
        XCTAssertFalse(result.passed)
    }

    func testAndroidRegistrationsAreChecked() async throws {
        let bad: [AndroidPut] = [
            AndroidPut(fcmToken: "short"),
            AndroidPut(fcmToken: fcmTok + " "),
            AndroidPut(fcmToken: fcmTok + "/"),
            AndroidPut(fcmToken: String(repeating: "a", count: 4097)),
            AndroidPut(fcmToken: fcmTok, voipToken: voipTok),
            AndroidPut(fcmToken: fcmTok, topic: testTopic),
            AndroidPut(fcmToken: nil, topic: testPackage),     // neither an iPhone nor an Android device
        ]
        for body in bad {
            let res = try await h.send(.PUT, "/v1/devices/\(devX)", json: body)
            XCTAssertEqual(res.status, .badRequest, "\(body)")
            XCTAssertEqual(errorCode(res), "invalid")
        }
        let none = await h.store.device(gateway: gwA, device: devX)
        XCTAssertNil(none)
    }

    func testAnIPhoneIsUnchangedAndItsRecordHasNoFCMField() async throws {
        try await h.putDevice()
        let call = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c", sealed: nil))
        XCTAssertEqual(call.status, .ok)
        XCTAssertNotNil(try call.content.decode([String: String].self)["apnsId"])
        XCTAssertEqual(h.production.sent.count, 1)
        XCTAssertTrue(google.state.withLockedValue { $0.sent.isEmpty })
        let file = try String(contentsOfFile: h.store.path, encoding: .utf8)
        XCTAssertFalse(file.contains("fcmToken"))
        XCTAssertNil(try h.logs.decoded().last?.fcm)
        // An iPhone's PUT still needs its environment.
        let res = try await h.send(.PUT, "/v1/devices/\(devX)", rawBody: #"{"voipToken":"\#(voipTok)","topic":"\#(testTopic)"}"#)
        XCTAssertEqual(res.status, .badRequest)
    }

    func testAStoreWrittenBeforeAndroidStillLoads() async throws {
        let directory = NSTemporaryDirectory() + "relay-old-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let old = #"{"devices":[{"alertToken":null,"device":"\#(devX)","environment":"sandbox","gateway":"\#(gwA)","topic":"\#(testTopic)","updated":"2026-12-22T12:45:15Z","voipToken":"\#(voipTok)"}],"gateways":[],"version":1}"#
        try old.write(toFile: directory + "/relay.json", atomically: true, encoding: .utf8)
        let store = try RelayStore(directory: directory)
        let record = await store.device(gateway: gwA, device: devX)
        XCTAssertEqual(record?.voipToken, voipTok)
        XCTAssertNil(record?.fcmToken)
    }
}

// covers: desktop.rungic-link-push/E6
final class FCMWithoutAccountTests: XCTestCase {
    func testWithoutAServiceAccountAndroidRegistersAndItsPushesAnswer503() async throws {
        let h = try await Harness()
        let put = try await h.send(.PUT, "/v1/devices/\(devX)", json: FCMTests.AndroidPut(fcmToken: fcmTok))
        XCTAssertEqual(put.status, .noContent)
        let res = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c", sealed: nil))
        XCTAssertEqual(res.status, .serviceUnavailable)
        XCTAssertEqual(errorCode(res), "unavailable")
        try await h.shutdown()
    }

    func testTheServiceAccountSettingAndFile() throws {
        let base = ["APNS_KEY_PATH": "/k", "APNS_KEY_ID": "K", "APNS_TEAM_ID": "T", "APNS_TOPIC": testTopic]
        var config = try RelayConfig.fromEnvironment(base, needServer: false)
        XCTAssertNil(config.fcmServiceAccountPath, "the default path does not exist in the test")
        XCTAssertEqual(config.androidPackage, "com.rungic.link")
        config = try RelayConfig.fromEnvironment(base.merging(["FCM_SERVICE_ACCOUNT": "/x/sa.json", "FCM_PACKAGE": "a.b"]) { $1 },
                                                 needServer: false)
        XCTAssertEqual(config.fcmServiceAccountPath, "/x/sa.json")
        XCTAssertEqual(config.androidPackage, "a.b")
        config = try RelayConfig.fromEnvironment(base.merging(["FCM_SERVICE_ACCOUNT": "off"]) { $1 }, needServer: false)
        XCTAssertNil(config.fcmServiceAccountPath)
        XCTAssertEqual(RelayConfig.defaultFCMServiceAccount, "/opt/rungic-push-relay/fcm-service-account.json")

        // A file that is not a service account: the error names the path, never the contents.
        let path = NSTemporaryDirectory() + "sa-" + UUID().uuidString + ".json"
        try #"{"project_id":"p","client_email":"e","private_key":"SECRET-NOT-A-KEY","token_uri":"http://x"}"#
            .write(toFile: path, atomically: true, encoding: .utf8)
        defer { try? FileManager.default.removeItem(atPath: path) }
        XCTAssertThrowsError(try loadServiceAccount(path: path)) { error in
            XCTAssertTrue("\(error)".contains(path))
            XCTAssertFalse("\(error)".contains("SECRET"))
        }
        XCTAssertThrowsError(try loadServiceAccount(path: path + ".missing"))
    }
}
