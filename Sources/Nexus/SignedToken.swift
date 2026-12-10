import Foundation

#if canImport(CryptoKit)
import CryptoKit
#else
import Crypto
#endif

/// Signed tokens that expire: the equivalent of Elixir's `Phoenix.Token`.
///
/// Use them to hand a client a value it must present later and cannot
/// alter: the user of a WebSocket, an email confirmation, a password reset.
/// A token made by ``sign(_:secret:salt:issuedAt:)`` is signed, not
/// encrypted, so the client can read its value. When the value must stay
/// hidden, use ``encrypt(_:secret:salt:issuedAt:)``.
///
/// `salt` names what the token is for. The signing key is derived from the
/// secret and the salt, so a token signed for one purpose does not verify
/// for another.
///
/// ```swift
/// let token = try SignedToken.sign(user.id, secret: secret, salt: "socket")
///
/// // Later, when the client opens its WebSocket with ?token=…
/// let userID = try SignedToken.verify(token, as: Int.self, secret: secret, salt: "socket")
/// ```
public enum SignedToken {

    /// Why a token was refused.
    public enum Failure: Error, Equatable, Sendable {
        /// The token is malformed, was signed with another secret or salt,
        /// or does not hold a value of the expected type.
        case invalid
        /// The signature is valid but the token is older than `maxAge`.
        case expired
    }

    fileprivate struct Payload<Value> {
        let data: Value
        /// When the token was signed, in seconds since 1970.
        let issuedAt: Int
    }

    /// Signs `value` into a token that is safe to put in a URL.
    ///
    /// - Parameters:
    ///   - value: The value to carry.
    ///   - secret: The application secret. Must be at least 32 bytes.
    ///   - salt: What the token is for, such as `"user auth"`.
    ///   - issuedAt: The time recorded in the token. Defaults to now.
    /// - Returns: The token.
    /// - Throws: The encoding error if `value` cannot be encoded as JSON.
    public static func sign<Value: Encodable>(
        _ value: Value,
        secret: Data,
        salt: String,
        issuedAt: Date = Date()
    ) throws -> String {
        let payload = Payload(data: value, issuedAt: Int(issuedAt.timeIntervalSince1970))
        return MessageSigning.sign(payload: try JSONEncoder().encode(payload), secret: key(secret, salt))
    }

    /// Returns the value of a token signed with the same secret and salt at
    /// most `maxAge` seconds ago.
    ///
    /// - Parameters:
    ///   - token: The token presented by the client.
    ///   - type: The type of the value it carries.
    ///   - secret: The application secret. Must be at least 32 bytes.
    ///   - salt: What the token is for; the salt it was signed with.
    ///   - maxAge: The oldest acceptable token, in seconds. Defaults to
    ///     86 400 (one day).
    /// - Returns: The value the token carries.
    /// - Throws: ``Failure``.
    public static func verify<Value: Decodable>(
        _ token: String,
        as type: Value.Type = Value.self,
        secret: Data,
        salt: String,
        maxAge: Int = 86_400
    ) throws(Failure) -> Value {
        try open(MessageSigning.verify(token: token, secret: key(secret, salt)), maxAge: maxAge)
    }

    /// Encrypts `value` into a token that is safe to put in a URL, and that
    /// the client can neither alter nor read.
    ///
    /// - Parameters:
    ///   - value: The value to carry.
    ///   - secret: The application secret. Must be at least 32 bytes.
    ///   - salt: What the token is for, such as `"password reset"`.
    ///   - issuedAt: The time recorded in the token. Defaults to now.
    /// - Returns: The token.
    /// - Throws: The encoding error if `value` cannot be encoded as JSON, or
    ///   ``MessageEncryptionError`` if encryption fails.
    public static func encrypt<Value: Encodable>(
        _ value: Value,
        secret: Data,
        salt: String,
        issuedAt: Date = Date()
    ) throws -> String {
        let payload = Payload(data: value, issuedAt: Int(issuedAt.timeIntervalSince1970))
        return try MessageEncryption.encrypt(payload: try JSONEncoder().encode(payload), secret: key(secret, salt))
    }

    /// Returns the value of a token encrypted with the same secret and salt
    /// at most `maxAge` seconds ago.
    ///
    /// - Parameters:
    ///   - token: The token presented by the client.
    ///   - type: The type of the value it carries.
    ///   - secret: The application secret. Must be at least 32 bytes.
    ///   - salt: What the token is for; the salt it was encrypted with.
    ///   - maxAge: The oldest acceptable token, in seconds. Defaults to
    ///     86 400 (one day).
    /// - Returns: The value the token carries.
    /// - Throws: ``Failure``.
    public static func decrypt<Value: Decodable>(
        _ token: String,
        as type: Value.Type = Value.self,
        secret: Data,
        salt: String,
        maxAge: Int = 86_400
    ) throws(Failure) -> Value {
        try open(try? MessageEncryption.decrypt(token: token, secret: key(secret, salt)), maxAge: maxAge)
    }

    /// Decodes an authenticated payload and enforces its age.
    private static func open<Value: Decodable>(_ data: Data?, maxAge: Int) throws(Failure) -> Value {
        guard let data, let payload = try? JSONDecoder().decode(Payload<Value>.self, from: data)
        else { throw .invalid }
        guard Int(Date().timeIntervalSince1970) - payload.issuedAt <= maxAge else { throw .expired }
        return payload.data
    }

    /// HKDF, as ``MessageEncryption`` uses: one pass, cheap enough to run on
    /// every call. ``KeyGenerator`` is for passwords and far too slow here.
    private static func key(_ secret: Data, _ salt: String) -> Data {
        precondition(secret.count >= 32, "SignedToken secret must be at least 32 bytes")
        let derived = HKDF<SHA256>.deriveKey(
            inputKeyMaterial: SymmetricKey(data: secret),
            info: Data(salt.utf8),
            outputByteCount: 32
        )
        return derived.withUnsafeBytes { Data($0) }
    }
}

extension SignedToken.Payload: Encodable where Value: Encodable {}
extension SignedToken.Payload: Decodable where Value: Decodable {}
