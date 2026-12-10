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
        previousSecrets: [Data] = []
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
        var result = conn.fetchSession(config).putPrivate(hookKey, value: true)

        // --- Write phase (beforeSend) ---
        result = result.registerBeforeSend { c in
            guard c.assigns[Connection.sessionIgnoreKey] as? Bool != true else { return c }
            let touched = c.assigns[Connection.sessionTouchedKey] as? Bool ?? false
            guard touched else { return c }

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
