import AsyncHTTPClient
import Crypto
import Foundation
import NIOCore
import NIOSSL
import SwiftASN1
import X509
import XCTVapor
@testable import RungicPushRelay

/// Starts the real server with TLS on an ephemeral port and talks to it with AsyncHTTPClient.
/// All keys and certificates are generated here and live only in a temp directory.
// covers: desktop.rungic-link-push/E5
final class MutualTLSTests: XCTestCase {
    struct Identity {
        let key: P256.Signing.PrivateKey
        let der: [UInt8]
        let pem: String
    }

    static func makeIdentity(commonName: String) throws -> Identity {
        let key = P256.Signing.PrivateKey()
        let name = try DistinguishedName { CommonName(commonName) }
        let now = Date()
        let certificate = try Certificate(
            version: .v3,
            serialNumber: Certificate.SerialNumber(),
            publicKey: Certificate.PublicKey(key.publicKey),
            notValidBefore: now.addingTimeInterval(-3600),
            notValidAfter: now.addingTimeInterval(3600),
            issuer: name,
            subject: name,
            signatureAlgorithm: .ecdsaWithSHA256,
            extensions: Certificate.Extensions(),
            issuerPrivateKey: Certificate.PrivateKey(key)
        )
        var serializer = DER.Serializer()
        try serializer.serialize(certificate)
        return Identity(key: key, der: serializer.serializedBytes, pem: try certificate.serializeAsPEM().pemString)
    }

    func testGatewayIdentityComesFromClientCertificate() async throws {
        let directory = NSTemporaryDirectory() + "relay-tls-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: directory) }

        let server = try Self.makeIdentity(commonName: "relay")
        try server.pem.write(toFile: directory + "/server.pem", atomically: true, encoding: .utf8)
        try server.key.pemRepresentation.write(toFile: directory + "/server.key", atomically: true, encoding: .utf8)
        let gateway = try Self.makeIdentity(commonName: "gateway")
        let expectedID = hex(SHA256.hash(data: gateway.der))

        let app = try await Application.make(.testing)
        let store = try RelayStore(directory: directory + "/data")
        let fake = FakeAPNS()
        let logs = LogCapture()
        try configureMutualTLS(app, certPath: directory + "/server.pem", keyPath: directory + "/server.key",
                               hostname: "127.0.0.1", port: 0)
        installRelay(on: app, service: RelayService(
            topic: testTopic, store: store, clients: APNSClients(production: fake, sandbox: fake),
            identity: CertificateIdentity(), sink: logs
        ))

        var clients: [HTTPClient] = []
        do {
            try await app.server.start(address: nil)
            let port = try XCTUnwrap(app.http.server.shared.localAddress?.port)
            let base = "https://127.0.0.1:\(port)"

            // A gateway presenting its certificate.
            var tls = TLSConfiguration.makeClientConfiguration()
            tls.certificateVerification = .none  // test only; real gateways pin the relay's DER SHA-256
            tls.certificateChain = [.certificate(try NIOSSLCertificate(bytes: gateway.der, format: .der))]
            tls.privateKey = .privateKey(try NIOSSLPrivateKey(bytes: Array(gateway.key.derRepresentation), format: .der))
            let withCert = HTTPClient(eventLoopGroupProvider: .singleton, configuration: .init(tlsConfiguration: tls))
            clients.append(withCert)

            var put = HTTPClientRequest(url: "\(base)/v1/devices/\(devX)")
            put.method = .PUT
            put.headers.add(name: "content-type", value: "application/json")
            put.body = .bytes(ByteBuffer(data: try JSONEncoder().encode(PutBody(voipToken: voipTok))))
            let putResponse = try await withCert.execute(put, timeout: .seconds(10))
            XCTAssertEqual(putResponse.status, .noContent)
            XCTAssertEqual(putResponse.version, .http1_1)

            let snapshot = await store.snapshot()
            XCTAssertEqual(snapshot.gateways.map(\.id), [expectedID])
            XCTAssertEqual(snapshot.devices.first?.gateway, expectedID)
            XCTAssertEqual(logs.lines.count, 1)
            XCTAssertEqual(try logs.decoded().first?.gw, String(expectedID.prefix(8)))
            XCTAssertEqual(try logs.decoded().first?.ip, "127.0.0.0/24")

            var call = HTTPClientRequest(url: "\(base)/v1/devices/\(devX)/call")
            call.method = .POST
            call.headers.add(name: "content-type", value: "application/json")
            call.body = .bytes(ByteBuffer(data: try JSONEncoder().encode(CallReq(call: "c1"))))
            let callResponse = try await withCert.execute(call, timeout: .seconds(10))
            XCTAssertEqual(callResponse.status, .ok)
            XCTAssertEqual(fake.sent.first?.deviceToken, voipTok)

            // A client without a certificate does not get through the handshake.
            var noCertTLS = TLSConfiguration.makeClientConfiguration()
            noCertTLS.certificateVerification = .none
            let withoutCert = HTTPClient(eventLoopGroupProvider: .singleton, configuration: .init(tlsConfiguration: noCertTLS))
            clients.append(withoutCert)
            do {
                let response = try await withoutCert.execute(HTTPClientRequest(url: "\(base)/v1/health"), timeout: .seconds(10))
                XCTFail("request without a client certificate got \(response.status)")
            } catch {
                // The relay refuses the handshake with a certificate_required alert.
                XCTAssertTrue(String(describing: error).contains("CERTIFICATE_REQUIRED"), "\(error)")
            }

            // TLS 1.2 is refused even with a certificate.
            var oldTLS = tls
            oldTLS.maximumTLSVersion = .tlsv12
            let tls12 = HTTPClient(eventLoopGroupProvider: .singleton, configuration: .init(tlsConfiguration: oldTLS))
            clients.append(tls12)
            do {
                let response = try await tls12.execute(HTTPClientRequest(url: "\(base)/v1/health"), timeout: .seconds(2))
                XCTFail("TLS 1.2 request got \(response.status)")
            } catch {
                // AsyncHTTPClient retries failed handshakes until the deadline, then reports the last error.
                XCTAssertTrue(String(describing: error).contains("PROTOCOL_VERSION"), "\(error)")
            }

            XCTAssertEqual(logs.lines.count, 2, "failed handshakes never reach the routes")
        } catch {
            XCTFail("\(error)")
        }
        for client in clients {
            try await client.shutdown()
        }
        await app.server.shutdown()
        try await app.asyncShutdown()
    }

    func testGatewayIDIsSHA256OfDER() throws {
        let identity = try Self.makeIdentity(commonName: "g")
        let certificate = try Certificate(derEncoded: identity.der)
        XCTAssertEqual(try CertificateIdentity.gatewayID(of: certificate), hex(SHA256.hash(data: identity.der)))
        XCTAssertEqual(CertificateIdentity.gatewayID(derBytes: identity.der).count, 64)
    }
}
