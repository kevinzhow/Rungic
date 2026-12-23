import AsyncHTTPClient
import Foundation
import JWTKit
import Vapor

// Android pushes through Firebase Cloud Messaging's HTTP v1 API
// (https://firebase.google.com/docs/reference/fcm/rest/v1/projects.messages/send), authorised by
// an OAuth2 access token that the relay gets for its service account
// (https://developers.google.com/identity/protocols/oauth2/service-account#httprest): a JWT signed
// RS256 with the account's key (jwt-kit) is exchanged at the account's token_uri, and the token is
// kept until shortly before it expires. Messages are data-only: the app builds its own notification
// or call screen from `rl`'s sealed contents, which the relay and Google cannot read.

/// The fields of a Google service-account key file the relay uses. Never logged or printed.
public struct ServiceAccount: Decodable, Sendable {
    public var projectID: String
    public var clientEmail: String
    public var privateKey: String
    public var privateKeyID: String?
    public var tokenURI: String

    enum CodingKeys: String, CodingKey {
        case projectID = "project_id"
        case clientEmail = "client_email"
        case privateKey = "private_key"
        case privateKeyID = "private_key_id"
        case tokenURI = "token_uri"
    }

    public init(projectID: String, clientEmail: String, privateKey: String, privateKeyID: String?, tokenURI: String) {
        self.projectID = projectID
        self.clientEmail = clientEmail
        self.privateKey = privateKey
        self.privateKeyID = privateKeyID
        self.tokenURI = tokenURI
    }
}

/// Reads the service-account file. Errors name the path only, never the contents.
public func loadServiceAccount(path: String) throws -> ServiceAccount {
    let data: Data
    do {
        data = try Data(contentsOf: URL(fileURLWithPath: path))
    } catch {
        throw StartupError(description: "cannot read FCM service account file \(path)")
    }
    let account: ServiceAccount
    do {
        account = try JSONDecoder().decode(ServiceAccount.self, from: data)
    } catch {
        throw StartupError(description: "FCM service account file \(path) is not a service-account key (project_id, client_email, private_key, token_uri)")
    }
    do {
        _ = try Insecure.RSA.PrivateKey(pem: account.privateKey)
    } catch {
        throw StartupError(description: "FCM service account file \(path): private_key is not an RSA key")
    }
    return account
}

/// The OAuth2 assertion for a service account (Google's "JWT claim set").
struct GoogleAssertion: JWTPayload {
    var iss: String
    var scope: String
    var aud: String
    var iat: IssuedAtClaim
    var exp: ExpirationClaim

    func verify(using algorithm: some JWTAlgorithm) async throws {
        try exp.verifyNotExpired()
    }
}

public struct FCMAuthError: Error, CustomStringConvertible {
    /// The token endpoint's HTTP status; 0 when it could not be reached.
    public var status: Int
    public var reason: String
    public var description: String { "OAuth2 token: \(status) \(reason)" }
}

/// Access tokens for one service account, kept until a minute before they expire. One fetch at a
/// time: callers that arrive while a fetch runs wait for it.
public actor GoogleAccessTokens {
    public static let scope = "https://www.googleapis.com/auth/firebase.messaging"
    static let margin: TimeInterval = 60

    let account: ServiceAccount
    let http: HTTPClient
    let keys: JWTKeyCollection
    let now: @Sendable () -> Date
    private var cached: (token: String, expires: Date)?
    private var pending: Task<(token: String, expires: Date), any Error>?

    /// How many tokens were fetched (tests check the cache).
    public private(set) var fetches = 0

    public init(account: ServiceAccount, http: HTTPClient, now: @escaping @Sendable () -> Date = { Date() }) async throws {
        self.account = account
        self.http = http
        self.now = now
        let keys = JWTKeyCollection()
        let kid = account.privateKeyID.map { JWKIdentifier(string: $0) }
        await keys.add(rsa: try Insecure.RSA.PrivateKey(pem: account.privateKey), digestAlgorithm: .sha256, kid: kid)
        self.keys = keys
    }

    public func token() async throws -> String {
        if let cached, cached.expires.timeIntervalSince(now()) > Self.margin {
            return cached.token
        }
        if let pending {
            return try await pending.value.token
        }
        let task = Task { try await self.fetch() }
        pending = task
        defer { pending = nil }
        let fresh = try await task.value
        cached = fresh
        return fresh.token
    }

    /// FCM refused the token (401): the next push fetches a new one.
    public func invalidate() {
        cached = nil
    }

    private struct TokenReply: Decodable {
        var access_token: String
        var expires_in: Int
    }

    private struct TokenError: Decodable {
        var error: String?
    }

    private func fetch() async throws -> (token: String, expires: Date) {
        fetches += 1
        let issued = now()
        let assertion = GoogleAssertion(
            iss: account.clientEmail, scope: Self.scope, aud: account.tokenURI,
            iat: .init(value: issued), exp: .init(value: issued.addingTimeInterval(3600)))
        let jwt = try await keys.sign(assertion, kid: account.privateKeyID.map { JWKIdentifier(string: $0) })
        var form = URLComponents()
        form.queryItems = [
            URLQueryItem(name: "grant_type", value: "urn:ietf:params:oauth:grant-type:jwt-bearer"),
            URLQueryItem(name: "assertion", value: jwt),
        ]
        var request = HTTPClientRequest(url: account.tokenURI)
        request.method = .POST
        request.headers.add(name: "Content-Type", value: "application/x-www-form-urlencoded")
        request.body = .bytes(ByteBuffer(string: form.percentEncodedQuery ?? ""))
        let response: HTTPClientResponse
        let body: ByteBuffer
        do {
            response = try await http.execute(request, timeout: .seconds(10))
            body = try await response.body.collect(upTo: 1 << 16)
        } catch {
            throw FCMAuthError(status: 0, reason: "unreachable")
        }
        guard response.status == .ok else {
            let reason = (try? JSONDecoder().decode(TokenError.self, from: body))?.error ?? "HTTP \(response.status.code)"
            throw FCMAuthError(status: Int(response.status.code), reason: reason)
        }
        guard let reply = try? JSONDecoder().decode(TokenReply.self, from: body), !reply.access_token.isEmpty else {
            throw FCMAuthError(status: Int(response.status.code), reason: "malformed token reply")
        }
        return (reply.access_token, issued.addingTimeInterval(TimeInterval(reply.expires_in)))
    }
}

// MARK: - Messages

/// The v1 `Message` the relay sends: a token, string data and Android delivery options.
public struct FCMMessage: Codable, Sendable, Equatable {
    public struct Android: Codable, Sendable, Equatable {
        public var priority: String
        public var ttl: String
    }

    public var token: String
    public var data: [String: String]
    public var android: Android
}

struct FCMSendBody: Codable {
    var message: FCMMessage
}

/// Builds the two Android pushes. Payloads come only from here.
public enum AndroidNotifications {
    /// A call rings for about a minute; after that a late wake only rings a call that has ended.
    public static let callTTL = 60
    /// As the APNs SMS push (24 hours).
    public static let smsTTL = RelayNotifications.smsExpiry

    public static func call(token: String, call: String, sealed: String?) -> FCMMessage {
        var data = ["v": "1", "kind": "call", "call": call]
        data["sealed"] = sealed
        return FCMMessage(token: token, data: data, android: .init(priority: "HIGH", ttl: "\(callTTL)s"))
    }

    public static func sms(token: String, count: Int, sealed: String?) -> FCMMessage {
        var data = ["v": "1", "kind": "sms", "count": String(count)]
        data["sealed"] = sealed
        return FCMMessage(token: token, data: data, android: .init(priority: "HIGH", ttl: "\(smsTTL)s"))
    }
}

/// Sends one FCM message. The relay's production sender is `FCMClient`.
public protocol FCMSending: Sendable {
    func send(_ message: FCMMessage) async -> PushOutcome
}

/// FCM HTTP v1 over AsyncHTTPClient.
public struct FCMClient: FCMSending {
    public static let endpoint = "https://fcm.googleapis.com"
    /// FCM error codes (google.firebase.fcm.v1.FcmError) that mean the token is dead for this
    /// project: https://firebase.google.com/docs/reference/fcm/rest/v1/ErrorCode
    public static let invalidTokenCodes: Set<String> = ["UNREGISTERED", "INVALID_ARGUMENT", "SENDER_ID_MISMATCH"]

    let projectID: String
    let tokens: GoogleAccessTokens
    let http: HTTPClient
    let endpoint: String

    public init(projectID: String, tokens: GoogleAccessTokens, http: HTTPClient, endpoint: String = FCMClient.endpoint) {
        self.projectID = projectID
        self.tokens = tokens
        self.http = http
        self.endpoint = endpoint
    }

    struct ErrorReply: Decodable {
        struct Detail: Decodable {
            var type: String?
            var errorCode: String?
            enum CodingKeys: String, CodingKey {
                case type = "@type"
                case errorCode
            }
        }
        struct Body: Decodable {
            var code: Int?
            var status: String?
            var details: [Detail]?
        }
        var error: Body
    }

    struct SentReply: Decodable {
        var name: String
    }

    public func send(_ message: FCMMessage) async -> PushOutcome {
        let access: String
        do {
            access = try await tokens.token()
        } catch let error as FCMAuthError {
            return error.status == 0 ? .unreachable : .rejected(status: error.status, reason: "oauth: \(error.reason)")
        } catch {
            return .rejected(status: 0, reason: "oauth: cannot sign")
        }
        var request = HTTPClientRequest(url: "\(endpoint)/v1/projects/\(projectID)/messages:send")
        request.method = .POST
        request.headers.add(name: "Authorization", value: "Bearer \(access)")
        request.headers.add(name: "Content-Type", value: "application/json")
        let response: HTTPClientResponse
        let body: ByteBuffer
        do {
            request.body = .bytes(ByteBuffer(data: try JSONEncoder().encode(FCMSendBody(message: message))))
            response = try await http.execute(request, timeout: .seconds(10))
            body = try await response.body.collect(upTo: 1 << 16)
        } catch {
            return .unreachable
        }
        let status = Int(response.status.code)
        if status == 200 {
            let name = (try? JSONDecoder().decode(SentReply.self, from: body))?.name ?? ""
            return .sent(apnsID: name)
        }
        if status == 401 {
            await tokens.invalidate()
        }
        let reply = try? JSONDecoder().decode(ErrorReply.self, from: body)
        let code = reply?.error.details?.compactMap(\.errorCode).first ?? reply?.error.status
        return .rejected(status: status, reason: code)
    }
}
