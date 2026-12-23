import APNS
import APNSCore
import AsyncHTTPClient
import Crypto
import Foundation
import NIOSSL
import Vapor
import VaporAPNS

public struct StartupError: Error, CustomStringConvertible {
    public let description: String
}

/// Loads the .p8 key. Error messages name the path only, never the contents.
public func loadAPNSKey(path: String) throws -> P256.Signing.PrivateKey {
    let pem: String
    do {
        pem = try String(contentsOfFile: path, encoding: .utf8)
    } catch {
        throw StartupError(description: "cannot read APNs key file \(path)")
    }
    do {
        return try P256.Signing.PrivateKey(pemRepresentation: pem)
    } catch {
        throw StartupError(description: "APNs key file \(path) is not a PEM P-256 private key")
    }
}

/// Configures one VaporAPNS client per environment (production and development/sandbox).
public func configureAPNS(_ app: Application, config: RelayConfig) async throws -> APNSClients {
    let key = try loadAPNSKey(path: config.apnsKeyPath)
    await app.apns.configure(.jwt(privateKey: key, keyIdentifier: config.apnsKeyID, teamIdentifier: config.apnsTeamID))
    return APNSClients(
        production: await app.apns.client(.production),
        sandbox: await app.apns.client(.development)
    )
}

/// TLS 1.3 server with a mandatory client certificate. Any non-empty client chain is accepted
/// and handed to the request as its validated chain; identity is the leaf's SHA-256.
public func configureMutualTLS(_ app: Application, certPath: String, keyPath: String, hostname: String, port: Int) throws {
    let chain: [NIOSSLCertificate]
    let key: NIOSSLPrivateKey
    do {
        chain = try NIOSSLCertificate.fromPEMFile(certPath)
        key = try NIOSSLPrivateKey(file: keyPath, format: .pem)
    } catch {
        throw StartupError(description: "cannot load TLS certificate \(certPath) or key \(keyPath)")
    }
    guard !chain.isEmpty else { throw StartupError(description: "no certificate in \(certPath)") }
    var tls = TLSConfiguration.makeServerConfiguration(
        certificateChain: chain.map { .certificate($0) },
        privateKey: .privateKey(key)
    )
    tls.minimumTLSVersion = .tlsv13
    tls.certificateVerification = .noHostnameVerification

    var server = app.http.server.configuration
    server.hostname = hostname
    server.port = port
    server.tlsConfiguration = tls
    // HTTP/1.1 only: Vapor reads the peer chain from the TLS handler in the request's own channel
    // pipeline, which an HTTP/2 stream channel does not have (the chain would be nil).
    server.supportVersions = [.one]
    server.customCertificateVerifyCallbackWithMetadata = { certificates, promise in
        guard !certificates.isEmpty else {
            promise.succeed(.failed)
            return
        }
        promise.succeed(.certificateVerified(NIOSSL.VerificationMetadata(NIOSSL.ValidatedCertificateChain(certificates))))
    }
    app.http.server.configuration = server
}

/// The FCM sender for the configured service account, or nil when there is none. Fails (the relay
/// does not start) when a configured file cannot be read.
public func configureFCM(_ app: Application, config: RelayConfig) async throws -> (any FCMSending)? {
    guard let path = config.fcmServiceAccountPath else {
        app.logger.notice("no FCM service account: Android devices can register, their pushes answer 503")
        return nil
    }
    let account = try loadServiceAccount(path: path)
    let http = app.http.client.shared
    let tokens = try await GoogleAccessTokens(account: account, http: http)
    app.logger.notice("FCM: project \(account.projectID), Android package \(config.androidPackage)")
    return FCMClient(projectID: account.projectID, tokens: tokens, http: http)
}

/// Production setup for `serve`: store, APNs, FCM, mutual TLS, routes, and the `apns-check` command.
public func configureProduction(_ app: Application, config: RelayConfig, needServer: Bool) async throws {
    let clients = try await configureAPNS(app, config: config)
    app.asyncCommands.use(APNSCheckCommand(topic: config.topic, clients: clients), as: "apns-check")
    let fcm = try await configureFCM(app, config: config)
    if let fcm { app.asyncCommands.use(FCMCheckCommand(fcm: fcm), as: "fcm-check") }
    guard needServer else { return }
    try configureMutualTLS(app, certPath: config.tlsCertPath, keyPath: config.tlsKeyPath, hostname: "0.0.0.0", port: config.port)
    let store = try RelayStore(directory: config.dataDirectory)
    let service = RelayService(topic: config.topic, store: store, clients: clients, fcm: fcm,
                               androidPackage: config.androidPackage, identity: CertificateIdentity())
    installRelay(on: app, service: service)
}
