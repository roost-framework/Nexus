import Foundation
import HTTPTypes
import Testing

@testable import Nexus

@Suite("CSRFProtection")
struct CSRFProtectionTests {

    let secret = Data("test-secret-key-at-least-32-bytes".utf8)

    private func sessionConfig() -> SessionConfig {
        SessionConfig(secret: secret)
    }

    private func buildConn(
        method: HTTPRequest.Method = .get,
        path: String = "/",
        cookies: String? = nil,
        headers: HTTPFields = [:]
    ) -> Connection {
        var request = HTTPRequest(
            method: method,
            scheme: "https",
            authority: "example.com",
            path: path
        )
        request.headerFields = headers
        if let cookies {
            request.headerFields[.cookie] = cookies
        }
        return Connection(request: request)
    }

    /// Runs the session plug then CSRF plug in sequence.
    private func runPipeline(
        _ conn: Connection,
        csrfConfig: CSRFConfig = CSRFConfig()
    ) async throws -> Connection {
        let session = sessionPlug(sessionConfig())
        let csrf = csrfProtection(csrfConfig)
        let pipe = pipeline([session, csrf])
        return try await pipe(conn)
    }

    /// Creates a connection with a session containing a known CSRF token.
    private func connWithCSRFToken(
        _ token: String,
        method: HTTPRequest.Method = .get,
        path: String = "/"
    ) -> Connection {
        let sessionData: [String: String] = ["_csrf_token": token]
        let signedCookie = try! SessionPayload(data: sessionData).token(secret: secret)

        return buildConn(
            method: method,
            path: path,
            cookies: "_nexus_session=\(signedCookie)"
        )
    }

    // MARK: - Safe Methods

    @Test func test_csrf_GET_passesThrough() async throws {
        let conn = buildConn(method: .get)
        let result = try await runPipeline(conn)

        #expect(result.isHalted == false)
    }

    @Test func test_csrf_HEAD_passesThrough() async throws {
        let conn = buildConn(method: .head)
        let result = try await runPipeline(conn)

        #expect(result.isHalted == false)
    }

    @Test func test_csrf_OPTIONS_passesThrough() async throws {
        let conn = buildConn(method: .options)
        let result = try await runPipeline(conn)

        #expect(result.isHalted == false)
    }

    // MARK: - State-Changing Methods

    @Test func test_csrf_POST_missingToken_returns403() async throws {
        let conn = connWithCSRFToken("known-token")
        // First do a GET to establish session
        let getResult = try await runPipeline(conn)

        // Extract cookie for POST
        let afterSend = getResult.runBeforeSend()
        let setCookies = afterSend.response.headerFields[values: .setCookie]
        let sessionCookie = setCookies.first(where: { $0.hasPrefix("_nexus_session=") })
        let cookieValue = sessionCookie.flatMap { cookie in
            String(cookie.split(separator: ";")[0].split(separator: "=", maxSplits: 1)[1])
        } ?? ""

        // POST without CSRF token
        let postConn = buildConn(
            method: .post,
            cookies: "_nexus_session=\(cookieValue)"
        )
        let postResult = try await runPipeline(postConn)

        #expect(postResult.response.status == .forbidden)
        #expect(postResult.isHalted == true)
    }

    @Test func test_csrf_POST_wrongToken_returns403() async throws {
        let token = "real-token-value"
        let conn = connWithCSRFToken(token)

        // POST with wrong token in form body
        var postConn = conn
        postConn.request.method = .post
        postConn.requestBody = .buffered(Data("_csrf_token=wrong-token".utf8))
        postConn.request.headerFields[.contentType] = "application/x-www-form-urlencoded"

        let result = try await runPipeline(postConn)

        #expect(result.response.status == .forbidden)
        #expect(result.isHalted == true)
    }

    @Test func test_csrf_POST_validTokenInFormParam_passesThrough() async throws {
        let token = "valid-csrf-token"
        let conn = connWithCSRFToken(token)

        // POST with correct token in form body
        var postConn = conn
        postConn.request.method = .post
        postConn.requestBody = .buffered(Data("_csrf_token=valid-csrf-token".utf8))
        postConn.request.headerFields[.contentType] = "application/x-www-form-urlencoded"

        let result = try await runPipeline(postConn)

        #expect(result.isHalted == false)
    }

    @Test func test_csrf_POST_validTokenInHeader_passesThrough() async throws {
        let token = "valid-csrf-token"
        let conn = connWithCSRFToken(token)

        // POST with correct token in header
        var postConn = conn
        postConn.request.method = .post
        postConn.request.headerFields[HTTPField.Name("x-csrf-token")!] = token

        let result = try await runPipeline(postConn)

        #expect(result.isHalted == false)
    }

    @Test func test_csrf_PUT_validTokenInHeader_passesThrough() async throws {
        let token = "valid-csrf-token"
        let conn = connWithCSRFToken(token)

        var putConn = conn
        putConn.request.method = .put
        putConn.request.headerFields[HTTPField.Name("x-csrf-token")!] = token

        let result = try await runPipeline(putConn)

        #expect(result.isHalted == false)
    }

    @Test func test_csrf_DELETE_validTokenInFormParam_passesThrough() async throws {
        let token = "valid-csrf-token"
        let conn = connWithCSRFToken(token)

        var deleteConn = conn
        deleteConn.request.method = .delete
        deleteConn.requestBody = .buffered(Data("_csrf_token=valid-csrf-token".utf8))
        deleteConn.request.headerFields[.contentType] = "application/x-www-form-urlencoded"

        let result = try await runPipeline(deleteConn)

        #expect(result.isHalted == false)
    }

    // MARK: - Multipart Forms

    /// A POST of a multipart form, with a file, from a session whose token is `stored`.
    private func multipartPost(
        stored: String,
        fields: [(name: String, value: String)]
    ) -> Connection {
        let form = multipartForm(fields, files: [("avatar", "avatar.png", Data([0x89, 0x50, 0x4E, 0x47]))])
        var conn = connWithCSRFToken(stored, method: .post)
        conn.request.headerFields[.contentType] = form.contentType
        conn.requestBody = .buffered(form.body)
        return conn
    }

    @Test func test_csrf_POST_validTokenInMultipartForm_passesThrough() async throws {
        let conn = multipartPost(stored: "valid-csrf-token", fields: [("_csrf_token", "valid-csrf-token")])
        let result = try await runPipeline(conn)

        #expect(result.isHalted == false)
    }

    @Test func test_csrf_POST_maskedTokenInMultipartForm_passesThrough() async throws {
        let afterSession = try await sessionPlug(sessionConfig())(buildConn())
        let (masked, updated) = csrfToken(conn: afterSession)
        let stored = try #require(updated.getSession("_csrf_token"))

        let conn = multipartPost(stored: stored, fields: [("name", "Ada"), ("_csrf_token", masked)])
        let result = try await runPipeline(conn)

        #expect(result.isHalted == false)
    }

    @Test func test_csrf_POST_wrongTokenInMultipartForm_returns403() async throws {
        let conn = multipartPost(stored: "valid-csrf-token", fields: [("_csrf_token", "wrong-token")])
        let result = try await runPipeline(conn)

        #expect(result.response.status == .forbidden)
        #expect(result.isHalted == true)
    }

    @Test func test_csrf_POST_multipartFormWithoutToken_returns403() async throws {
        let conn = multipartPost(stored: "valid-csrf-token", fields: [("name", "Ada")])
        let result = try await runPipeline(conn)

        #expect(result.response.status == .forbidden)
        #expect(result.isHalted == true)
    }

    @Test func test_csrf_POST_validTokenInMultipartFormAfterBodyParser_passesThrough() async throws {
        let conn = multipartPost(stored: "valid-csrf-token", fields: [("_csrf_token", "valid-csrf-token")])
        let app = pipeline([sessionPlug(sessionConfig()), bodyParser(), csrfProtection()])
        let result = try await app(conn)

        #expect(result.isHalted == false)
        #expect(result.uploadedFile("avatar")?.filename == "avatar.png")
    }

    // MARK: - Token Generation

    @Test func test_csrf_GET_generatesTokenIfMissing() async throws {
        let conn = buildConn(method: .get)
        let result = try await runPipeline(conn)

        let token = result.getSession("_csrf_token")
        #expect(token != nil)
        #expect(token?.isEmpty == false)
    }

    @Test func test_csrfToken_isMaskedAndAccepted() async throws {
        let afterSession = try await sessionPlug(sessionConfig())(buildConn())

        let (masked1, updated) = csrfToken(conn: afterSession)
        let (masked2, _) = csrfToken(conn: updated)
        let stored = try #require(updated.getSession("_csrf_token"))

        // A fresh mask on every call keeps the session token out of reach of BREACH.
        #expect(masked1 != masked2)
        #expect(masked1 != stored)

        for masked in [masked1, masked2] {
            var post = connWithCSRFToken(stored, method: .post)
            post.request.headerFields[HTTPField.Name("x-csrf-token")!] = masked
            let result = try await runPipeline(post)

            #expect(result.isHalted == false)
        }
    }

    @Test func test_csrf_POST_maskedTokenOfAnotherSession_returns403() async throws {
        let afterSession = try await sessionPlug(sessionConfig())(buildConn())
        let (masked, updated) = csrfToken(conn: afterSession)
        let stored = try #require(updated.getSession("_csrf_token"))

        var post = connWithCSRFToken(String(repeating: "x", count: stored.count), method: .post)
        post.request.headerFields[HTTPField.Name("x-csrf-token")!] = masked
        let result = try await runPipeline(post)

        #expect(result.response.status == .forbidden)
        #expect(result.isHalted == true)
    }

    @Test func test_csrf_POST_noSession_returns403() async throws {
        // POST with no session at all
        let conn = buildConn(method: .post)
        let result = try await runPipeline(conn)

        #expect(result.response.status == .forbidden)
        #expect(result.isHalted == true)
    }

    // MARK: - Plug.CSRFProtection options

    private func connWithSession(_ data: [String: String], method: HTTPRequest.Method) -> Connection {
        let cookie = try! SessionPayload(data: data).token(secret: secret)
        return buildConn(method: method, cookies: "_nexus_session=\(cookie)")
    }

    @Test func test_csrf_clearSession_invalidToken_emptiesTheSessionForThisRequest() async throws {
        let conn = connWithSession(["_csrf_token": "stored", "user_id": "42"], method: .post)

        let result = try await runPipeline(conn, csrfConfig: CSRFConfig(onInvalidToken: .clearSession))

        #expect(result.isHalted == false)
        #expect(result.response.status == .ok)
        #expect(result.getSession("user_id") == nil)

        // Nothing the request does to the session is kept.
        let sent = result.putSession(key: "user_id", value: "attacker").runBeforeSend()
        #expect(sent.response.headerFields[.setCookie] == nil)
    }

    @Test("A forged request cannot sign the victim in or out by renewing or dropping the session", arguments: [
        "renew", "configure renew", "drop", "clear",
    ])
    func test_csrf_clearSession_invalidToken_sessionCannotBeWrittenAtAll(_ how: String) async throws {
        let conn = connWithSession(["_csrf_token": "stored", "user_id": "42"], method: .post)
        let result = try await runPipeline(conn, csrfConfig: CSRFConfig(onInvalidToken: .clearSession))

        // A login handler run by a forged form: the attacker's account, then a fresh session.
        let signedIn = result.putSession(key: "user_id", value: "attacker").deleteCSRFToken()
        let handled: Connection
        switch how {
        case "renew": handled = signedIn.renewSession()
        case "configure renew": handled = signedIn.configureSession(renew: true)
        case "drop": handled = signedIn.configureSession(drop: true)
        default: handled = signedIn.clearSession()
        }

        #expect(handled.runBeforeSend().response.headerFields[.setCookie] == nil)
    }

    @Test func test_csrf_clearSession_invalidToken_storedSessionIsNotWritten() async throws {
        let config = SessionConfig(secret: secret, store: MemorySessionStore())
        let session = try await sessionPlug(config)(buildConn())
        let withToken = csrfToken(conn: session).1
        let cookie = try #require(try await withToken.putSession(key: "user_id", value: "42").runAllBeforeSend()
            .response.headerFields[.setCookie]).prefix { $0 != ";" }

        let forged = try await csrfProtection(CSRFConfig(onInvalidToken: .clearSession))(
            try await sessionPlug(config)(buildConn(method: .post, cookies: String(cookie))))
        let sent = try await forged.putSession(key: "user_id", value: "attacker").renewSession().runAllBeforeSend()

        #expect(sent.response.headerFields[.setCookie] == nil)
        // The victim's session is untouched.
        #expect(try await sessionPlug(config)(buildConn(cookies: String(cookie))).getSession("user_id") == "42")
    }

    @Test func test_csrf_clearSession_missingStoredToken_emptiesTheSession() async throws {
        let conn = connWithSession(["user_id": "42"], method: .post)

        let result = try await runPipeline(conn, csrfConfig: CSRFConfig(onInvalidToken: .clearSession))

        #expect(result.isHalted == false)
        #expect(result.getSession("user_id") == nil)
    }

    @Test func test_csrf_clearSession_validToken_keepsTheSession() async throws {
        var conn = connWithSession(["_csrf_token": "stored", "user_id": "42"], method: .post)
        conn.request.headerFields[HTTPField.Name("x-csrf-token")!] = "stored"

        let result = try await runPipeline(conn, csrfConfig: CSRFConfig(onInvalidToken: .clearSession))

        #expect(result.getSession("user_id") == "42")
    }

    // MARK: - Tokens for another host (get_csrf_token_for, allow_hosts)

    /// Hands out a token for `url`, then submits it in a POST to `host`.
    private func submitToken(for url: String, to host: String, allowHosts: [String] = []) async throws -> Connection {
        let session = try await sessionPlug(sessionConfig())(buildConn())
        let (token, withToken) = csrfToken(for: url, conn: session)
        let setCookie = try #require(withToken.runBeforeSend().response.headerFields[.setCookie])
        var request = HTTPRequest(method: .post, scheme: "https", authority: host, path: "/")
        request.headerFields[.cookie] = String(setCookie.prefix { $0 != ";" })
        request.headerFields[HTTPField.Name("x-csrf-token")!] = token
        return try await runPipeline(Connection(request: request), csrfConfig: CSRFConfig(allowHosts: allowHosts))
    }

    @Test(arguments: [
        ("/path", "example.com"), ("/path", "elsewhere.example"),
        ("https://example.com/form", "example.com"), ("//EXAMPLE.com:8443/form", "example.com"),
    ])
    func test_csrfTokenFor_isValidOnItsHost(url: String, host: String) async throws {
        #expect(try await submitToken(for: url, to: host).isHalted == false)
    }

    @Test func test_csrfTokenFor_anotherHost_isRefused() async throws {
        let result = try await submitToken(for: "https://other.example/form", to: "example.com")

        #expect(result.response.status == .forbidden)
    }

    @Test(arguments: [
        ("https://api.example.org/x", [".example.org"], true),
        ("https://example.org/x", [".example.org"], false),
        ("https://evilexample.org/x", [".example.org"], false),
        ("https://partner.example/x", ["partner.example"], true),
        ("https://partner.example/x", ["other.example"], false),
    ])
    func test_csrfTokenFor_allowHosts(url: String, allowHosts: [String], accepted: Bool) async throws {
        let result = try await submitToken(for: url, to: "example.com", allowHosts: allowHosts)

        #expect(result.isHalted == !accepted)
    }

    @Test func test_csrfTokenFor_fromAnotherSession_isRefused() async throws {
        let other = try await sessionPlug(sessionConfig())(buildConn())
        let (token, _) = csrfToken(for: "https://example.com/form", conn: other)
        var conn = connWithCSRFToken("stored", method: .post)
        conn.request.headerFields[HTTPField.Name("x-csrf-token")!] = token

        #expect(try await runPipeline(conn).response.status == .forbidden)
    }

    @Test func test_deleteCSRFToken_forgetsTheTokenSoTheNextOneIsNew() async throws {
        let conn = try await runPipeline(connWithSession(["_csrf_token": "stored", "user_id": "42"], method: .get))

        let deleted = conn.deleteCSRFToken()
        #expect(deleted.getSession("_csrf_token") == nil)
        #expect(deleted.getSession("user_id") == "42")

        let (_, renewed) = csrfToken(conn: deleted)
        let fresh = try #require(renewed.getSession("_csrf_token"))
        #expect(fresh != "stored")
    }
}
