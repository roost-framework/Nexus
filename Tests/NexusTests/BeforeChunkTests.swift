import Foundation
import HTTPTypes
import Testing

@testable import Nexus

/// Collects what a producer writes.
private struct CollectingWriter: ResponseBodyWriter {
    var chunks: [Data] = []
    mutating func write(_ data: Data) async throws { chunks.append(data) }
}

/// Records what the callbacks see.
private actor Seen {
    var entries: [String] = []
    func add(_ entry: String) { entries.append(entry) }
}

@Suite("Before-chunk callbacks")
struct BeforeChunkTests {

    private func conn(_ body: ResponseBody) -> Connection {
        var conn = Connection(request: HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/"))
        conn.responseBody = body
        return conn
    }

    /// The chunks the adapter would write.
    private func drain(_ body: ResponseBody) async throws -> [String] {
        switch body {
        case .empty: return []
        case .buffered(let data): return [String(decoding: data, as: UTF8.self)]
        case .stream(let stream):
            var chunks: [String] = []
            for try await chunk in stream { chunks.append(String(decoding: chunk, as: UTF8.self)) }
            return chunks
        case .producer(let produce):
            var writer: any ResponseBodyWriter = CollectingWriter()
            try await produce(&writer)
            return (writer as? CollectingWriter)?.chunks.map { String(decoding: $0, as: UTF8.self) } ?? []
        }
    }

    /// A fresh body each time: a stream can be read only once.
    private static func body(_ kind: String) -> ResponseBody {
        kind == "stream"
            ? .stream(AsyncThrowingStream { continuation in
                continuation.yield(Data("a".utf8))
                continuation.yield(Data("b".utf8))
                continuation.finish()
            })
            : .producer { writer in
                try await writer.write("a")
                try await writer.write("b")
            }
    }

    @Test(arguments: ["stream", "producer"])
    func test_beforeChunk_runsBeforeEachChunk_withTheConnectionAsSent(kind: String) async throws {
        let seen = Seen()
        let sent = try await conn(Self.body(kind))
            .registerBeforeChunk { conn, chunk in
                await seen.add("\(conn.response.status.code) \(String(decoding: chunk, as: UTF8.self))")
            }
            .registerBeforeSend { conn in
                var copy = conn
                copy.response.status = .accepted
                return copy
            }
            .runAllBeforeSend()

        #expect(await seen.entries.isEmpty)
        #expect(try await drain(sent.responseBody) == ["a", "b"])
        #expect(await seen.entries == ["202 a", "202 b"])
    }

    @Test func test_beforeChunk_lastRegisteredRunsFirst() async throws {
        let seen = Seen()
        let sent = try await conn(Self.body("producer"))
            .registerBeforeChunk { _, chunk in await seen.add("first " + String(decoding: chunk, as: UTF8.self)) }
            .registerBeforeChunk { _, chunk in await seen.add("second " + String(decoding: chunk, as: UTF8.self)) }
            .runAllBeforeSend()

        _ = try await drain(sent.responseBody)

        #expect(await seen.entries == ["second a", "first a", "second b", "first b"])
    }

    @Test func test_beforeChunk_bufferedBody_isNotChunked() async throws {
        let seen = Seen()
        let sent = try await conn(.buffered(Data("whole".utf8)))
            .registerBeforeChunk { _, _ in await seen.add("chunk") }
            .runAllBeforeSend()

        #expect(try await drain(sent.responseBody) == ["whole"])
        #expect(await seen.entries.isEmpty)
    }

    @Test func test_beforeChunk_throwing_abortsTheBody() async throws {
        struct Stop: Error {}
        let sent = try await conn(Self.body("stream"))
            .registerBeforeChunk { _, chunk in if chunk == Data("b".utf8) { throw Stop() } }
            .runAllBeforeSend()

        await #expect(throws: Stop.self) { _ = try await drain(sent.responseBody) }
    }
}
