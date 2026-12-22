import Foundation
import XCTVapor
@testable import RungicPushRelay

// covers: desktop.rungic-link-push/E5
final class RateLimitTests: XCTestCase {
    var h: Harness!

    override func setUp() async throws {
        h = try await Harness()
    }

    override func tearDown() async throws {
        try await h.shutdown()
        h = nil
    }

    private func retryAfter(_ res: TestingHTTPResponse) -> Int? {
        res.headers.first(name: "Retry-After").flatMap(Int.init)
    }

    func testCallLimitsPerMinuteAndDay() async throws {
        try await h.putDevice()
        // Align to the start of a minute and of a day so the windows are predictable.
        let t = h.clock.now.timeIntervalSince1970
        h.clock.advance(86400 - t.truncatingRemainder(dividingBy: 86400))

        for i in 0..<10 {
            let res = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c\(i)"))
            XCTAssertEqual(res.status, .ok)
        }
        h.clock.advance(10)
        let limited = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c10"))
        XCTAssertEqual(limited.status, .tooManyRequests)
        XCTAssertEqual(errorCode(limited), "rate_limited")
        XCTAssertEqual(retryAfter(limited), 50)
        XCTAssertEqual(h.production.sent.count, 10)

        // A new minute allows ten more, until the daily 200.
        var sent = 10
        while sent < 200 {
            h.clock.advance(60)
            for _ in 0..<10 {
                let res = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c"))
                XCTAssertEqual(res.status, .ok)
                sent += 1
            }
        }
        h.clock.advance(60)
        let daily = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c"))
        XCTAssertEqual(daily.status, .tooManyRequests)
        let wait = try XCTUnwrap(retryAfter(daily))
        XCTAssertGreaterThan(wait, 60)
        XCTAssertLessThanOrEqual(wait, 86400)
        XCTAssertEqual(h.production.sent.count, 200)

        // SMS has its own budget.
        let sms = try await h.send(.POST, "/v1/devices/\(devX)/sms", json: SMSReq(count: 1))
        XCTAssertEqual(sms.status, .ok)

        // The next day is open again.
        h.clock.advance(Double(wait))
        let nextDay = try await h.send(.POST, "/v1/devices/\(devX)/call", json: CallReq(call: "c"))
        XCTAssertEqual(nextDay.status, .ok)
    }

    func testSMSLimitPerMinute() async throws {
        try await h.putDevice()
        let t = h.clock.now.timeIntervalSince1970
        h.clock.advance(60 - t.truncatingRemainder(dividingBy: 60))
        for _ in 0..<30 {
            let res = try await h.send(.POST, "/v1/devices/\(devX)/sms", json: SMSReq(count: 1))
            XCTAssertEqual(res.status, .ok)
        }
        let limited = try await h.send(.POST, "/v1/devices/\(devX)/sms", json: SMSReq(count: 1))
        XCTAssertEqual(limited.status, .tooManyRequests)
        XCTAssertEqual(retryAfter(limited), 60)
    }

    func testSMSLimitPerDay() async throws {
        var limits = RelayLimits()
        limits.smsPerMinute = 1000
        limits.pushesPerSecond = 1000
        let h2 = try await Harness(limits: limits)
        do {
            try await dailySMS(h2)
        } catch {
            try await h2.shutdown()
            throw error
        }
        try await h2.shutdown()
    }

    private func dailySMS(_ h2: Harness) async throws {
        try await h2.putDevice()
        let t = h2.clock.now.timeIntervalSince1970
        h2.clock.advance(86400 - t.truncatingRemainder(dividingBy: 86400))
        for _ in 0..<500 {
            let res = try await h2.send(.POST, "/v1/devices/\(devX)/sms", json: SMSReq(count: 1))
            XCTAssertEqual(res.status, .ok)
        }
        let limited = try await h2.send(.POST, "/v1/devices/\(devX)/sms", json: SMSReq(count: 1))
        XCTAssertEqual(limited.status, .tooManyRequests)
        XCTAssertEqual(retryAfter(limited), 86400)
    }

    func testDeviceChangesPerHour() async throws {
        let t = h.clock.now.timeIntervalSince1970
        h.clock.advance(3600 - t.truncatingRemainder(dividingBy: 3600))
        for i in 0..<30 {
            let res = i % 2 == 0
                ? try await h.putDevice()
                : try await h.send(.DELETE, "/v1/devices/\(devX)")
            XCTAssertEqual(res.status, .noContent)
        }
        h.clock.advance(100)
        let limited = try await h.putDevice()
        XCTAssertEqual(limited.status, .tooManyRequests)
        XCTAssertEqual(retryAfter(limited), 3500)
        let limitedDelete = try await h.send(.DELETE, "/v1/devices/\(devX)")
        XCTAssertEqual(limitedDelete.status, .tooManyRequests)
        // Another gateway is not affected.
        let other = try await h.putDevice(gateway: gwB)
        XCTAssertEqual(other.status, .noContent)
    }

    func testNewGatewaysPerSourceIP() async throws {
        let ip = "203.0.113.9"
        for i in 0..<10 {
            let gateway = numberedGateway(i + 1)
            let res = try await h.putDevice(gateway: gateway, ip: ip)
            XCTAssertEqual(res.status, .noContent)
        }
        let eleventh = String(repeating: "e", count: 64)
        let limited = try await h.putDevice(gateway: eleventh, ip: ip)
        XCTAssertEqual(limited.status, .tooManyRequests)
        XCTAssertEqual(errorCode(limited), "rate_limited")
        XCTAssertNotNil(retryAfter(limited))
        let exists = await h.store.gatewayExists(eleventh)
        XCTAssertFalse(exists)

        // Known gateways from that IP keep working; the same new gateway from another IP is accepted.
        let known = try await h.putDevice(gateway: numberedGateway(1), ip: ip)
        XCTAssertEqual(known.status, .noContent)
        let otherIP = try await h.putDevice(gateway: eleventh, ip: "203.0.114.9")
        XCTAssertEqual(otherIP.status, .noContent)

        // The rejected attempt was logged with the truncated IP.
        let lines = try h.logs.decoded()
        let rejected = try XCTUnwrap(lines.first { $0.status == 429 })
        XCTAssertTrue(rejected.limited)
        XCTAssertEqual(rejected.ip, "203.0.113.0/24")
    }

    func testGlobalPushesPerSecond() async throws {
        let t = h.clock.now.timeIntervalSince1970
        h.clock.advance(1 - t.truncatingRemainder(dividingBy: 1))
        try await h.putDevice(gateway: gwA)
        try await h.putDevice(gateway: gwB)
        for i in 0..<50 {
            let gateway = i < 30 ? gwA : gwB
            let res = try await h.send(.POST, "/v1/devices/\(devX)/sms", gateway: gateway, json: SMSReq(count: 1))
            XCTAssertEqual(res.status, .ok, "push \(i)")
        }
        let limited = try await h.send(.POST, "/v1/devices/\(devX)/call", gateway: gwB, json: CallReq(call: "c"))
        XCTAssertEqual(limited.status, .tooManyRequests)
        XCTAssertEqual(retryAfter(limited), 1)
        h.clock.advance(1)
        let next = try await h.send(.POST, "/v1/devices/\(devX)/call", gateway: gwB, json: CallReq(call: "c"))
        XCTAssertEqual(next.status, .ok)
    }
}
