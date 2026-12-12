import Foundation
import HTTPTypes

/// Configuration for the CSRF protection plug.
public struct CSRFConfig: Sendable {

    /// The session key where the CSRF token is stored.
    /// Defaults to `"_csrf_token"`.
    public var sessionKey: String

    /// The form parameter name checked for the CSRF token, in a URL-encoded
    /// or multipart body. Defaults to `"_csrf_token"`.
    public var formParam: String

    /// The HTTP header name checked as a fallback for the CSRF token.
    /// Defaults to `"x-csrf-token"`.
    public var headerName: String

    /// The hosts, besides the request's, whose tokens from
    /// ``csrfToken(for:conn:config:)`` are accepted, as `allow_hosts` does
    /// in Plug. An entry that starts with a dot allows every host ending
    /// with it: `".example.com"` allows `api.example.com`, not `example.com`.
    /// Defaults to none.
    public var allowHosts: [String]

    /// What the plug does with a request whose token is missing or wrong.
    public enum InvalidTokenAction: Sendable {
        /// Answer 403 and halt.
        case forbid
        /// Let the request through with an empty session: it runs as a
        /// signed-out visitor, and nothing it does to the session is kept,
        /// not even a renewal or a drop.
        /// For applications where a session is one of several ways to
        /// authenticate, such as an API that also accepts tokens.
        case clearSession
    }

    /// What to do with an invalid request. Defaults to
    /// ``InvalidTokenAction/forbid``.
    public var onInvalidToken: InvalidTokenAction

    /// Creates a CSRF configuration.
    ///
    /// - Parameters:
    ///   - sessionKey: The session key for the token. Defaults to `"_csrf_token"`.
    ///   - formParam: The form parameter name. Defaults to `"_csrf_token"`.
    ///   - headerName: The header name. Defaults to `"x-csrf-token"`.
    ///   - allowHosts: Other hosts whose host-bound tokens are accepted.
    ///     Defaults to none.
    ///   - onInvalidToken: What to do with an invalid request. Defaults to
    ///     answering 403.
    public init(
        sessionKey: String = "_csrf_token",
        formParam: String = "_csrf_token",
        headerName: String = "x-csrf-token",
        allowHosts: [String] = [],
        onInvalidToken: InvalidTokenAction = .forbid
    ) {
        self.sessionKey = sessionKey
        self.formParam = formParam
        self.headerName = headerName
        self.allowHosts = allowHosts
        self.onInvalidToken = onInvalidToken
    }
}

/// A plug that enforces CSRF (Cross-Site Request Forgery) protection.
///
/// Stores a random token in the session and validates it on
/// state-changing requests (POST, PUT, PATCH, DELETE). The token is
/// accepted from either a form parameter or an HTTP header.
///
/// The form parameter is read from ``Connection/formParams``: a URL-encoded
/// form and a multipart one, such as a form with a file input, both work
/// without ``bodyParser(_:)``. When the adapter streams multipart bodies, put
/// ``bodyParser(_:)`` first: a streamed body is not read here.
///
/// Safe methods (GET, HEAD, OPTIONS) skip validation but ensure a
/// token exists in the session for later use.
///
/// Requires ``sessionPlug(_:)`` to be earlier in the pipeline.
///
/// ```swift
/// let app = pipeline([
///     sessionPlug(SessionConfig(secret: mySecret)),
///     csrfProtection(),
///     router
/// ])
/// ```
///
/// To embed the token in a response (for forms or JSON APIs), use
/// ``csrfToken(conn:config:)``. It returns a masked token; the plug accepts
/// a masked token or the session token itself.
///
/// - Parameter config: The CSRF configuration. Defaults to `CSRFConfig()`.
/// - Returns: A plug that enforces CSRF protection.
public func csrfProtection(_ config: CSRFConfig = CSRFConfig()) -> Plug {
    { conn in
        let method = conn.request.method

        // Safe methods: ensure token exists, skip validation
        if method == .get || method == .head || method == .options {
            let (_, updated) = csrfToken(conn: conn, config: config)
            return updated
        }

        // State-changing methods: validate token
        let storedToken = conn.getSession(config.sessionKey)

        guard let storedToken, !storedToken.isEmpty else {
            return refuse(conn, config)
        }

        // Check form parameter first, then header
        let submittedToken: String?
        if let formToken = conn.formParams[config.formParam], !formToken.isEmpty {
            submittedToken = formToken
        } else if let headerName = HTTPField.Name(config.headerName) {
            submittedToken = conn.request.headerFields[headerName]
        } else {
            submittedToken = nil
        }

        guard let submittedToken,
            tokenMatches(submittedToken, storedToken)
                || hostTokenMatches(submittedToken, storedToken, host: conn.host, allowHosts: config.allowHosts)
        else {
            return refuse(conn, config)
        }

        return conn
    }
}

/// Returns the current CSRF token, generating one if needed.
///
/// Use this to embed the token in HTML forms or return it in JSON
/// responses so the client can include it on subsequent state-changing
/// requests.
///
/// The returned token is masked: the session token XORed with a fresh
/// random pad, as `Plug.CSRFProtection` does. Every call returns a different
/// string for the same session, so a compressed response does not leak the
/// session token (BREACH). All of them stay valid for the session.
///
/// ```swift
/// let (token, conn) = csrfToken(conn: conn)
/// return conn.json(value: ["csrf_token": token])
/// ```
///
/// - Parameters:
///   - conn: The current connection (must have passed through
///     ``sessionPlug(_:)``).
///   - config: The CSRF configuration. Defaults to `CSRFConfig()`.
/// - Returns: A tuple of `(token, connection)`. The connection may have
///   a newly generated token stored in its session.
public func csrfToken(
    conn: Connection,
    config: CSRFConfig = CSRFConfig()
) -> (String, Connection) {
    if let existing = conn.getSession(config.sessionKey), !existing.isEmpty {
        return (mask(existing), conn)
    }
    let token = Base64URL.encode(Data(randomBytes(32)))
    let updated = conn.putSession(key: config.sessionKey, value: token)
    return (mask(token), updated)
}

/// Returns a CSRF token for a form that posts to `url`, as
/// `get_csrf_token_for` does in Plug.
///
/// When `url` names a host, such as `https://api.example.com/upload` or
/// `//api.example.com/upload`, the token is tied to it: ``csrfProtection(_:)``
/// accepts it only on that host or one of ``CSRFConfig/allowHosts``. A
/// token that leaks to another application, through a form that posts there,
/// is then useless against this one. For a path, it is the token of
/// ``csrfToken(conn:config:)``.
///
/// ```swift
/// let (token, conn) = csrfToken(for: "https://uploads.example.com/new", conn: conn)
/// ```
///
/// - Parameters:
///   - url: Where the form posts.
///   - conn: The current connection (must have passed through
///     ``sessionPlug(_:)``).
///   - config: The CSRF configuration. Defaults to `CSRFConfig()`.
/// - Returns: A tuple of `(token, connection)`. The connection may have
///   a newly generated token stored in its session.
public func csrfToken(
    for url: String,
    conn: Connection,
    config: CSRFConfig = CSRFConfig()
) -> (String, Connection) {
    let (token, updated) = csrfToken(conn: conn, config: config)
    guard let host = URLComponents(string: url)?.host?.lowercased(), !host.isEmpty,
        let stored = updated.getSession(config.sessionKey)
    else { return (token, updated) }
    return (MessageSigning.sign(payload: Data(host.utf8), secret: hostTokenKey(stored)), updated)
}

// MARK: - Private Helpers

/// The key that signs host-bound tokens: one per session token, so a token
/// from another session never verifies.
private func hostTokenKey(_ stored: String) -> Data {
    Data("nexus.csrf.host:\(stored)".utf8)
}

/// Whether `submitted` is a host-bound token of this session for the
/// request's host or an allowed one.
private func hostTokenMatches(_ submitted: String, _ stored: String, host: String?, allowHosts: [String]) -> Bool {
    guard let payload = MessageSigning.verify(token: submitted, secret: hostTokenKey(stored)),
        let tokenHost = String(data: payload, encoding: .utf8)
    else { return false }
    if let host, tokenHost == host.lowercased() { return true }
    return allowHosts.contains { entry in
        let entry = entry.lowercased()
        return entry.hasPrefix(".") ? tokenHost.hasSuffix(entry) : tokenHost == entry
    }
}

/// Random bytes from the system generator, which is cryptographically secure
/// on every supported platform.
private func randomBytes(_ count: Int) -> [UInt8] {
    (0..<count).map { _ in UInt8.random(in: .min ... .max) }
}

/// Returns `base64url(pad + (token XOR pad))` for a fresh random pad.
private func mask(_ token: String) -> String {
    let bytes = Array(token.utf8)
    let pad = randomBytes(bytes.count)
    return Base64URL.encode(Data(pad + zip(bytes, pad).map { $0 ^ $1 }))
}

/// Whether `submitted` is a masked form of `stored`, or `stored` itself.
private func tokenMatches(_ submitted: String, _ stored: String) -> Bool {
    let storedBytes = Array(stored.utf8)
    if let masked = Base64URL.decode(submitted), masked.count == storedBytes.count * 2 {
        let unmasked = zip(masked.prefix(storedBytes.count), masked.suffix(storedBytes.count)).map { $0 ^ $1 }
        if constantTimeEqual(unmasked, storedBytes) { return true }
    }
    return constantTimeEqual(Array(submitted.utf8), storedBytes)
}

private func refuse(_ conn: Connection, _ config: CSRFConfig) -> Connection {
    switch config.onInvalidToken {
    case .forbid:
        var copy = conn
        copy.response.status = .forbidden
        copy.responseBody = .string("Forbidden")
        copy.isHalted = true
        return copy
    case .clearSession:
        // Locked, not merely ignored: a handler that renews or drops the
        // session must not write it either (login CSRF).
        return conn.assign(key: Connection.sessionKey, value: [String: String]())
            .configureSession(ignore: true)
            .putPrivate(Connection.sessionLockedKey, value: true)
    }
}

extension Connection {
    /// Forgets the CSRF token of this session, so the next call to
    /// ``csrfToken(conn:config:)`` makes a new one.
    ///
    /// Call it when a user signs in. A token handed out before sign-in may
    /// be known to someone else; a new one after sign-in cannot be.
    ///
    /// - Parameter config: The CSRF configuration. Defaults to `CSRFConfig()`.
    /// - Returns: A connection whose session no longer holds a CSRF token.
    public func deleteCSRFToken(_ config: CSRFConfig = CSRFConfig()) -> Connection {
        deleteSession(config.sessionKey)
    }
}

/// Constant-time comparison to prevent timing attacks.
func constantTimeEqual(_ a: [UInt8], _ b: [UInt8]) -> Bool {
    guard a.count == b.count else { return false }
    var result: UInt8 = 0
    for (x, y) in zip(a, b) {
        result |= x ^ y
    }
    return result == 0
}
