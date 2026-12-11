import Foundation
import HTTPTypes
import Testing
@testable import Nexus
import NexusTest

@Suite("Plug.Test helpers")
struct PlugTestParityTests {
    let secret = Data(repeating: 7, count: 32)

    // MARK: - initTestSession (init_test_session)

    @Test func test_initTestSession_isReadWithoutASessionPlug() {
        let conn = Connection.make().initTestSession(["user_id": "42"])
        #expect(conn.getSession("user_id") == "42")
    }

    @Test func test_initTestSession_mergesWithAnEarlierOne() {
        let conn = Connection.make().initTestSession(["user_id": "42"]).initTestSession(["role": "admin"])
        #expect(conn.getSession() == ["user_id": "42", "role": "admin"])
    }

    @Test func test_initTestSession_survivesTheSessionPlug_andIsNotWrittenUntouched() async throws {
        let conn = try await sessionPlug(SessionConfig(secret: secret))(Connection.make().initTestSession(["user_id": "42"]))
        #expect(conn.getSession("user_id") == "42")
        #expect(conn.runBeforeSend().response.headerFields[.setCookie] == nil)
    }

    @Test func test_initTestSession_survivesAStoreSessionPlug() async throws {
        let store = MemorySessionStore()
        let config = SessionConfig(secret: secret, store: store)
        let conn = try await sessionPlug(config)(Connection.make().initTestSession(["user_id": "42"]))
        #expect(conn.getSession("user_id") == "42")

        let sent = try await conn.putSession(key: "role", value: "admin").runAllBeforeSend()
        let next = try await sessionPlug(config)(TestConnection.recycle(sent))
        #expect(next.getSession() == ["user_id": "42", "role": "admin"])
    }

    // MARK: - putReqCookie / deleteReqCookie (put_req_cookie / delete_req_cookie)

    @Test func test_putReqCookie_addsToTheCookieHeader() {
        let conn = Connection.make().putReqCookie("theme", "dark").putReqCookie("lang", "fr")
        #expect(conn.reqCookies == ["theme": "dark", "lang": "fr"])
    }

    @Test func test_putReqCookie_replacesACookieOfTheSameName() {
        let conn = Connection.make().putReqCookie("theme", "dark").putReqCookie("theme", "light")
        #expect(conn.reqCookies == ["theme": "light"])
        #expect(conn.request.headerFields[.cookie] == "theme=light")
    }

    @Test func test_deleteReqCookie_removesIt() {
        let conn = Connection.make().putReqCookie("theme", "dark").putReqCookie("lang", "fr").deleteReqCookie("theme")
        #expect(conn.reqCookies == ["lang": "fr"])
        #expect(Connection.make().putReqCookie("theme", "dark").deleteReqCookie("theme").request.headerFields[.cookie] == nil)
    }

    @Test func test_putReqCookie_isReadBySignedReqCookie() throws {
        let token = try #require(
            try Connection.make().putRespCookie(Cookie(name: "remember", value: "42"), sign: secret)
                .response.headerFields[.setCookie]?.split(separator: "=", maxSplits: 1).last)
        let conn = Connection.make().putReqCookie("remember", String(token))
        #expect(conn.signedReqCookie("remember", secret: secret) == "42")
    }

    // MARK: - putPeerData (put_peer_data)

    @Test func test_putPeerData_isThePeer() {
        let peer = PeerData(address: "203.0.113.9", port: 50_000)
        #expect(Connection.make().putPeerData(peer).peerData == peer)
    }

    // MARK: - sentChunks / sentBody (sent_chunks)

    @Test func test_sentChunks_ofEachBody() async throws {
        let stream = AsyncThrowingStream<Data, any Error> { continuation in
            continuation.yield(Data("a".utf8))
            continuation.yield(Data("b".utf8))
            continuation.finish()
        }
        var conn = Connection.make()
        #expect(try await conn.sentChunks() == [])
        conn.responseBody = .buffered(Data("whole".utf8))
        #expect(try await conn.sentChunks() == [Data("whole".utf8)])
        conn.responseBody = .stream(stream)
        #expect(try await conn.sentChunks() == [Data("a".utf8), Data("b".utf8)])
        conn.responseBody = .producer { writer in
            try await writer.write("c")
            try await writer.write("d")
        }
        #expect(try await conn.sentChunks() == [Data("c".utf8), Data("d".utf8)])
    }

    @Test func test_sentBody_joinsTheChunks() async throws {
        let conn = Connection.make().sendChunked { writer in
            try await writer.write("Hello, ")
            try await writer.write("world")
        }
        #expect(String(decoding: try await conn.sentBody(), as: UTF8.self) == "Hello, world")
    }

    @Test func test_sentChunks_seesBeforeChunkCallbacks_afterRunAllBeforeSend() async throws {
        let conn = Connection.make()
            .sendChunked { writer in try await writer.write("x") }
            .registerBeforeChunk { _, chunk in
                if chunk == Data("x".utf8) { throw CancellationError() }
            }
        #expect(try await conn.sentChunks() == [Data("x".utf8)])
        await #expect(throws: CancellationError.self) { try await conn.runAllBeforeSend().sentChunks() }
    }
}
