import Foundation

/// Why the client is asking for a fresh credential:
/// - `unauthorized` — HTTP 401: the credential is invalid or expired.
/// - `forbidden` — HTTP 403 `FORBIDDEN` / `REALM_SCOPE_MISMATCH`: the
///   credential is still valid but its scope no longer covers the request
///   (e.g. the app switched signed-in users, so the provider would now
///   mint a token for a different identity).
public enum AuthRefreshTrigger: Sendable {
    case unauthorized
    case forbidden
}

/// Low-level HTTP client for the Arca API.
///
/// Uses `URLSession` for networking. Handles:
/// - Bearer token injection on every request
/// - Standard `{ success, data, error }` envelope unwrapping
/// - Repeating a read answered 502, 503 or 504, at most twice. A mutation is
///   sent once, because the first one may have been carried out although its
///   answer was lost. The SDK's own methods repeat one only when it carries an
///   operation path, by which the server recognises it, and only when the
///   answer has no error code
/// - Single auth-refresh retry via `onUnauthorized` (token provider refresh)
///   on 401, and on 403 `FORBIDDEN` / `REALM_SCOPE_MISMATCH`
///
/// Thread-safe via NSLock on the mutable token. HTTP methods run concurrently
/// (no actor mailbox serialization) so parallel CDN fallback and gap fetches
/// are truly parallel.
public final class ArcaClient: @unchecked Sendable {
    private let tokenLock = NSLock()
    private var _token: String
    private var token: String {
        get { tokenLock.lock(); defer { tokenLock.unlock() }; return _token }
        set { tokenLock.lock(); defer { tokenLock.unlock() }; _token = newValue }
    }
    private let baseURL: URL
    private let session: URLSession
    /// Session for long-lived `text/event-stream` responses: the request
    /// timeout covers several missed 20 s heartbeats and the resource
    /// lifetime is unbounded, the way the WebSocket session is.
    let streamSession: URLSession
    private let decoder: JSONDecoder

    private let onUnauthorized: (@Sendable (AuthRefreshTrigger) async throws -> String)?
    private let onAuthError: (@Sendable (Error) -> Void)?
    private let log: ArcaLogger

    private static let transientStatuses: Set<Int> = [502, 503, 504]
    private static let maxRetries = 2
    private static let retryDelay: UInt64 = 1_000_000_000 // 1 second in nanoseconds

    /// HTTP header carrying the SDK's advertised capabilities (comma-separated).
    public static let clientCapabilitiesHeader = "X-Arca-Client-Capabilities"
    /// Capabilities this SDK advertises to the server over REST and the WS
    /// `auth` message. The server may gate opt-in features (e.g. the sim-only
    /// price overlay / server-authoritative pricing) to clients that advertise
    /// the matching token. Inert until a server-side feature reads it.
    ///
    /// `open-operation-states` says this SDK decodes an operation in any state,
    /// including ones it has no case for (``OperationState/unknown``). To a
    /// client that advertises capabilities without it, the server reports a
    /// `pending_review` operation as `pending`, because SDK versions before it
    /// failed to decode the whole response.
    public static let advertisedCapabilities: [String] = ["server-authoritative-pricing", "open-operation-states"]

    public init(
        token: String,
        baseURL: URL,
        urlSessionConfiguration: URLSessionConfiguration = .arcaDefault,
        onUnauthorized: (@Sendable (AuthRefreshTrigger) async throws -> String)? = nil,
        onAuthError: (@Sendable (Error) -> Void)? = nil,
        logger: ArcaLogger = .disabled
    ) {
        self._token = token
        self.baseURL = baseURL.appendingPathComponent("api/v1")
        self.session = URLSession(configuration: urlSessionConfiguration)
        // Same configuration (proxies, test protocol classes) with stream
        // timeouts; `copy()` keeps the caller's session untouched.
        let streamConfiguration = (urlSessionConfiguration.copy() as? URLSessionConfiguration) ?? urlSessionConfiguration
        streamConfiguration.timeoutIntervalForRequest = ArcaNetworkTimeouts.streamIdle
        streamConfiguration.timeoutIntervalForResource = TimeInterval.greatestFiniteMagnitude
        self.streamSession = URLSession(configuration: streamConfiguration)
        self.decoder = JSONDecoder()
        self.onUnauthorized = onUnauthorized
        self.onAuthError = onAuthError
        self.log = logger
    }

    /// Update the bearer token (e.g., after a token refresh).
    public func updateToken(_ newToken: String) {
        self.token = newToken
    }

    // MARK: - Public HTTP Methods

    public func get<T: Decodable>(_ path: String, query: [String: String]? = nil) async throws -> T {
        try await executeWithAuthRetry(method: "GET", path: path, query: query, repeating: .always)
    }

    public func post<T: Decodable>(_ path: String, query: [String: String]? = nil, body: (any Encodable)? = nil) async throws -> T {
        try await executeWithAuthRetry(method: "POST", path: path, query: query, body: body)
    }

    /// `post` for a body that carries `operationPath`: the server answers a
    /// second one with the operation of the first. Without a path it is sent once.
    func post<T: Decodable>(_ path: String, body: any Encodable, operationPath: String?) async throws -> T {
        try await executeWithAuthRetry(method: "POST", path: path, body: body, repeating: .forOperationPath(operationPath))
    }

    /// Funding mutations are one transmission. An unknown answer is recovered
    /// by the caller's original request identity, never an automatic replay.
    func postOnce<T: Decodable>(_ path: String, body: any Encodable) async throws -> T {
        try Task.checkCancellation()
        return try await requestWithRetry(method: "POST", path: path, body: body, repeating: .never)
    }

    /// `postOnce` for a route that takes its realm in the query.
    func postOnce<T: Decodable>(_ path: String, query: [String: String], body: any Encodable) async throws -> T {
        try Task.checkCancellation()
        return try await requestWithRetry(method: "POST", path: path, query: query, body: body, repeating: .never)
    }

    public func patch<T: Decodable>(_ path: String, query: [String: String]? = nil, body: (any Encodable)? = nil) async throws -> T {
        try await executeWithAuthRetry(method: "PATCH", path: path, query: query, body: body)
    }

    /// `patch` for a body that carries `operationPath`, as the `post` above.
    func patch<T: Decodable>(_ path: String, body: any Encodable, operationPath: String?) async throws -> T {
        try await executeWithAuthRetry(method: "PATCH", path: path, body: body, repeating: .forOperationPath(operationPath))
    }

    public func put<T: Decodable>(_ path: String, query: [String: String]? = nil, body: (any Encodable)? = nil) async throws -> T {
        try await executeWithAuthRetry(method: "PUT", path: path, query: query, body: body)
    }

    public func delete<T: Decodable>(_ path: String, query: [String: String]? = nil) async throws -> T {
        try await executeWithAuthRetry(method: "DELETE", path: path, query: query)
    }

    /// `delete` for a query that carries `operationPath`, as the `post` above.
    func delete<T: Decodable>(_ path: String, query: [String: String], operationPath: String?) async throws -> T {
        try await executeWithAuthRetry(method: "DELETE", path: path, query: query, repeating: .forOperationPath(operationPath))
    }

    // MARK: - Auth Retry Wrapper

    private func executeWithAuthRetry<T: Decodable>(
        method: String,
        path: String,
        query: [String: String]? = nil,
        body: (any Encodable)? = nil,
        repeating: RepeatRule = .never
    ) async throws -> T {
        do {
            return try await requestWithRetry(method: method, path: path, query: query, body: body, repeating: repeating)
        } catch {
            // A 403 on a provider-backed client can mean the cached token is
            // valid but scoped to a different identity than the provider would
            // now mint for (e.g. the app switched signed-in users). Refresh
            // once and retry. Without a provider, a 403 is a plain permission
            // denial: rethrow without emitting onAuthError (only 401s emit it
            // in that configuration).
            guard let trigger = Self.authRefreshTrigger(for: error), let onUnauthorized else {
                if Self.isUnauthorized(error) {
                    onAuthError?(error)
                }
                throw error
            }
            let status = trigger == .forbidden ? "403" : "401"
            log.notice("auth", "\(status) received, refreshing token and retrying",
                       metadata: ["httpMethod": method, "path": path])
            do {
                let newToken = try await onUnauthorized(trigger)
                self.token = newToken
                return try await requestWithRetry(method: method, path: path, query: query, body: body, repeating: repeating)
            } catch {
                log.error("auth", "token refresh failed after \(status)", error: error,
                          metadata: ["httpMethod": method, "path": path])
                onAuthError?(error)
                throw error
            }
        }
    }

    private static func isUnauthorized(_ error: Error) -> Bool {
        if case ArcaError.unauthorized = error { return true }
        return false
    }

    /// Maps an auth/authz rejection to the refresh trigger it should drive,
    /// or nil for errors that must not trigger a token refresh.
    private static func authRefreshTrigger(for error: Error) -> AuthRefreshTrigger? {
        switch error {
        case ArcaError.unauthorized: return .unauthorized
        case ArcaError.forbidden: return .forbidden
        default: return nil
        }
    }

    // MARK: - Retry Logic

    /// Whether a request answered 502, 503 or 504 is sent again.
    private enum RepeatRule {
        /// A read: it changes nothing.
        case always
        /// A mutation with an operation path. An answer with an error code is
        /// the server's own and stands; one without comes from something
        /// between the client and the server.
        case unlessCoded
        /// Any other mutation: a second one may be carried out a second time.
        case never

        static func forOperationPath(_ path: String?) -> RepeatRule {
            (path ?? "").isEmpty ? .never : .unlessCoded
        }

        func allows(_ failure: TransientHTTPError) -> Bool {
            switch self {
            case .always: return true
            case .unlessCoded: return !failure.coded
            case .never: return false
            }
        }
    }

    private func requestWithRetry<T: Decodable>(
        method: String,
        path: String,
        query: [String: String]? = nil,
        body: (any Encodable)? = nil,
        repeating: RepeatRule
    ) async throws -> T {
        var lastError: Error?

        for attempt in 0...Self.maxRetries {
            try Task.checkCancellation()
            do {
                return try await requestOnce(method: method, path: path, query: query, body: body)
            } catch let failure as TransientHTTPError {
                lastError = failure.underlying
                if attempt == Self.maxRetries || !repeating.allows(failure) {
                    throw failure.underlying
                }
                log.warning("network", "transient failure, retrying", error: failure.underlying,
                            metadata: [
                                "httpMethod": method,
                                "path": path,
                                "attempt": String(attempt + 1),
                                "maxRetries": String(Self.maxRetries),
                            ])
                try await Task.sleep(nanoseconds: Self.retryDelay)
            }
        }
        throw lastError!
    }

    // MARK: - Single Request

    private func requestOnce<T: Decodable>(
        method: String,
        path: String,
        query: [String: String]? = nil,
        body: (any Encodable)? = nil
    ) async throws -> T {
        let url = buildURL(path: path, query: query)
        var request = URLRequest(url: url)
        request.httpMethod = method
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(
            Self.advertisedCapabilities.joined(separator: ","),
            forHTTPHeaderField: Self.clientCapabilitiesHeader
        )

        if let body = body {
            request.httpBody = try JSONEncoder().encode(AnyEncodable(body))
        }

        log.debug("network", "request", metadata: [
            "httpMethod": method,
            "path": path,
        ])

        let data: Data
        let response: URLResponse

        do {
            (data, response) = try await session.data(for: request)
        } catch {
            log.warning("network", "network failure", error: error,
                        metadata: ["httpMethod": method, "path": path])
            throw ArcaError.networkError(underlying: error)
        }

        guard let httpResponse = response as? HTTPURLResponse else {
            log.error("network", "non-HTTP response",
                      metadata: ["httpMethod": method, "path": path])
            throw ArcaError.networkError(underlying: URLError(.badServerResponse))
        }

        log.debug("network", "response", metadata: [
            "httpMethod": method,
            "path": path,
            "statusCode": String(httpResponse.statusCode),
        ])

        do {
            return try unwrap(data: data, statusCode: httpResponse.statusCode,
                              method: method, path: path)
        } catch {
            let statusCode = httpResponse.statusCode
            let transient = Self.transientStatuses.contains(statusCode)
            let coded = transient && (try? decoder.decode(APIResponse<EmptyData>.self, from: data))?.error != nil
            var failure = error
            if case ArcaError.nonJsonResponse(_, let body) = error {
                failure = ArcaError.nonJsonResponse(statusCode: statusCode, body: "[\(method) \(path)] \(body)")
            } else if transient && !coded {
                // Not Arca's envelope: the status says more than the decoder.
                failure = ArcaError.unknown(code: "HTTP_\(statusCode)", message: "Request failed with status \(statusCode)", errorId: nil)
            }
            throw transient ? TransientHTTPError(underlying: failure, coded: coded) : failure
        }
    }

    // MARK: - Response Unwrapping

    private func unwrap<T: Decodable>(
        data: Data,
        statusCode: Int,
        method: String,
        path: String
    ) throws -> T {
        let envelope: APIResponse<T>
        do {
            envelope = try decoder.decode(APIResponse<T>.self, from: data)
        } catch let decodingError as DecodingError {
            if data.first == UInt8(ascii: "{") || data.first == UInt8(ascii: "[") {
                log.error("network", "response decode failed", error: decodingError,
                          metadata: [
                              "httpMethod": method,
                              "path": path,
                              "statusCode": String(statusCode),
                          ])
                throw ArcaError.decodingError(underlying: decodingError)
            }
            let body = String(data: data.prefix(200), encoding: .utf8) ?? "<binary>"
            log.error("network", "non-JSON response",
                      metadata: [
                          "httpMethod": method,
                          "path": path,
                          "statusCode": String(statusCode),
                          "bodyPreview": body,
                      ])
            throw ArcaError.nonJsonResponse(statusCode: statusCode, body: body)
        } catch {
            let body = String(data: data.prefix(200), encoding: .utf8) ?? "<binary>"
            log.error("network", "non-JSON response",
                      metadata: [
                          "httpMethod": method,
                          "path": path,
                          "statusCode": String(statusCode),
                          "bodyPreview": body,
                      ])
            throw ArcaError.nonJsonResponse(statusCode: statusCode, body: body)
        }

        if !envelope.success || envelope.data == nil {
            if statusCode == 401 {
                throw ArcaError.unauthorized(
                    message: envelope.error?.message ?? "Invalid or expired authentication",
                    errorId: envelope.error?.errorId
                )
            }
            if let error = envelope.error {
                let mapped = mapAPIError(
                    code: error.code,
                    message: error.message,
                    errorId: error.errorId,
                    details: error.details?.values
                )
                log.warning("network", "API error",
                            error: mapped,
                            metadata: [
                                "httpMethod": method,
                                "path": path,
                                "statusCode": String(statusCode),
                                "code": error.code,
                                "errorId": error.errorId ?? "",
                            ])
                throw mapped
            }
            log.warning("network", "request failed with no error envelope",
                        metadata: [
                            "httpMethod": method,
                            "path": path,
                            "statusCode": String(statusCode),
                        ])
            throw ArcaError.unknown(
                code: "UNKNOWN",
                message: "Request failed with status \(statusCode)",
                errorId: nil
            )
        }

        return envelope.data!
    }

    // MARK: - Server-sent events

    /// An authorised GET for a `text/event-stream` endpoint. `lastEventID`
    /// is sent as `Last-Event-ID` so the server resumes the stream.
    func streamRequest(path: String, query: [String: String]?, lastEventID: String?) -> URLRequest {
        var request = URLRequest(url: buildURL(path: path, query: query))
        request.httpMethod = "GET"
        request.setValue("text/event-stream", forHTTPHeaderField: "Accept")
        request.setValue("no-cache", forHTTPHeaderField: "Cache-Control")
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        request.setValue(
            Self.advertisedCapabilities.joined(separator: ","),
            forHTTPHeaderField: Self.clientCapabilitiesHeader
        )
        if let lastEventID {
            request.setValue(lastEventID, forHTTPHeaderField: "Last-Event-ID")
        }
        return request
    }

    /// The error a refused stream connection carries: the API envelope
    /// mapped exactly as the REST path maps it, or the raw status.
    func streamRefusal(data: Data, statusCode: Int) -> ArcaError {
        if let envelope = try? decoder.decode(APIResponse<EmptyData>.self, from: data), let error = envelope.error {
            if statusCode == 401 {
                return .unauthorized(message: error.message, errorId: error.errorId)
            }
            return mapAPIError(code: error.code, message: error.message, errorId: error.errorId, details: error.details?.values)
        }
        if statusCode == 401 {
            return .unauthorized(message: "Invalid or expired authentication", errorId: nil)
        }
        return .unknown(code: "HTTP_\(statusCode)", message: "Stream refused with status \(statusCode)", errorId: nil)
    }

    /// Whether a refresh hook is configured, so a stream can retry a 401/403
    /// once with a fresh credential.
    var canRefreshToken: Bool { onUnauthorized != nil }

    /// Ask the provider for a fresh credential and install it. Throws what
    /// the provider throws; also reports it through `onAuthError`.
    func refreshToken(_ trigger: AuthRefreshTrigger) async throws {
        guard let onUnauthorized else {
            throw ArcaError.unauthorized(message: "No token provider configured", errorId: nil)
        }
        do {
            self.token = try await onUnauthorized(trigger)
        } catch {
            onAuthError?(error)
            throw error
        }
    }

    // MARK: - URL Building

    private func buildURL(path: String, query: [String: String]?) -> URL {
        var components = URLComponents(url: baseURL.appendingPathComponent(path), resolvingAgainstBaseURL: true)!
        if let query = query, !query.isEmpty {
            components.queryItems = query.map { URLQueryItem(name: $0.key, value: $0.value) }
        }
        return components.url!
    }
}

// MARK: - Internal Helpers

/// An answer with HTTP status 502, 503 or 504. Never thrown to the caller, who
/// gets `underlying`.
private struct TransientHTTPError: Error {
    /// The error the answer stands for, with its code when it has one.
    let underlying: Error
    /// Whether the answer is the server's own, with an error code.
    let coded: Bool
}

/// `data` placeholder for envelopes read only for their error.
struct EmptyData: Decodable {}

/// Type-erased Encodable wrapper for encoding arbitrary request bodies.
private struct AnyEncodable: Encodable {
    private let encodeClosure: (Encoder) throws -> Void

    init(_ wrapped: any Encodable) {
        self.encodeClosure = { encoder in
            try wrapped.encode(to: encoder)
        }
    }

    func encode(to encoder: Encoder) throws {
        try encodeClosure(encoder)
    }
}
