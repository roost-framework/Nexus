import Foundation
import HTTPTypes

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// A plug that enforces HTTP Basic authentication.
///
/// Parses the `Authorization: Basic <base64>` header and calls the
/// provided `validate` closure with the decoded username and password.
/// If validation fails or the header is missing/malformed, responds
/// with 401 Unauthorized and a `WWW-Authenticate` challenge header.
///
/// ```swift
/// let auth = basicAuth { username, password in
///     try await users.verify(username, password)
/// }
/// let app = pipeline([auth, router])
/// ```
///
/// - Parameters:
///   - realm: The authentication realm for the `WWW-Authenticate` header.
///     Defaults to `"Nexus"`.
///   - validate: A closure that receives `(username, password)` and returns
///     `true` if credentials are valid. Either may be empty.
/// - Returns: A plug that enforces Basic authentication.
public func basicAuth(
    realm: String = "Nexus",
    validate: @escaping @Sendable (String, String) async throws -> Bool
) -> Plug {
    { conn in
        guard let (username, password) = conn.parseBasicAuth(),
            try await validate(username, password)
        else {
            return conn.requestBasicAuth(realm: realm).halted()
        }
        return conn.assign(key: "basic_auth_username", value: username)
    }
}

/// A plug that enforces HTTP Basic authentication against one fixed pair of
/// credentials, compared in constant time.
///
/// ```swift
/// let app = pipeline([basicAuth(username: "admin", password: adminPassword), router])
/// ```
///
/// - Parameters:
///   - username: The expected username.
///   - password: The expected password.
///   - realm: The authentication realm for the `WWW-Authenticate` header.
///     Defaults to `"Nexus"`.
/// - Returns: A plug that enforces Basic authentication.
public func basicAuth(username: String, password: String, realm: String = "Nexus") -> Plug {
    // Digests have one length, so timing does not tell the expected lengths either.
    let digest: @Sendable (String) -> [UInt8] = { Array(SHA256.hash(data: Data($0.utf8))) }
    let expectedUsername = digest(username)
    let expectedPassword = digest(password)
    return basicAuth(realm: realm) { username, password in
        // Both halves are always compared, so timing does not tell which one is wrong.
        let usernameMatches = constantTimeEqual(digest(username), expectedUsername)
        let passwordMatches = constantTimeEqual(digest(password), expectedPassword)
        return usernameMatches && passwordMatches
    }
}

/// Encodes a username and password as an `Authorization` header value for
/// HTTP Basic authentication. Useful in tests and for outgoing requests.
///
/// - Parameters:
///   - username: The username. It must not contain a colon.
///   - password: The password.
/// - Returns: `"Basic "` followed by the Base64 of `username:password`.
public func encodeBasicAuth(username: String, password: String) -> String {
    "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
}

extension Connection {

    /// Reads the username and password from the request's
    /// `Authorization: Basic` header.
    ///
    /// Compare the result with the expected values in constant time, as
    /// ``basicAuth(username:password:realm:)`` does.
    ///
    /// - Returns: The credentials, either of which may be empty, or `nil`
    ///   when the header is missing or is not valid Basic authentication.
    public func parseBasicAuth() -> (username: String, password: String)? {
        guard let header = request.headerFields[.authorization], header.hasPrefix("Basic "),
            let data = Data(base64Encoded: String(header.dropFirst(6))),
            let decoded = String(data: data, encoding: .utf8),
            let colon = decoded.firstIndex(of: ":")
        else { return nil }
        return (String(decoded[..<colon]), String(decoded[decoded.index(after: colon)...]))
    }

    /// Asks the client for Basic authentication: status 401, a
    /// `WWW-Authenticate` challenge and `"Unauthorized"` as the body.
    ///
    /// The connection is not halted, so the response can still be customized;
    /// call ``halted()`` to stop the pipeline.
    ///
    /// - Parameter realm: The authentication realm. Defaults to `"Nexus"`.
    /// - Returns: A connection carrying the challenge.
    public func requestBasicAuth(realm: String = "Nexus") -> Connection {
        var copy = self
        copy.response.status = .unauthorized
        copy.response.headerFields[.wwwAuthenticate] = "Basic realm=\"\(realm)\""
        copy.responseBody = .string("Unauthorized")
        return copy
    }
}
