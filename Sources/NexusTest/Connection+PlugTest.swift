import Foundation
import HTTPTypes
import Nexus

// MARK: - Session, Cookies and Peer

extension Connection {

    /// Returns a copy whose session holds `session`, merged over any session
    /// it already has, as `init_test_session` does in Plug.Test.
    ///
    /// The values are read by `getSession` with or without a session plug,
    /// and a session plug later in the pipeline keeps them in place of the
    /// session its cookie names. They are written to the response only
    /// once the session changes.
    ///
    /// ```swift
    /// let conn = try await app(Connection.make(path: "/account").initTestSession(["user_id": "42"]))
    /// ```
    ///
    /// - Parameter session: The session values.
    /// - Returns: A new connection with the session set.
    public func initTestSession(_ session: [String: String]) -> Connection {
        assign(key: Connection.sessionKey, value: getSession().merging(session) { _, new in new })
    }

    /// Returns a copy whose request carries the cookie `name`, replacing one
    /// of the same name, as `put_req_cookie` does in Plug.Test.
    ///
    /// The value is sent as given: for a signed or encrypted cookie, pass
    /// the value of the `Set-Cookie` header that set it, or use
    /// `TestConnection.recycle`.
    ///
    /// - Parameters:
    ///   - name: The cookie's name.
    ///   - value: Its value.
    /// - Returns: A new connection with the `Cookie` header updated.
    public func putReqCookie(_ name: String, _ value: String) -> Connection {
        changingReqCookies { $0.filter { $0.name != name } + [(name, value)] }
    }

    /// Returns a copy whose request no longer carries the cookie `name`, as
    /// `delete_req_cookie` does in Plug.Test.
    ///
    /// - Parameter name: The cookie's name.
    /// - Returns: A new connection with the `Cookie` header updated, or
    ///   removed once it is empty.
    public func deleteReqCookie(_ name: String) -> Connection {
        changingReqCookies { $0.filter { $0.name != name } }
    }

    /// Returns a copy whose peer is `peer`, as `put_peer_data` does in
    /// Plug.Test: the value of ``Nexus/Connection/peerData``.
    ///
    /// - Parameter peer: The socket's peer.
    /// - Returns: A new connection with the peer set.
    public func putPeerData(_ peer: PeerData) -> Connection {
        putPrivate(Connection.peerDataKey, value: peer)
    }

    private func changingReqCookies(
        _ change: ([(name: String, value: String)]) -> [(name: String, value: String)]
    ) -> Connection {
        let cookies = (request.headerFields[.cookie] ?? "").split(separator: ";").compactMap {
            pair -> (name: String, value: String)? in
            let parts = pair.trimmingCharacters(in: .whitespaces)
                .split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
            guard let name = parts.first, !name.isEmpty else { return nil }
            return (String(name), parts.count > 1 ? String(parts[1]) : "")
        }
        let changed = change(cookies)
        var copy = self
        copy.request.headerFields[.cookie] = changed.isEmpty
            ? nil : changed.map { "\($0.name)=\($0.value)" }.joined(separator: "; ")
        return copy
    }
}

// MARK: - Response Body

extension Connection {

    /// The chunks of the response body, as `sent_chunks` gives them in
    /// Plug.Test: none for `.empty`, the whole body for `.buffered`, and
    /// each chunk a stream or producer writes, in order.
    ///
    /// The body is read as an adapter reads it, and a stream can be read
    /// only once. Before-send and before-chunk callbacks run only when the
    /// adapter calls `runAllBeforeSend()`: call it first to see the body
    /// exactly as it would be sent.
    ///
    /// ```swift
    /// let conn = try await app(Connection.make(path: "/events")).runAllBeforeSend()
    /// #expect(try await conn.sentChunks().count == 3)
    /// ```
    ///
    /// - Returns: The chunks.
    /// - Throws: The error the stream or producer throws.
    public func sentChunks() async throws -> [Data] {
        switch responseBody {
        case .empty:
            return []
        case .buffered(let data):
            return data.isEmpty ? [] : [data]
        case .stream(let stream):
            var chunks: [Data] = []
            for try await chunk in stream { chunks.append(chunk) }
            return chunks
        case .producer(let produce):
            let collector = ChunkCollector()
            var writer: any ResponseBodyWriter = collector
            try await produce(&writer)
            return collector.chunks
        }
    }

    /// The whole response body: the chunks of ``sentChunks()``, joined.
    ///
    /// - Returns: The body.
    /// - Throws: The error the stream or producer throws.
    public func sentBody() async throws -> Data {
        try await sentChunks().reduce(into: Data()) { $0.append($1) }
    }
}

/// Keeps what a producer writes. Used by one producer call, in one task.
private final class ChunkCollector: ResponseBodyWriter {
    var chunks: [Data] = []

    func write(_ data: Data) async throws {
        chunks.append(data)
    }
}
