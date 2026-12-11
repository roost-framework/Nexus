import Foundation
import HTTPTypes

/// Configuration for the session plug.
public struct SessionConfig: Sendable {

    /// The secret key for HMAC-SHA256 signing of session cookies.
    ///
    /// Must be at least 32 bytes: the initializer stops the process on a
    /// shorter one. This key must remain stable across application
    /// restarts — rotating the key invalidates all existing sessions.
    public var secret: Data

    /// The name of the session cookie. Defaults to `"_nexus_session"`.
    public var cookieName: String

    /// The `Path` attribute on the session cookie. Defaults to `"/"`.
    public var path: String

    /// The `Domain` attribute on the session cookie. Defaults to `nil`.
    public var domain: String?

    /// The session lifetime in seconds. Defaults to 86 400 (24 hours).
    ///
    /// Sent as the cookie's `Max-Age` attribute and enforced by the server:
    /// a cookie written more than `maxAge` seconds ago is ignored even if the
    /// client still presents it. `nil` makes a browser-session cookie that the
    /// server never expires.
    public var maxAge: Int?

    /// Whether the cookie requires HTTPS. Defaults to `true`.
    public var secure: Bool

    /// Whether to hide the cookie from JavaScript. Defaults to `true`.
    public var httpOnly: Bool

    /// The `SameSite` attribute. Defaults to `.lax`.
    public var sameSite: Cookie.SameSite

    /// Secrets that were ``secret`` before, still accepted when reading a
    /// cookie. Defaults to none.
    ///
    /// To change the secret without signing everyone out, move the old one
    /// here. Cookies are always written with ``secret``, so a session moves
    /// to it the next time it changes; drop the old secret once ``maxAge``
    /// has passed.
    public var previousSecrets: [Data]

    /// Whether the cookie is encrypted as well as signed. Defaults to
    /// `false`: the client cannot alter its session but can read it.
    ///
    /// Turn it on when the session holds something the user must not see.
    /// Changing it invalidates the sessions already handed out.
    public var encrypt: Bool

    /// Where sessions are kept on the server, or `nil`, the default, to keep
    /// them in the cookie.
    ///
    /// With a store, the cookie holds only the session's id, signed with
    /// ``secret``. The session can outgrow a cookie, is never seen by the
    /// client, and ``Connection/clearSession(drop:)`` revokes it for every
    /// copy of the cookie. ``Connection/renewSession()`` moves it to a new
    /// id. ``encrypt`` does not apply.
    public var store: (any SessionStore)?

    /// Creates a session configuration.
    ///
    /// - Parameters:
    ///   - secret: The HMAC signing key. A secret shorter than 32 bytes is a
    ///     precondition failure.
    ///   - cookieName: The cookie name. Defaults to `"_nexus_session"`.
    ///   - path: The cookie path. Defaults to `"/"`.
    ///   - domain: The cookie domain. Defaults to `nil`.
    ///   - maxAge: The cookie max-age in seconds. Defaults to 86 400.
    ///   - secure: Whether to require HTTPS. Defaults to `true`.
    ///   - httpOnly: Whether to hide from JavaScript. Defaults to `true`.
    ///   - sameSite: The SameSite attribute. Defaults to `.lax`.
    ///   - encrypt: Whether to encrypt the cookie. Defaults to `false`.
    ///   - previousSecrets: Former secrets still accepted when reading.
    ///     Each must be at least 32 bytes. Defaults to none.
    ///   - store: Where to keep sessions on the server. Defaults to `nil`:
    ///     in the cookie.
    public init(
        secret: Data,
        cookieName: String = "_nexus_session",
        path: String = "/",
        domain: String? = nil,
        maxAge: Int? = 86_400,
        secure: Bool = true,
        httpOnly: Bool = true,
        sameSite: Cookie.SameSite = .lax,
        encrypt: Bool = false,
        previousSecrets: [Data] = [],
        store: (any SessionStore)? = nil
    ) {
        precondition(secret.count >= 32, "SessionConfig.secret must be at least 32 bytes")
        precondition(
            previousSecrets.allSatisfy { $0.count >= 32 },
            "SessionConfig.previousSecrets must each be at least 32 bytes"
        )
        self.secret = secret
        self.cookieName = cookieName
        self.path = path
        self.domain = domain
        self.maxAge = maxAge
        self.secure = secure
        self.httpOnly = httpOnly
        self.sameSite = sameSite
        self.encrypt = encrypt
        self.previousSecrets = previousSecrets
        self.store = store
    }
}

/// A plug that manages signed, cookie-based sessions.
///
/// On each request the plug reads the session cookie, verifies its
/// HMAC-SHA256 signature, checks that it was written at most
/// ``SessionConfig/maxAge`` seconds ago, deserializes the session into a
/// `[String: String]` dictionary, and stores it in
/// ``Connection/assigns`` under ``Connection/sessionKey``.
///
/// A `beforeSend` callback serializes the session back into a signed
/// cookie when it has been modified during the request.
///
/// This is the Nexus equivalent of Elixir's `Plug.Session` with a
/// cookie store backed by `Plug.Crypto.MessageVerifier`.
///
/// > Note: Session data is stored **in the cookie** and is therefore
/// > limited to ~4 KB. Keep session values small. The data is signed
/// > but **not encrypted** — do not store secrets in the session.
///
/// > Important: A cookie store cannot revoke one session. ``Connection/clearSession(drop:)``
/// > makes the browser delete its cookie, but a copy taken earlier stays
/// > valid until ``SessionConfig/maxAge`` has passed. Keep `maxAge` short
/// > for sensitive applications.
///
/// ```swift
/// let session = sessionPlug(SessionConfig(
///     secret: Data("my-32-byte-minimum-secret-key!!!".utf8)
/// ))
/// let app = pipeline([session, router])
/// ```
///
/// - Parameter config: The session configuration.
/// - Returns: A plug that manages cookie-based sessions.
public func sessionPlug(_ config: SessionConfig) -> Plug {
    { conn in
        // Fetch once so a nested pipeline cannot discard earlier session changes.
        let hookKey = "nexus.session.\(config.cookieName)"
        guard conn.privateData[hookKey] == nil else { return conn }
        if let store = config.store {
            return try await storedSession(conn.putPrivate(hookKey, value: true), config, store)
        }
        var result = conn.fetchSession(config).putPrivate(hookKey, value: true)

        // --- Write phase (beforeSend) ---
        result = result.registerBeforeSend { c in
            guard c.mayWriteSession else { return c }

            let shouldDrop = c.assigns[Connection.sessionDropKey] as? Bool ?? false
            if shouldDrop {
                return c.deleteRespCookie(
                    config.cookieName,
                    path: config.path,
                    domain: config.domain
                )
            }

            let sessionData = c.assigns[Connection.sessionKey] as? [String: String] ?? [:]
            guard let token = try? SessionPayload(data: sessionData).token(secret: config.secret, encrypt: config.encrypt)
            else {
                return c
            }

            let cookie = Cookie(
                name: config.cookieName,
                value: token,
                path: config.path,
                domain: config.domain,
                maxAge: config.maxAge,
                secure: config.secure,
                httpOnly: config.httpOnly,
                sameSite: config.sameSite
            )
            return c.putRespCookie(cookie)
        }

        return result
    }
}

/// The session plug for a ``SessionConfig/store``: loads the session named by
/// the cookie and saves it before the response is sent.
private func storedSession(_ conn: Connection, _ config: SessionConfig, _ store: any SessionStore) async throws
    -> Connection
{
    let idKey = "nexus.session.\(config.cookieName).id"
    var id: String?
    // A session set already, by initTestSession say, is kept in place of the
    // cookie's, as fetchSession keeps it.
    if !conn.isSessionFetched, let token = conn.reqCookies[config.cookieName] {
        id = ([config.secret] + config.previousSecrets).lazy
            .compactMap { MessageSigning.verify(token: token, secret: $0) }
            .first.map { String(decoding: $0, as: UTF8.self) }
            // Only what newSessionID makes: another token signed with the
            // secret, a cookie-mode session say, never reaches the store.
            .flatMap { isSessionID($0) ? $0 : nil }
    }
    var data: [String: String]?
    if let id { data = try await store.load(id: id) }
    if data == nil { id = nil }

    var loaded = conn.isSessionFetched ? conn : conn.assign(key: Connection.sessionKey, value: data ?? [:])
    if let id { loaded = loaded.putPrivate(idKey, value: id) }
    return loaded
        .registerBeforeSend { (c: Connection) async throws -> Connection in
            guard c.mayWriteSession else { return c }
            let current = c.privateData[idKey] as? String

            if c.assigns[Connection.sessionDropKey] as? Bool ?? false {
                if let current { try await store.delete(id: current) }
                return c.deleteRespCookie(config.cookieName, path: config.path, domain: config.domain)
            }

            var saveID = current ?? newSessionID()
            if let current, c.assigns[Connection.sessionRenewKey] as? Bool ?? false {
                // A new id after sign-in: an id known before it opens nothing.
                try await store.delete(id: current)
                saveID = newSessionID()
            } else if let current, try await store.load(id: current) == nil {
                // Deleted while this request ran, by a sign-out say: writing
                // it back would undo that.
                return c
            }
            try await store.save(id: saveID, data: c.sessionData, maxAge: config.maxAge)
            return c.putRespCookie(Cookie(
                name: config.cookieName,
                value: MessageSigning.sign(payload: Data(saveID.utf8), secret: config.secret),
                path: config.path,
                domain: config.domain,
                maxAge: config.maxAge,
                secure: config.secure,
                httpOnly: config.httpOnly,
                sameSite: config.sameSite
            ))
        }
}

/// 32 random bytes from the system generator, which is cryptographically
/// secure on every supported platform.
private func newSessionID() -> String {
    Base64URL.encode(Data((0..<32).map { _ in UInt8.random(in: .min ... .max) }))
}

/// Whether `id` has the shape of a ``newSessionID()``: 43 Base64URL characters.
private func isSessionID(_ id: String) -> Bool {
    id.utf8.count == 43
        && id.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "-"), UInt8(ascii: "_"):
                true
            default:
                false
            }
        }
}
