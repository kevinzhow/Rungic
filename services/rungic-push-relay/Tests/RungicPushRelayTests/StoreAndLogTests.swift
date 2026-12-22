import Foundation
import XCTVapor
@testable import RungicPushRelay

// covers: desktop.rungic-link-push/E5
final class StoreAndLogTests: XCTestCase {
    var h: Harness!

    override func setUp() async throws {
        h = try await Harness()
    }

    override func tearDown() async throws {
        try await h.shutdown()
        h = nil
    }

    private func mode(_ path: String) throws -> Int {
        let attributes = try FileManager.default.attributesOfItem(atPath: path)
        return (attributes[.posixPermissions] as? NSNumber)?.intValue ?? -1
    }

    func testStoreRoundTripsThroughFile() async throws {
        try await h.putDevice(gateway: gwA, voip: voipTok, alert: nil, environment: "sandbox")
        try await h.putDevice(gateway: gwB, voip: nil, alert: alertTok)
        let path = h.store.path
        XCTAssertEqual(try mode(path), 0o600)
        XCTAssertEqual(try mode(h.directory), 0o700)
        let leftovers = try FileManager.default.contentsOfDirectory(atPath: h.directory)
        XCTAssertEqual(leftovers, [RelayStore.fileName], "no temp file is left behind")

        // The file has the documented shape.
        let raw = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: path))) as? [String: Any]
        XCTAssertEqual(raw?["version"] as? Int, 1)
        let gateways = try XCTUnwrap(raw?["gateways"] as? [[String: Any]])
        XCTAssertEqual(Set(gateways.first.map { Array($0.keys) } ?? []), ["id", "created", "lastSeen"])
        let devices = try XCTUnwrap(raw?["devices"] as? [[String: Any]])
        XCTAssertEqual(Set(devices.first.map { Array($0.keys) } ?? []),
                       ["gateway", "device", "voipToken", "alertToken", "topic", "environment", "updated"])

        // A new store on the same directory loads the same state.
        let before = await h.store.snapshot()
        let reloaded = try RelayStore(directory: h.directory)
        let after = await reloaded.snapshot()
        XCTAssertEqual(before, after)
        XCTAssertEqual(after.gateways.count, 2)
        XCTAssertEqual(after.devices.count, 2)
        XCTAssertEqual(after.devices.first { $0.gateway == gwA }?.environment, .sandbox)
        XCTAssertNil(after.devices.first { $0.gateway == gwB }?.voipToken)
    }

    func testLastSeenUpdatesAtMostHourly() async throws {
        try await h.putDevice()
        let createdSnapshot = await h.store.snapshot()
        let created = try XCTUnwrap(createdSnapshot.gateways.first)
        XCTAssertEqual(created.lastSeen, h.clock.now)

        h.clock.advance(1800)
        try await h.send(.DELETE, "/v1/devices/\(devX)")
        let earlySnapshot = await h.store.snapshot()
        let early = try XCTUnwrap(earlySnapshot.gateways.first)
        XCTAssertEqual(early.lastSeen, created.lastSeen)

        h.clock.advance(1800)
        try await h.send(.DELETE, "/v1/devices/\(devX)")
        let laterSnapshot = await h.store.snapshot()
        let later = try XCTUnwrap(laterSnapshot.gateways.first)
        XCTAssertEqual(later.lastSeen, h.clock.now)
    }

    func testStoreDirectoryIsCreatedPrivate() async throws {
        let dir = NSTemporaryDirectory() + "relay-test-" + UUID().uuidString + "/nested"
        defer { try? FileManager.default.removeItem(atPath: (dir as NSString).deletingLastPathComponent) }
        let store = try RelayStore(directory: dir)
        XCTAssertEqual(try mode(dir), 0o700)
        try await store.createGateway(gwA, now: Date(timeIntervalSince1970: 1_800_000_000))
        XCTAssertEqual(try mode(store.path), 0o600)
        let reloaded = try RelayStore(directory: dir)
        let exists = await reloaded.gatewayExists(gwA)
        XCTAssertTrue(exists)
    }

    func testLogLinesCarryNoSecrets() async throws {
        let callID = "call-id-7f3a9"
        try await h.putDevice()
        try await h.send(.GET, "/v1/health")
        try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: callID, sealed: sealedValue))
        try await h.send(.POST, "/v1/devices/\(devX)/sms", json: SMSReq(count: 2, sealed: sealedValue))
        h.production.setBehavior(.reject(status: 500, reason: "InternalServerError"))
        try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: callID, sealed: sealedValue))
        h.production.setBehavior(.reject(status: 410, reason: "Unregistered"))
        try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: callID, sealed: sealedValue))
        try await h.send(.PUT, "/v1/devices/\(devX)", json: PutBody(voipToken: "zz"))
        h.production.setBehavior(.accept)
        for _ in 0..<30 { try await h.send(.POST, "/v1/devices/\(devX)/sms", json: SMSReq(count: 1, sealed: sealedValue)) }
        try await h.send(.DELETE, "/v1/devices/\(devX)")

        let lines = h.logs.lines
        XCTAssertGreaterThan(lines.count, 35)
        for line in lines {
            XCTAssertFalse(line.contains(voipTok), line)
            XCTAssertFalse(line.contains(alertTok), line)
            XCTAssertFalse(line.contains(sealedValue), line)
            XCTAssertFalse(line.contains(String(sealedValue.prefix(16))), line)
            XCTAssertFalse(line.contains(devX), line)
            XCTAssertFalse(line.contains(gwA), line)
            XCTAssertFalse(line.contains(callID), line)
            XCTAssertFalse(line.contains("198.51.100.77"), line)
            XCTAssertFalse(line.contains("\n"))
        }

        let decoded = try h.logs.decoded()
        XCTAssertEqual(decoded.count, lines.count)
        for entry in decoded {
            XCTAssertNotNil(ISO8601DateFormatter().date(from: entry.t.replacingOccurrences(of: #"\.\d+"#, with: "", options: .regularExpression)), entry.t)
            XCTAssertTrue(entry.t.hasSuffix("Z"))
            if let gw = entry.gw { XCTAssertEqual(gw.count, 8) }
            if let dev = entry.dev { XCTAssertEqual(dev, String(devX.prefix(8))) }
            XCTAssertGreaterThanOrEqual(entry.ms, 0)
        }
        XCTAssertEqual(decoded.map(\.route), [.put, .health, .call, .sms, .call, .call, .put] + Array(repeating: .sms, count: 30) + [.delete])

        let put = decoded[0]
        XCTAssertEqual(put.gw, String(gwA.prefix(8)))
        XCTAssertEqual(put.status, 204)
        XCTAssertEqual(put.newGateway, true)
        XCTAssertEqual(put.ip, "198.51.100.0/24")
        XCTAssertNil(put.apns)

        XCTAssertNil(decoded[1].ip, "ip is only logged on gateway creation and 429")
        XCTAssertEqual(decoded[1].status, 200)
        XCTAssertNil(decoded[1].dev)

        let call = decoded[2]
        XCTAssertEqual(call.status, 200)
        XCTAssertEqual(call.apns, 200)
        XCTAssertNotNil(call.apnsId)
        XCTAssertNil(call.reason)
        XCTAssertNil(call.ip)
        XCTAssertNil(call.newGateway)

        let failed = decoded[4]
        XCTAssertEqual(failed.status, 502)
        XCTAssertEqual(failed.apns, 500)
        XCTAssertEqual(failed.reason, "InternalServerError")

        let gone = decoded[5]
        XCTAssertEqual(gone.status, 410)
        XCTAssertEqual(gone.apns, 410)
        XCTAssertEqual(gone.reason, "Unregistered")

        let invalid = decoded[6]
        XCTAssertEqual(invalid.status, 400)
        XCTAssertFalse(invalid.limited)

        let limited = try XCTUnwrap(decoded.first { $0.status == 429 })
        XCTAssertTrue(limited.limited)
        XCTAssertEqual(limited.route, .sms)
        XCTAssertEqual(limited.ip, "198.51.100.0/24")
        XCTAssertNil(limited.apns)

        // Optional fields are written as explicit nulls.
        let raw = try XCTUnwrap(lines.first)
        let object = try XCTUnwrap(JSONSerialization.jsonObject(with: Data(raw.utf8)) as? [String: Any])
        for key in ["t", "gw", "dev", "route", "status", "apns", "reason", "apnsId", "ms", "limited"] {
            XCTAssertTrue(object.keys.contains(key), key)
        }
    }

    func testTruncatedIP() {
        XCTAssertEqual(truncatedIP("203.0.113.200"), "203.0.113.0/24")
        XCTAssertEqual(truncatedIP("2001:db8:abcd:12::1"), "2001:db8:abcd::/48")
        XCTAssertEqual(truncatedIP("::ffff:198.51.100.9"), "198.51.100.0/24")
        XCTAssertEqual(truncatedIP("fe80::1"), "fe80:0:0::/48")
        XCTAssertEqual(truncatedIP("not an ip"), "invalid")
    }
}
