import Crypto
import SwiftASN1
import Vapor
import X509

/// Who is calling: the gateway id (hex SHA-256 of its certificate DER) and the source address.
public struct ClientContext: Sendable {
    public var gatewayID: String?
    /// Full source IP, used as the per-IP rate-limit key. Logs only ever see it truncated.
    public var sourceIP: String?

    public init(gatewayID: String?, sourceIP: String?) {
        self.gatewayID = gatewayID
        self.sourceIP = sourceIP
    }
}

/// Derives the caller's identity from a request. Production uses `CertificateIdentity`;
/// tests without TLS inject their own.
public protocol ClientIdentifying: Sendable {
    func context(for request: Request) -> ClientContext
}

/// The production identity: the TLS client certificate and the TCP peer address
/// (never `X-Forwarded-For`; the relay terminates TLS itself).
public struct CertificateIdentity: ClientIdentifying {
    public init() {}

    public func context(for request: Request) -> ClientContext {
        var gateway: String?
        if let leaf = request.peerCertificateChain?.leaf {
            gateway = try? Self.gatewayID(of: leaf)
        }
        return ClientContext(gatewayID: gateway, sourceIP: request.remoteAddress?.ipAddress)
    }

    /// Lowercase hex SHA-256 of the certificate's DER encoding.
    public static func gatewayID(of certificate: Certificate) throws -> String {
        var serializer = DER.Serializer()
        try serializer.serialize(certificate)
        return gatewayID(derBytes: serializer.serializedBytes)
    }

    public static func gatewayID(derBytes: [UInt8]) -> String {
        hex(SHA256.hash(data: derBytes))
    }
}

func hex<S: Sequence>(_ bytes: S) -> String where S.Element == UInt8 {
    let digits = Array("0123456789abcdef".utf8)
    var out = [UInt8]()
    for byte in bytes {
        out.append(digits[Int(byte >> 4)])
        out.append(digits[Int(byte & 0x0f)])
    }
    return String(decoding: out, as: UTF8.self)
}
