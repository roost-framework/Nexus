import Foundation
import Testing

@testable import Nexus

@Suite("SignedToken")
struct SignedTokenTests {
    struct User: Codable, Equatable { let id: Int }

    let secret = Data(repeating: 7, count: 32)

    @Test func test_signedToken_roundTrip() throws {
        let token = try SignedToken.sign(User(id: 42), secret: secret, salt: "user auth")

        let user = try SignedToken.verify(token, as: User.self, secret: secret, salt: "user auth")

        #expect(user == User(id: 42))
    }

    @Test func test_signedToken_isSafeInAURL() throws {
        let token = try SignedToken.sign("a/b+c d?é", secret: secret, salt: "s")

        #expect(token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) })
    }

    @Test func test_signedToken_forAnotherPurpose_isInvalid() throws {
        let token = try SignedToken.sign(User(id: 42), secret: secret, salt: "user auth")

        #expect(throws: SignedToken.Failure.invalid) {
            try SignedToken.verify(token, as: User.self, secret: secret, salt: "password reset")
        }
    }

    @Test func test_signedToken_olderThanMaxAge_isExpired() throws {
        let hourAgo = Date(timeIntervalSinceNow: -3600)
        let token = try SignedToken.sign(User(id: 42), secret: secret, salt: "s", issuedAt: hourAgo)

        #expect(throws: SignedToken.Failure.expired) {
            try SignedToken.verify(token, as: User.self, secret: secret, salt: "s", maxAge: 60)
        }
        #expect(try SignedToken.verify(token, as: User.self, secret: secret, salt: "s", maxAge: 7200) == User(id: 42))
    }

    @Test func test_signedToken_tamperedOrForeign_isInvalid() throws {
        let token = try SignedToken.sign(User(id: 42), secret: secret, salt: "s")
        let otherSecret = Data(repeating: 8, count: 32)

        #expect(throws: SignedToken.Failure.invalid) {
            try SignedToken.verify("x" + token, as: User.self, secret: secret, salt: "s")
        }
        #expect(throws: SignedToken.Failure.invalid) {
            try SignedToken.verify(token, as: User.self, secret: otherSecret, salt: "s")
        }
        #expect(throws: SignedToken.Failure.invalid) {
            try SignedToken.verify(token, as: String.self, secret: secret, salt: "s")
        }
        #expect(throws: SignedToken.Failure.invalid) {
            try SignedToken.verify("", as: User.self, secret: secret, salt: "s")
        }
    }

    // MARK: - Encrypted tokens

    /// Whether the value can be read out of a token without the secret.
    private func exposes(_ token: String, _ value: String) -> Bool {
        token.split(separator: ".").contains { segment in
            Base64URL.decode(String(segment)).map { String(decoding: $0, as: UTF8.self).contains(value) } ?? false
        }
    }

    @Test func test_encryptedToken_roundTrip() throws {
        let token = try SignedToken.encrypt(User(id: 42), secret: secret, salt: "user auth")

        #expect(try SignedToken.decrypt(token, as: User.self, secret: secret, salt: "user auth") == User(id: 42))
    }

    @Test func test_encryptedToken_hidesTheValue_whichASignedTokenDoesNot() throws {
        let value = "the-value-nobody-should-read"

        #expect(exposes(try SignedToken.sign(value, secret: secret, salt: "s"), value))
        #expect(!exposes(try SignedToken.encrypt(value, secret: secret, salt: "s"), value))
    }

    @Test func test_encryptedToken_isSafeInAURL() throws {
        let token = try SignedToken.encrypt("a/b+c d?é", secret: secret, salt: "s")

        #expect(token.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "-_.".contains($0)) })
    }

    @Test func test_encryptedToken_olderThanMaxAge_isExpired() throws {
        let hourAgo = Date(timeIntervalSinceNow: -3600)
        let token = try SignedToken.encrypt(User(id: 42), secret: secret, salt: "s", issuedAt: hourAgo)

        #expect(throws: SignedToken.Failure.expired) {
            try SignedToken.decrypt(token, as: User.self, secret: secret, salt: "s", maxAge: 60)
        }
        #expect(try SignedToken.decrypt(token, as: User.self, secret: secret, salt: "s", maxAge: 7200) == User(id: 42))
    }

    @Test func test_encryptedToken_tamperedForeignOrSigned_isInvalid() throws {
        let token = try SignedToken.encrypt(User(id: 42), secret: secret, salt: "s")
        let signed = try SignedToken.sign(User(id: 42), secret: secret, salt: "s")
        let otherSecret = Data(repeating: 8, count: 32)

        #expect(throws: SignedToken.Failure.invalid) {
            try SignedToken.decrypt("x" + token, as: User.self, secret: secret, salt: "s")
        }
        #expect(throws: SignedToken.Failure.invalid) {
            try SignedToken.decrypt(token, as: User.self, secret: otherSecret, salt: "s")
        }
        #expect(throws: SignedToken.Failure.invalid) {
            try SignedToken.decrypt(token, as: User.self, secret: secret, salt: "other purpose")
        }
        #expect(throws: SignedToken.Failure.invalid) {
            try SignedToken.decrypt(token, as: String.self, secret: secret, salt: "s")
        }
        #expect(throws: SignedToken.Failure.invalid) {
            try SignedToken.decrypt(signed, as: User.self, secret: secret, salt: "s")
        }
        #expect(throws: SignedToken.Failure.invalid) {
            try SignedToken.verify(token, as: User.self, secret: secret, salt: "s")
        }
    }
}
