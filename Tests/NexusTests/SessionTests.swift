import Foundation
import HTTPTypes
import Testing

@testable import Nexus

@Suite("Session")
struct SessionTests {

    let secret = Data("test-secret-key-at-least-32-bytes".utf8)

    private func config(
        cookieName: String = "_nexus_session"
    ) -> SessionConfig {
        SessionConfig(secret: secret, cookieName: cookieName)
    }

    private func buildConn(
        method: HTTPRequest.Method = .get,
        path: String = "/",
        cookies: String? = nil
    ) -> Connection {
        var request = HTTPRequest(
            method: method,
            scheme: "https",
            authority: "example.com",
            path: path
        )
        if let cookies {
            request.headerFields[.cookie] = cookies
        }
        return Connection(request: request)
    }

    /// Creates a signed session cookie value in the wire format, written `age` seconds ago.
    private func signedSession(_ data: [String: String], age: Int = 0) -> String {
        let payload: [String: Any] = ["data": data, "issuedAt": Int(Date().timeIntervalSince1970) - age]
        let jsonData = try! JSONSerialization.data(withJSONObject: payload)
        return MessageSigning.sign(payload: jsonData, secret: secret)
    }

    // MARK: - Server-side Expiry

    @Test("A cookie older than maxAge is ignored, a younger one is read", arguments: [(30, true), (120, false)])
    func test_sessionPlug_enforcesMaxAge(_ age: Int, _ accepted: Bool) async throws {
        let token = signedSession(["user_id": "42"], age: age)
        let plug = sessionPlug(SessionConfig(secret: secret, maxAge: 60))
        let result = try await plug(buildConn(cookies: "_nexus_session=\(token)"))
        #expect(result.getSession("user_id") == (accepted ? "42" : nil))
    }

    @Test("Without maxAge a cookie does not expire on the server")
    func test_sessionPlug_noMaxAge_acceptsOldCookie() async throws {
        let token = signedSession(["user_id": "42"], age: 365 * 86_400)
        let plug = sessionPlug(SessionConfig(secret: secret, maxAge: nil))
        let result = try await plug(buildConn(cookies: "_nexus_session=\(token)"))
        #expect(result.getSession("user_id") == "42")
    }

    @Test("A cookie without a signed timestamp is rejected")
    func test_sessionPlug_payloadWithoutTimestamp_isRejected() async throws {
        let legacy = MessageSigning.sign(payload: try JSONEncoder().encode(["user_id": "42"]), secret: secret)
        let plug = sessionPlug(config())
        let result = try await plug(buildConn(cookies: "_nexus_session=\(legacy)"))
        #expect(result.getSession("user_id") == nil)
    }

    @Test("A cookie written by the plug is read back on the next request")
    func test_sessionPlug_writtenCookie_isReadBack() async throws {
        let plug = sessionPlug(config())
        let written = try await plug(buildConn()).putSession(key: "user_id", value: "42").runBeforeSend()
        let setCookie = try #require(written.response.headerFields[.setCookie])
        let pair = String(setCookie.prefix { $0 != ";" })

        let result = try await plug(buildConn(cookies: pair))
        #expect(result.getSession("user_id") == "42")
    }

    // MARK: - Encrypted Cookie

    @Test("An encrypted session cookie hides its contents and is read back")
    func test_sessionPlug_encrypt_hidesTheSessionAndRoundTrips() async throws {
        let plug = sessionPlug(SessionConfig(secret: secret, encrypt: true))
        let written = try await plug(buildConn()).putSession(key: "user_id", value: "hidden-42").runBeforeSend()
        let setCookie = try #require(written.response.headerFields[.setCookie])
        let pair = String(setCookie.prefix { $0 != ";" })
        let token = String(pair.dropFirst("_nexus_session=".count))

        let readable = token.split(separator: ".").contains { segment in
            Base64URL.decode(String(segment)).map { String(decoding: $0, as: UTF8.self).contains("hidden-42") } ?? false
        }
        #expect(!readable)

        let result = try await plug(buildConn(cookies: pair))
        #expect(result.getSession("user_id") == "hidden-42")
    }

    @Test("A signed cookie is not read by an encrypting session, nor the reverse")
    func test_sessionPlug_encrypt_rejectsTheOtherFormat() async throws {
        let signing = sessionPlug(config())
        let encrypting = sessionPlug(SessionConfig(secret: secret, encrypt: true))
        let encrypted = try SessionPayload(data: ["user_id": "42"]).token(secret: secret, encrypt: true)

        let fromSigned = try await encrypting(buildConn(cookies: "_nexus_session=\(signedSession(["user_id": "42"]))"))
        let fromEncrypted = try await signing(buildConn(cookies: "_nexus_session=\(encrypted)"))

        #expect(fromSigned.getSession("user_id") == nil)
        #expect(fromEncrypted.getSession("user_id") == nil)
    }

    @Test("An encrypted cookie older than maxAge is ignored")
    func test_sessionPlug_encrypt_enforcesMaxAge() async throws {
        let plug = sessionPlug(SessionConfig(secret: secret, maxAge: 60, encrypt: true))
        let old = try SessionPayload(data: ["user_id": "42"], issuedAt: Date(timeIntervalSinceNow: -120))
            .token(secret: secret, encrypt: true)

        let result = try await plug(buildConn(cookies: "_nexus_session=\(old)"))

        #expect(result.getSession("user_id") == nil)
    }

    // MARK: - Secret Rotation

    private func cookiePair(_ conn: Connection) throws -> String {
        let setCookie = try #require(conn.response.headerFields[.setCookie])
        return String(setCookie.prefix { $0 != ";" })
    }

    @Test("A cookie made with a previous secret is read, and written back with the current one", arguments: [false, true])
    func test_sessionPlug_previousSecret_isReadAndReplacedOnWrite(encrypt: Bool) async throws {
        let old = Data("old-secret-key-at-least-32-bytes!".utf8)
        let oldCookie = try SessionPayload(data: ["user_id": "42"]).token(secret: old, encrypt: encrypt)
        let rotating = sessionPlug(SessionConfig(secret: secret, encrypt: encrypt, previousSecrets: [old]))
        let currentOnly = sessionPlug(SessionConfig(secret: secret, encrypt: encrypt))

        let read = try await rotating(buildConn(cookies: "_nexus_session=\(oldCookie)"))
        #expect(read.getSession("user_id") == "42")
        #expect(try await currentOnly(buildConn(cookies: "_nexus_session=\(oldCookie)")).getSession("user_id") == nil)

        let rewritten = try cookiePair(read.putSession(key: "seen", value: "1").runBeforeSend())
        #expect(try await currentOnly(buildConn(cookies: rewritten)).getSession("user_id") == "42")
    }

    @Test("A cookie made with a secret that is neither current nor previous is ignored")
    func test_sessionPlug_unknownSecret_isIgnored() async throws {
        let old = Data("old-secret-key-at-least-32-bytes!".utf8)
        let stranger = Data("a-secret-nobody-here-ever-used!!!".utf8)
        let cookie = try SessionPayload(data: ["user_id": "42"]).token(secret: stranger)
        let plug = sessionPlug(SessionConfig(secret: secret, previousSecrets: [old]))

        #expect(try await plug(buildConn(cookies: "_nexus_session=\(cookie)")).getSession("user_id") == nil)
    }

    // MARK: - Session Plug Read Phase

    @Test func test_sessionPlug_noExistingCookie_createsEmptySession() async throws {
        let plug = sessionPlug(config())
        let conn = buildConn()
        let result = try await plug(conn)

        let session = result.assigns[Connection.sessionKey] as? [String: String]
        #expect(session == [:])
    }

    @Test func test_sessionPlug_validCookie_restoresSession() async throws {
        let token = signedSession(["user_id": "42"])
        let plug = sessionPlug(config())
        let conn = buildConn(cookies: "_nexus_session=\(token)")
        let result = try await plug(conn)

        #expect(result.getSession("user_id") == "42")
    }

    @Test func test_sessionPlug_invalidSignature_createsEmptySession() async throws {
        let plug = sessionPlug(config())
        let conn = buildConn(cookies: "_nexus_session=tampered.garbage")
        let result = try await plug(conn)

        let session = result.assigns[Connection.sessionKey] as? [String: String]
        #expect(session == [:])
    }

    @Test func test_sessionPlug_tamperedCookie_createsEmptySession() async throws {
        let token = signedSession(["user_id": "42"])
        let parts = token.split(separator: ".", maxSplits: 1)
        let tampered = "dGFtcGVyZWQ.\(parts[1])"

        let plug = sessionPlug(config())
        let conn = buildConn(cookies: "_nexus_session=\(tampered)")
        let result = try await plug(conn)

        let session = result.assigns[Connection.sessionKey] as? [String: String]
        #expect(session == [:])
    }

    // MARK: - Session Helpers

    @Test func test_putSession_writesValue() async throws {
        let plug = sessionPlug(config())
        let conn = buildConn()
        let result = try await plug(conn)

        let updated = result.putSession(key: "role", value: "admin")
        #expect(updated.getSession("role") == "admin")
    }

    @Test func test_getSession_missingKey_returnsNil() async throws {
        let plug = sessionPlug(config())
        let conn = buildConn()
        let result = try await plug(conn)

        #expect(result.getSession("nonexistent") == nil)
    }

    @Test func test_deleteSession_removesSingleKey() async throws {
        let plug = sessionPlug(config())
        let conn = buildConn()
        var result = try await plug(conn)

        result = result
            .putSession(key: "a", value: "1")
            .putSession(key: "b", value: "2")
            .deleteSession("a")

        #expect(result.getSession("a") == nil)
        #expect(result.getSession("b") == "2")
    }

    @Test func test_clearSession_removesAllData() async throws {
        let plug = sessionPlug(config())
        let conn = buildConn()
        var result = try await plug(conn)

        result = result
            .putSession(key: "a", value: "1")
            .putSession(key: "b", value: "2")
            .clearSession()

        #expect(result.getSession("a") == nil)
        #expect(result.getSession("b") == nil)
    }

    @Test func test_clearSession_marksForDeletion() async throws {
        let plug = sessionPlug(config())
        let conn = buildConn()
        var result = try await plug(conn)

        result = result.clearSession()
        let shouldDrop = result.assigns[Connection.sessionDropKey] as? Bool
        #expect(shouldDrop == true)
    }

    // MARK: - BeforeSend Cookie Writing

    @Test func test_sessionPlug_beforeSend_setsCookieWhenTouched() async throws {
        let plug = sessionPlug(config())
        let conn = buildConn()
        var result = try await plug(conn)

        result = result.putSession(key: "user_id", value: "42")
        result = result.runBeforeSend()

        // Check that a Set-Cookie header was written
        let setCookies = result.response.headerFields[values: .setCookie]
        #expect(setCookies.contains(where: { $0.hasPrefix("_nexus_session=") }))
    }

    @Test func test_sessionPlug_beforeSend_untouchedSession_noCookieWritten() async throws {
        let plug = sessionPlug(config())
        let conn = buildConn()
        let result = try await plug(conn)

        let afterSend = result.runBeforeSend()
        let setCookies = afterSend.response.headerFields[values: .setCookie]
        #expect(!setCookies.contains(where: { $0.hasPrefix("_nexus_session=") }))
    }

    @Test func test_sessionPlug_beforeSend_clearSessionDeletesCookie() async throws {
        let token = signedSession(["user_id": "42"])
        let plug = sessionPlug(config())
        let conn = buildConn(cookies: "_nexus_session=\(token)")
        var result = try await plug(conn)

        result = result.clearSession()
        result = result.runBeforeSend()

        let setCookies = result.response.headerFields[values: .setCookie]
        #expect(setCookies.contains(where: { $0.contains("Max-Age=0") }))
    }

    @Test func test_sessionPlug_cookieAttributes_matchConfig() async throws {
        let cfg = SessionConfig(
            secret: secret,
            cookieName: "_my_app",
            path: "/app",
            domain: "example.com",
            maxAge: 3600,
            secure: true,
            httpOnly: true,
            sameSite: .strict
        )
        let plug = sessionPlug(cfg)
        let conn = buildConn()
        var result = try await plug(conn)

        result = result.putSession(key: "x", value: "y")
        result = result.runBeforeSend()

        let setCookies = result.response.headerFields[values: .setCookie]
        let sessionCookie = setCookies.first(where: { $0.hasPrefix("_my_app=") })
        #expect(sessionCookie != nil)
        #expect(sessionCookie?.contains("Path=/app") == true)
        #expect(sessionCookie?.contains("Domain=example.com") == true)
        #expect(sessionCookie?.contains("Max-Age=3600") == true)
        #expect(sessionCookie?.contains("Secure") == true)
        #expect(sessionCookie?.contains("HttpOnly") == true)
        #expect(sessionCookie?.contains("SameSite=Strict") == true)
    }

    @Test func test_sessionPlug_roundtrip_preservesData() async throws {
        let plug = sessionPlug(config())

        // First request: write session
        let conn1 = buildConn()
        var result1 = try await plug(conn1)
        result1 = result1.putSession(key: "user_id", value: "42")
        result1 = result1.runBeforeSend()

        // Extract the cookie value
        let setCookies = result1.response.headerFields[values: .setCookie]
        let sessionCookie = setCookies.first(where: { $0.hasPrefix("_nexus_session=") })
        let cookieValue = sessionCookie?
            .split(separator: ";")[0]
            .split(separator: "=", maxSplits: 1)[1]
        let tokenStr = String(cookieValue ?? "")

        // Second request: read session back
        let conn2 = buildConn(cookies: "_nexus_session=\(tokenStr)")
        let result2 = try await plug(conn2)

        #expect(result2.getSession("user_id") == "42")
    }
}
