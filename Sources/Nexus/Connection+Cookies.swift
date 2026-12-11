import Foundation
import HTTPTypes

// MARK: - Request Cookies

extension Connection {

    /// Cookies parsed from the `Cookie` request header.
    ///
    /// Parses the semicolon-separated `name=value` pairs in the `Cookie`
    /// header. Values are returned as-is — no percent-decoding is applied
    /// because cookie values are opaque strings (RFC 6265 Section 4.2).
    ///
    /// For duplicate names the first value wins.
    ///
    /// Returns an empty dictionary when no `Cookie` header is present.
    public var reqCookies: [String: String] {
        guard let header = request.headerFields[.cookie] else {
            return [:]
        }
        var cookies: [String: String] = [:]
        for pair in header.split(separator: ";") {
            let trimmed = pair.drop(while: { $0 == " " })
            let parts = trimmed.split(separator: "=", maxSplits: 1)
            guard let key = parts.first else { continue }
            let name = String(key)
            let value: String
            if parts.count > 1 {
                value = String(parts[1])
            } else {
                value = ""
            }
            if cookies[name] == nil {
                cookies[name] = value
            }
        }
        return cookies
    }
}

// MARK: - Response Cookies

extension Connection {

    /// Returns a copy with a `Set-Cookie` response header appended.
    ///
    /// Each call appends a new `Set-Cookie` field. Multiple cookies produce
    /// multiple headers, as required by RFC 6265 Section 4.1.
    ///
    /// - Parameter cookie: The cookie to set.
    /// - Returns: A new connection with the header appended.
    public func putRespCookie(_ cookie: Cookie) -> Connection {
        var copy = self
        copy.response.headerFields.append(
            HTTPField(name: .setCookie, value: cookie.headerValue)
        )
        return copy
    }

    /// Returns a copy with a `Set-Cookie` header that instructs the browser
    /// to delete the named cookie.
    ///
    /// Emits a `Set-Cookie` with an empty value and `Max-Age=0`, which causes
    /// compliant browsers to remove the cookie.
    ///
    /// - Parameters:
    ///   - name: The cookie name to delete.
    ///   - path: The path scope. Defaults to `"/"`.
    ///   - domain: The domain scope. Defaults to `nil`.
    /// - Returns: A new connection with the deletion header appended.
    public func deleteRespCookie(
        _ name: String,
        path: String = "/",
        domain: String? = nil
    ) -> Connection {
        let cookie = Cookie(
            name: name,
            value: "",
            path: path,
            domain: domain,
            maxAge: 0
        )
        return putRespCookie(cookie)
    }
}

// MARK: - Signed and Encrypted Cookies

extension Connection {

    /// Returns a copy with a `Set-Cookie` header for `cookie`, its value
    /// signed with `secret`, as `put_resp_cookie` does in Plug with `sign: true`.
    ///
    /// The client can read the value but not change it:
    /// ``signedReqCookie(_:secret:previousSecrets:)`` returns it only while
    /// the signature holds. The signature is tied to the cookie's name, so a
    /// value signed for one cookie is refused under another. With a
    /// `maxAge`, the value is also refused once the cookie should have
    /// expired, even if the client kept it.
    ///
    /// ```swift
    /// let conn = try conn.putRespCookie(Cookie(name: "remember", value: user.id, maxAge: 2_592_000), sign: secret)
    ///
    /// // On a later request
    /// let userID = conn.signedReqCookie("remember", secret: secret)
    /// ```
    ///
    /// - Parameters:
    ///   - cookie: The cookie, with its value in clear.
    ///   - secret: The application secret. Must be at least 32 bytes.
    /// - Returns: A new connection with the header appended.
    /// - Throws: The error of ``SignedToken/sign(_:secret:salt:issuedAt:)``.
    public func putRespCookie(_ cookie: Cookie, sign secret: Data) throws -> Connection {
        var signed = cookie
        signed.value = try SignedToken.sign(CookieValue(cookie), secret: secret, salt: cookieSalt(cookie.name))
        return putRespCookie(signed)
    }

    /// Returns a copy with a `Set-Cookie` header for `cookie`, its value
    /// encrypted with `secret`, as `put_resp_cookie` does in Plug with
    /// `encrypt: true`.
    ///
    /// The client can neither read nor change the value:
    /// ``encryptedReqCookie(_:secret:previousSecrets:)`` returns it. As with
    /// a signed cookie, the value is tied to the cookie's name and to its
    /// `maxAge`.
    ///
    /// - Parameters:
    ///   - cookie: The cookie, with its value in clear.
    ///   - secret: The application secret. Must be at least 32 bytes.
    /// - Returns: A new connection with the header appended.
    /// - Throws: The error of ``SignedToken/encrypt(_:secret:salt:issuedAt:)``.
    public func putRespCookie(_ cookie: Cookie, encrypt secret: Data) throws -> Connection {
        var encrypted = cookie
        encrypted.value = try SignedToken.encrypt(CookieValue(cookie), secret: secret, salt: cookieSalt(cookie.name))
        return putRespCookie(encrypted)
    }

    /// The value of the request cookie `name`, set with
    /// ``putRespCookie(_:sign:)``, or `nil` when the cookie is missing,
    /// altered, signed for another cookie or with another secret, or expired.
    ///
    /// - Parameters:
    ///   - name: The cookie's name.
    ///   - secret: The application secret.
    ///   - previousSecrets: Former secrets still accepted, as in
    ///     ``SessionConfig``. Defaults to none.
    /// - Returns: The value in clear.
    public func signedReqCookie(_ name: String, secret: Data, previousSecrets: [Data] = []) -> String? {
        reqCookie(name, secrets: [secret] + previousSecrets) { token, secret throws(SignedToken.Failure) in
            try SignedToken.verify(token, as: CookieValue.self, secret: secret, salt: cookieSalt(name), maxAge: .max)
        }
    }

    /// The value of the request cookie `name`, set with
    /// ``putRespCookie(_:encrypt:)``, or `nil` when the cookie is missing,
    /// altered, encrypted for another cookie or with another secret, or
    /// expired.
    ///
    /// - Parameters:
    ///   - name: The cookie's name.
    ///   - secret: The application secret.
    ///   - previousSecrets: Former secrets still accepted, as in
    ///     ``SessionConfig``. Defaults to none.
    /// - Returns: The value in clear.
    public func encryptedReqCookie(_ name: String, secret: Data, previousSecrets: [Data] = []) -> String? {
        reqCookie(name, secrets: [secret] + previousSecrets) { token, secret throws(SignedToken.Failure) in
            try SignedToken.decrypt(token, as: CookieValue.self, secret: secret, salt: cookieSalt(name), maxAge: .max)
        }
    }

    /// The first value `open` accepts under one of `secrets`, unless expired.
    private func reqCookie(
        _ name: String,
        secrets: [Data],
        open: (String, Data) throws(SignedToken.Failure) -> CookieValue
    ) -> String? {
        guard let token = reqCookies[name] else { return nil }
        for secret in secrets {
            guard let cookie = try? open(token, secret) else { continue }
            if let expires = cookie.expires, expires < Int(Date().timeIntervalSince1970) { return nil }
            return cookie.value
        }
        return nil
    }
}

/// What a signed or encrypted cookie carries: its value, and when it stops
/// being accepted, in seconds since 1970, from its `Max-Age`.
struct CookieValue: Codable {
    let value: String
    let expires: Int?

    init(value: String, expires: Int?) {
        self.value = value
        self.expires = expires
    }

    init(_ cookie: Cookie) {
        // A Max-Age too large to add never expires.
        let expires = cookie.maxAge.flatMap { maxAge in
            let (sum, overflow) = Int(Date().timeIntervalSince1970).addingReportingOverflow(maxAge)
            return overflow ? nil : sum
        }
        self.init(value: cookie.value, expires: expires)
    }
}

/// The salt of a cookie's signature, as Plug derives it: a value signed for
/// one cookie does not verify for another.
private func cookieSalt(_ name: String) -> String {
    "\(name)_cookie"
}
