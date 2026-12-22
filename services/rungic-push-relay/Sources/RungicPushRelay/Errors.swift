import Vapor

/// An error answered as `{"error":{"code":"...","message":"..."}}`.
public struct RelayError: Error, Sendable {
    public var status: HTTPResponseStatus
    public var code: String
    public var message: String
    public var retryAfter: Int?

    public init(_ status: HTTPResponseStatus, _ code: String, _ message: String, retryAfter: Int? = nil) {
        self.status = status
        self.code = code
        self.message = message
        self.retryAfter = retryAfter
    }

    static func invalid(_ message: String) -> RelayError { .init(.badRequest, "invalid", message) }
    static let notFound = RelayError(.notFound, "not_found", "no such device for this gateway")
    static let unauthorized = RelayError(.unauthorized, "unauthorized", "client certificate required")
    static func rateLimited(_ retryAfter: Int) -> RelayError {
        .init(.tooManyRequests, "rate_limited", "rate limit exceeded", retryAfter: retryAfter)
    }
}

struct ErrorBody: Content {
    struct Detail: Codable {
        var code: String
        var message: String
    }
    var error: Detail
}

/// Turns every error into the JSON error shape. Logs nothing (the request log line covers it).
struct RelayErrorMiddleware: AsyncMiddleware {
    func respond(to request: Request, chainingTo next: any AsyncResponder) async throws -> Response {
        do {
            return try await next.respond(to: request)
        } catch {
            let relayError: RelayError
            switch error {
            case let e as RelayError:
                relayError = e
            case is DecodingError:
                relayError = .invalid("malformed request body")
            case let abort as any AbortError:
                relayError = RelayError(abort.status, Self.code(for: abort.status), abort.status.reasonPhrase)
            default:
                relayError = RelayError(.internalServerError, "internal", "internal error")
            }
            let response = Response(status: relayError.status)
            try response.content.encode(
                ErrorBody(error: .init(code: relayError.code, message: relayError.message)), as: .json
            )
            if let retryAfter = relayError.retryAfter {
                response.headers.replaceOrAdd(name: "Retry-After", value: String(retryAfter))
            }
            return response
        }
    }

    static func code(for status: HTTPResponseStatus) -> String {
        switch status.code {
        case 400: "invalid"
        case 401: "unauthorized"
        case 404: "not_found"
        case 405: "method_not_allowed"
        case 413: "too_large"
        case 415: "unsupported_media_type"
        case 429: "rate_limited"
        default: status.code >= 500 ? "internal" : "error"
        }
    }
}
