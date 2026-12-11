import Foundation
import HTTPTypes
import Testing

@testable import Nexus

/// Counts what reaches the store it wraps.
private actor RecordingStore: SessionStore {
    let base = MemorySessionStore()
    private(set) var saves = 0
    private(set) var deletes = 0
    private(set) var loads: [String] = []

    func load(id: String) async throws -> [String: String]? {
        loads.append(id)
        return await base.load(id: id)
    }
    func save(id: String, data: [String: String], maxAge: Int?) async throws {
        saves += 1
        await base.save(id: id, data: data, maxAge: maxAge)
    }
    func delete(id: String) async throws {
        deletes += 1
        await base.delete(id: id)
    }
}

private struct BrokenStore: SessionStore {
    struct Down: Error {}
    func load(id: String) async throws -> [String: String]? { throw Down() }
    func save(id: String, data: [String: String], maxAge: Int?) async throws { throw Down() }
    func delete(id: String) async throws { throw Down() }
}

@Suite("Session store")
struct SessionStoreTests {

    let secret = Data(repeating: 7, count: 32)

    private func request(cookie: String? = nil) -> Connection {
        var request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/")
        if let cookie { request.headerFields[.cookie] = cookie }
        return Connection(request: request)
    }

    private func cookiePair(_ conn: Connection) throws -> String {
        let setCookie = try #require(conn.response.headerFields[.setCookie])
        return String(setCookie.prefix { $0 != ";" })
    }

    /// Signs in on a fresh request and returns the session cookie handed out.
    private func signIn(_ plug: Plug) async throws -> String {
        let written = try await plug(request()).putSession(key: "user_id", value: "42").runAllBeforeSend()
        return try cookiePair(written)
    }

    @Test func test_store_session_isKeptInTheStoreAndFoundAgainByItsCookie() async throws {
        let store = MemorySessionStore()
        let plug = sessionPlug(SessionConfig(secret: secret, store: store))

        let cookie = try await signIn(plug)

        #expect(try await plug(request(cookie: cookie)).getSession("user_id") == "42")
        // The cookie holds only the session's id: another store knows nothing of it.
        let elsewhere = sessionPlug(SessionConfig(secret: secret, store: MemorySessionStore()))
        #expect(try await elsewhere(request(cookie: cookie)).getSession() == [:])
    }

    @Test(arguments: ["_nexus_session=forged", "_nexus_session=", "other=1"])
    func test_store_cookieWithoutAValidId_givesAnEmptySession(cookie: String) async throws {
        let plug = sessionPlug(SessionConfig(secret: secret, store: MemorySessionStore()))

        let result = try await plug(request(cookie: cookie))

        #expect(result.isSessionFetched)
        #expect(result.getSession() == [:])
    }

    @Test func test_store_sessionDeletedDuringARequest_isNotWrittenBackByIt() async throws {
        let store = MemorySessionStore()
        let plug = sessionPlug(SessionConfig(secret: secret, store: store))
        let cookie = try await signIn(plug)

        // A slow request with a stolen cookie, then a sign-out that ends first.
        let slow = try await plug(request(cookie: cookie))
        _ = try await plug(request(cookie: cookie)).clearSession().runAllBeforeSend()
        let sent = try await slow.putSession(key: "user_id", value: "42").runAllBeforeSend()

        #expect(sent.response.headerFields[.setCookie] == nil)
        #expect(try await plug(request(cookie: cookie)).getSession() == [:])
    }

    @Test func test_store_tokenSignedForAnotherPurpose_neverReachesTheStore() async throws {
        let store = RecordingStore()
        let plug = sessionPlug(SessionConfig(secret: secret, store: store))
        let tokens = [
            try SessionPayload(data: ["name": "x' OR '1'='1"]).token(secret: secret),
            MessageSigning.sign(payload: Data("x' OR '1'='1".utf8), secret: secret),
            MessageSigning.sign(payload: Data(String(repeating: "a", count: 44).utf8), secret: secret),
        ]

        for token in tokens {
            #expect(try await plug(request(cookie: "_nexus_session=\(token)")).getSession() == [:])
        }
        #expect(await store.loads.isEmpty)
    }

    @Test func test_store_idSignedWithAnotherSecret_isIgnored() async throws {
        let store = MemorySessionStore()
        let cookie = try await signIn(sessionPlug(SessionConfig(secret: Data(repeating: 9, count: 32), store: store)))

        let result = try await sessionPlug(SessionConfig(secret: secret, store: store))(request(cookie: cookie))

        #expect(result.getSession() == [:])
    }

    @Test func test_store_idSignedWithAPreviousSecret_isRead() async throws {
        let store = MemorySessionStore()
        let old = Data(repeating: 9, count: 32)
        let cookie = try await signIn(sessionPlug(SessionConfig(secret: old, store: store)))

        let plug = sessionPlug(SessionConfig(secret: secret, previousSecrets: [old], store: store))

        #expect(try await plug(request(cookie: cookie)).getSession("user_id") == "42")
    }

    @Test func test_store_clearSession_revokesTheSessionEverywhere() async throws {
        let store = MemorySessionStore()
        let plug = sessionPlug(SessionConfig(secret: secret, store: store))
        let cookie = try await signIn(plug)

        let signedOut = try await plug(request(cookie: cookie)).clearSession().runAllBeforeSend()

        #expect(signedOut.response.headerFields[.setCookie]?.contains("Max-Age=0") == true)
        // A copy of the cookie taken before signing out no longer opens the session.
        #expect(try await plug(request(cookie: cookie)).getSession() == [:])
    }

    @Test func test_store_renewSession_movesTheSessionToANewId() async throws {
        let store = MemorySessionStore()
        let plug = sessionPlug(SessionConfig(secret: secret, store: store))
        let cookie = try await signIn(plug)

        let renewed = try await plug(request(cookie: cookie)).renewSession().runAllBeforeSend()
        let newCookie = try cookiePair(renewed)

        #expect(newCookie != cookie)
        #expect(try await plug(request(cookie: newCookie)).getSession("user_id") == "42")
        #expect(try await plug(request(cookie: cookie)).getSession() == [:])
    }

    @Test func test_store_untouchedOrIgnoredSession_writesNothing() async throws {
        let store = RecordingStore()
        let plug = sessionPlug(SessionConfig(secret: secret, store: store))

        let untouched = try await plug(request()).runAllBeforeSend()
        let ignored = try await plug(request()).putSession(key: "a", value: "1").configureSession(ignore: true)
            .runAllBeforeSend()

        #expect(untouched.response.headerFields[.setCookie] == nil)
        #expect(ignored.response.headerFields[.setCookie] == nil)
        #expect(await store.saves == 0)
    }

    @Test func test_store_changedSession_isSavedUnderTheSameId() async throws {
        let store = RecordingStore()
        let plug = sessionPlug(SessionConfig(secret: secret, store: store))
        let cookie = try await signIn(plug)

        let updated = try await plug(request(cookie: cookie)).putSession(key: "theme", value: "dark").runAllBeforeSend()

        #expect(try cookiePair(updated) == cookie)
        #expect(try await plug(request(cookie: cookie)).getSession() == ["user_id": "42", "theme": "dark"])
        #expect(await store.saves == 2)
        #expect(await store.deletes == 0)
    }

    @Test func test_store_failure_isThrown() async throws {
        let plug = sessionPlug(SessionConfig(secret: secret, store: BrokenStore()))

        await #expect(throws: BrokenStore.Down.self) {
            _ = try await plug(request(cookie: "_nexus_session=\(MessageSigning.sign(payload: Data(String(repeating: "a", count: 43).utf8), secret: secret))"))
        }
        // Without a cookie there is nothing to load; the write fails instead.
        let fresh = try await plug(request()).putSession(key: "a", value: "1")
        await #expect(throws: BrokenStore.Down.self) { _ = try await fresh.runAllBeforeSend() }
    }

    @Test func test_store_sessionOlderThanMaxAge_isGone() async throws {
        let plug = sessionPlug(SessionConfig(secret: secret, maxAge: 0, store: MemorySessionStore()))
        let cookie = try await signIn(plug)

        #expect(try await plug(request(cookie: cookie)).getSession() == [:])
    }

    @Test func test_store_fetchSession_needsThePlug() {
        let config = SessionConfig(secret: secret, store: MemorySessionStore())

        // Loading from a store is asynchronous: only the plug does it.
        #expect(!request().fetchSession(config).isSessionFetched)
    }
}

@Suite("Asynchronous before-send callbacks")
struct AsyncBeforeSendTests {

    private func mark(_ name: String) -> @Sendable (Connection) -> Connection {
        { conn in
            var copy = conn
            copy.response.headerFields.append(HTTPField(name: HTTPField.Name("x-order")!, value: name))
            return copy
        }
    }

    private func order(_ conn: Connection) -> [String] {
        conn.response.headerFields[values: HTTPField.Name("x-order")!]
    }

    @Test func test_runAllBeforeSend_runsSynchronousThenAsynchronousCallbacks_lastRegisteredFirst() async throws {
        let markAsync: @Sendable (String) -> @Sendable (Connection) async throws -> Connection = { name in
            { conn in
                await Task.yield()
                var copy = conn
                copy.response.headerFields.append(HTTPField(name: HTTPField.Name("x-order")!, value: name))
                return copy
            }
        }
        let conn = Connection(request: HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/"))
            .registerBeforeSend(mark("sync 1"))
            .registerBeforeSend(markAsync("async 1"))
            .registerBeforeSend(mark("sync 2"))
            .registerBeforeSend(markAsync("async 2"))

        let sent = try await conn.runAllBeforeSend()

        #expect(order(sent) == ["sync 2", "sync 1", "async 2", "async 1"])
        // Each callback runs once.
        #expect(order(try await sent.runAllBeforeSend()) == order(sent))
    }

    @Test func test_runBeforeSend_leavesTheAsynchronousCallbacks() async throws {
        let conn = Connection(request: HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/"))
            .registerBeforeSend(mark("sync"))
            .registerBeforeSend { conn async throws in
                var copy = conn
                copy.response.headerFields.append(HTTPField(name: HTTPField.Name("x-order")!, value: "async"))
                return copy
            }

        let synchronous = conn.runBeforeSend()
        #expect(order(synchronous) == ["sync"])
        #expect(order(try await synchronous.runAllBeforeSend()) == ["sync", "async"])
    }
}
