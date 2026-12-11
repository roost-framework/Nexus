import Foundation
import HTTPTypes
import Testing
@testable import Nexus
import NexusTest

@Suite("Signed and encrypted cookies")
struct SignedCookieTests {
    let secret = Data(repeating: 7, count: 32)
    let otherSecret = Data(repeating: 8, count: 32)

    private func setCookie(_ conn: Connection) -> String {
        conn.response.headerFields[.setCookie] ?? ""
    }

    /// The next request of a browser that received `conn`'s response.
    private func next(_ conn: Connection) -> Connection {
        TestConnection.recycle(conn)
    }

    // MARK: - Signed

    @Test func test_signedCookie_readsBackItsValue() throws {
        let conn = try TestConnection.build().putRespCookie(Cookie(name: "remember", value: "user-4242"), sign: secret)
        #expect(setCookie(conn).hasPrefix("remember="))
        #expect(next(conn).reqCookies["remember"] != "user-4242")
        #expect(next(conn).signedReqCookie("remember", secret: secret) == "user-4242")
    }

    @Test func test_signedCookie_keepsTheCookieAttributes() throws {
        let cookie = Cookie(name: "remember", value: "x", path: "/app", maxAge: 60, secure: true, httpOnly: true, sameSite: .strict)
        let header = setCookie(try TestConnection.build().putRespCookie(cookie, sign: secret))
        #expect(header.hasSuffix("; Path=/app; Max-Age=60; Secure; HttpOnly; SameSite=Strict"))
    }

    @Test func test_signedCookie_alteredValue_isRefused() throws {
        let conn = try TestConnection.build().putRespCookie(Cookie(name: "remember", value: "user-4242"), sign: secret)
        let token = try #require(next(conn).reqCookies["remember"])
        let altered = TestConnection.build(headers: [.cookie: "remember=x\(token.dropFirst())"])
        #expect(altered.signedReqCookie("remember", secret: secret) == nil)
    }

    @Test func test_signedCookie_unsignedValue_isRefused() {
        let conn = TestConnection.build(headers: [.cookie: "remember=user-4242"])
        #expect(conn.signedReqCookie("remember", secret: secret) == nil)
    }

    @Test func test_signedCookie_movedToAnotherCookie_isRefused() throws {
        let conn = try TestConnection.build().putRespCookie(Cookie(name: "theme", value: "user-4242"), sign: secret)
        let token = try #require(next(conn).reqCookies["theme"])
        let moved = TestConnection.build(headers: [.cookie: "remember=\(token)"])
        #expect(moved.signedReqCookie("remember", secret: secret) == nil)
    }

    @Test func test_signedCookie_anotherSecret_isRefused_unlessListedAsPrevious() throws {
        let conn = try TestConnection.build().putRespCookie(Cookie(name: "remember", value: "user-4242"), sign: otherSecret)
        #expect(next(conn).signedReqCookie("remember", secret: secret) == nil)
        #expect(next(conn).signedReqCookie("remember", secret: secret, previousSecrets: [otherSecret]) == "user-4242")
    }

    @Test func test_signedCookie_olderThanItsMaxAge_isRefused() throws {
        let expired = try SignedToken.sign(
            CookieValue(value: "user-4242", expires: Int(Date().timeIntervalSince1970) - 1),
            secret: secret, salt: "remember_cookie")
        let conn = TestConnection.build(headers: [.cookie: "remember=\(expired)"])
        #expect(conn.signedReqCookie("remember", secret: secret) == nil)
    }

    @Test(arguments: [3600, Int.max])
    func test_signedCookie_withinItsMaxAge_isRead(maxAge: Int) throws {
        let cookie = Cookie(name: "remember", value: "user-4242", maxAge: maxAge)
        let conn = try TestConnection.build().putRespCookie(cookie, sign: secret)
        #expect(next(conn).signedReqCookie("remember", secret: secret) == "user-4242")
    }

    // MARK: - Encrypted

    @Test func test_encryptedCookie_readsBackItsValue_andHidesIt() throws {
        let conn = try TestConnection.build().putRespCookie(Cookie(name: "remember", value: "user-4242"), encrypt: secret)
        let token = try #require(next(conn).reqCookies["remember"])
        let readable = token.split(separator: ".").compactMap { Base64URL.decode(String($0)) }
        #expect(!readable.contains { String(decoding: $0, as: UTF8.self).contains("user-4242") })
        #expect(next(conn).encryptedReqCookie("remember", secret: secret) == "user-4242")
    }

    @Test func test_encryptedCookie_anotherSecretOrCookie_isRefused() throws {
        let conn = try TestConnection.build().putRespCookie(Cookie(name: "theme", value: "user-4242"), encrypt: secret)
        let token = try #require(next(conn).reqCookies["theme"])
        #expect(next(conn).encryptedReqCookie("theme", secret: otherSecret) == nil)
        #expect(next(conn).encryptedReqCookie("theme", secret: otherSecret, previousSecrets: [secret]) == "user-4242")
        let moved = TestConnection.build(headers: [.cookie: "remember=\(token)"])
        #expect(moved.encryptedReqCookie("remember", secret: secret) == nil)
    }

    @Test func test_signedAndEncryptedCookies_doNotReadAsEachOther() throws {
        let signed = try TestConnection.build().putRespCookie(Cookie(name: "remember", value: "user-4242"), sign: secret)
        let encrypted = try TestConnection.build().putRespCookie(Cookie(name: "remember", value: "user-4242"), encrypt: secret)
        #expect(next(signed).encryptedReqCookie("remember", secret: secret) == nil)
        #expect(next(encrypted).signedReqCookie("remember", secret: secret) == nil)
    }
}
