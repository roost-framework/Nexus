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
}
