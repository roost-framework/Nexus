import Foundation
import Hummingbird
import HummingbirdTesting
import HTTPTypes
import Logging
import Nexus
import NexusHummingbird
import Testing

@Suite("NexusHummingbirdAdapter")
struct HummingbirdAdapterTests {

    // MARK: - Helpers

    /// Builds an `Application` from a plug and runs the test closure against it
    /// using the `.router` test framework (no live server).
    private func withApp(
        plug: @escaping Plug,
        _ test: @Sendable (any TestClientProtocol) async throws -> Void
    ) async throws {
        let adapter = NexusHummingbirdAdapter(plug: plug)
        let app = Application(responder: adapter)
        try await app.test(.router) { client in
            try await test(client)
        }
    }

    // MARK: - Tests

    @Test func test_adapter_passthrough_returnsOK() async throws {
        let plug: Plug = { conn in conn }

        try await withApp(plug: plug) { client in
            let response = try await client.executeRequest(
                uri: "/",
                method: .get,
                headers: [:],
                body: nil
            )
            #expect(response.status == .ok)
        }
    }

    @Test func test_adapter_customStatus_returnsStatus() async throws {
        let plug: Plug = { conn in
            conn.respond(status: .created)
        }

        try await withApp(plug: plug) { client in
            let response = try await client.executeRequest(
                uri: "/",
                method: .post,
                headers: [:],
                body: nil
            )
            #expect(response.status == .created)
        }
    }

    @Test func test_adapter_responseBody_returnsBufferedBody() async throws {
        let plug: Plug = { conn in
            conn.respond(
                status: .ok,
                body: .string("hello nexus")
            )
        }

        try await withApp(plug: plug) { client in
            let response = try await client.executeRequest(
                uri: "/",
                method: .get,
                headers: [:],
                body: nil
            )
            #expect(response.status == .ok)
            #expect(String(buffer: response.body) == "hello nexus")
        }
    }

    @Test func test_adapter_requestBody_receivedByPlug() async throws {
        actor BodyCapture {
            var captured: Nexus.RequestBody?
            func set(_ body: Nexus.RequestBody) { captured = body }
        }

        let capture = BodyCapture()
        let plug: Plug = { conn in
            await capture.set(conn.requestBody)
            return conn.respond(status: .ok)
        }

        try await withApp(plug: plug) { client in
            let payload = "test payload"
            let payloadData = Data(payload.utf8)
            let response = try await client.executeRequest(
                uri: "/upload",
                method: .post,
                headers: [.contentType: "text/plain"],
                body: .init(bytes: payloadData)
            )
            #expect(response.status == .ok)

            let body = await capture.captured
            guard case .buffered(let data) = body else {
                Issue.record("Expected .buffered body, got \(String(describing: body))")
                return
            }
            #expect(String(data: data, encoding: .utf8) == payload)
        }
    }

    @Test func test_adapter_haltedConnection_returnsHaltedResponse() async throws {
        let plug: Plug = { conn in
            conn.respond(
                status: .forbidden,
                body: .string("access denied")
            )
        }

        try await withApp(plug: plug) { client in
            let response = try await client.executeRequest(
                uri: "/secret",
                method: .get,
                headers: [:],
                body: nil
            )
            #expect(response.status == .forbidden)
            #expect(String(buffer: response.body) == "access denied")
        }
    }

    @Test func test_adapter_plugThrows_returns500() async throws {
        struct InfrastructureError: Error {}

        let plug: Plug = { _ in
            throw InfrastructureError()
        }

        try await withApp(plug: plug) { client in
            let response = try await client.executeRequest(
                uri: "/",
                method: .get,
                headers: [:],
                body: nil
            )
            #expect(response.status == .internalServerError)
        }
    }

    @Test func test_adapter_thrownHTTPError_becomesItsResponse() async throws {
        let plug: Plug = { _ in
            throw NexusHTTPError(.badRequest, message: "Invalid JSON")
        }

        try await withApp(plug: plug) { client in
            let response = try await client.executeRequest(uri: "/", method: .get, headers: [:], body: nil)
            #expect(response.status == .badRequest)
            #expect(String(buffer: response.body) == "Invalid JSON")
        }
    }

    @Test func test_adapter_thrownErrorWithAStatus_becomesThatStatus() async throws {
        struct RecordNotFound: HTTPStatusError {
            var status: HTTPResponse.Status { .notFound }
        }

        try await withApp(plug: { _ in throw RecordNotFound() }) { client in
            let response = try await client.executeRequest(uri: "/", method: .get, headers: [:], body: nil)
            #expect(response.status == .notFound)
            #expect(response.body.readableBytes == 0)
        }
    }

    @Test func test_adapter_thrownHTTPError_keepsEarlierPlugState() async throws {
        let failing: Plug = { _ in throw NexusHTTPError(.notFound, message: "nope") }
        let plug = pipeline([requestId(generator: { "rid-1" }), failing])

        try await withApp(plug: plug) { client in
            let response = try await client.executeRequest(uri: "/", method: .get, headers: [:], body: nil)
            #expect(response.status == .notFound)
            #expect(response.headers[HTTPField.Name("X-Request-Id")!] == "rid-1")
        }
    }

    @Test func test_adapter_plugThrows_logsTheError() async throws {
        struct InfrastructureError: Error {}

        let recorder = LogRecorder()
        let app = Application(
            responder: NexusHummingbirdAdapter(plug: { _ in throw InfrastructureError() }),
            logger: Logger(label: "test") { _ in RecordingLogHandler(recorder: recorder) }
        )
        try await app.test(.router) { client in
            let response = try await client.executeRequest(uri: "/", method: .get, headers: [:], body: nil)
            #expect(response.status == .internalServerError)
        }
        #expect(recorder.errors.contains { $0.contains("InfrastructureError") })
    }

    @Test func test_adapter_responseHeaders_preserved() async throws {
        let plug: Plug = { conn in
            var copy = conn.respond(status: .ok, body: .string("{}"))
            copy.response = HTTPResponse(
                status: .ok,
                headerFields: [
                    .contentType: "application/json",
                    HTTPField.Name("X-Custom")!: "nexus",
                ]
            )
            return copy
        }

        try await withApp(plug: plug) { client in
            let response = try await client.executeRequest(
                uri: "/",
                method: .get,
                headers: [:],
                body: nil
            )
            #expect(response.status == .ok)
            #expect(response.headers[.contentType] == "application/json")
            #expect(response.headers[HTTPField.Name("X-Custom")!] == "nexus")
        }
    }

    @Test func test_adapter_beforeSend_callbacksRunBeforeSerialization() async throws {
        let plug: Plug = { conn in
            conn
                .registerBeforeSend { c in
                    var copy = c
                    copy.response.headerFields[HTTPField.Name("X-Before-Send")!] = "applied"
                    return copy
                }
                .respond(status: .ok, body: .string("hello"))
        }

        try await withApp(plug: plug) { client in
            let response = try await client.executeRequest(
                uri: "/",
                method: .get,
                headers: [:],
                body: nil
            )
            #expect(response.status == .ok)
            #expect(response.headers[HTTPField.Name("X-Before-Send")!] == "applied")
            #expect(String(buffer: response.body) == "hello")
        }
    }

    @Test func test_adapter_sessionStore_savesTheSessionBeforeResponding() async throws {
        let session = sessionPlug(SessionConfig(secret: Data(repeating: 7, count: 32), store: MemorySessionStore()))
        let plug: Plug = { conn in
            let conn = try await session(conn)
            if conn.request.path == "/sign-in" {
                return conn.putSession(key: "user_id", value: "42").respond(status: .ok, body: .string("hello"))
            }
            return conn.respond(status: .ok, body: .string(conn.getSession("user_id") ?? "nobody"))
        }

        try await withApp(plug: plug) { client in
            let signIn = try await client.executeRequest(uri: "/sign-in", method: .get, headers: [:], body: nil)
            let setCookie = try #require(signIn.headers[.setCookie])
            let cookie = String(setCookie.prefix { $0 != ";" })

            let next = try await client.executeRequest(uri: "/", method: .get, headers: [.cookie: cookie], body: nil)
            #expect(String(buffer: next.body) == "42")
        }
    }

    @Test func test_adapter_streamMultipart_writesUploadsToDiskAndDeletesThemAfterwards() async throws {
        actor Paths {
            var seen: [String] = []
            func add(_ path: String?) { if let path { seen.append(path) } }
        }
        let paths = Paths()
        let plug: Plug = { conn in
            let conn = try await bodyParser(BodyParserConfig(maxBodySize: 100_000))(conn)
            let file = try #require(conn.uploadedFile("doc"))
            await paths.add(file.path)
            return conn.respond(status: .ok, body: .string("\(file.filename) \(file.data.count)"))
        }
        // Larger than what the adapter buffers: only streaming gets it through.
        let body = Data("--XyZ\r\nContent-Disposition: form-data; name=\"doc\"; filename=\"big.bin\"\r\n\r\n".utf8)
            + Data(count: 10_000) + Data("\r\n--XyZ--\r\n".utf8)
        let app = Application(
            responder: NexusHummingbirdAdapter(plug: plug, maxRequestBodySize: 1_024, streamMultipartUpTo: 100_000)
        )

        try await app.test(.router) { client in
            let response = try await client.executeRequest(
                uri: "/upload",
                method: .post,
                headers: [.contentType: "multipart/form-data; boundary=XyZ"],
                body: ByteBuffer(bytes: body)
            )
            #expect(response.status == .ok)
            #expect(String(buffer: response.body) == "big.bin 10000")
        }

        let seen = await paths.seen
        #expect(seen.count == 1)
        #expect(seen.allSatisfy { !FileManager.default.fileExists(atPath: $0) })
    }

    @Test func test_adapter_streamMultipart_deletesUploadsWhenTheHandlerThrows() async throws {
        struct Failed: Error {}
        actor Paths {
            var seen: [String] = []
            func add(_ path: String?) { if let path { seen.append(path) } }
        }
        let paths = Paths()
        let plug: Plug = { conn in
            let conn = try await bodyParser()(conn)
            await paths.add(conn.uploadedFile("doc")?.path)
            throw Failed()
        }
        let body = Data("--XyZ\r\nContent-Disposition: form-data; name=\"doc\"; filename=\"a.txt\"\r\n\r\nA\r\n--XyZ--\r\n".utf8)
        let app = Application(responder: NexusHummingbirdAdapter(plug: plug, streamMultipartUpTo: 10_000))

        try await app.test(.router) { client in
            let response = try await client.executeRequest(
                uri: "/upload",
                method: .post,
                headers: [.contentType: "multipart/form-data; boundary=XyZ"],
                body: ByteBuffer(bytes: body)
            )
            #expect(response.status == .internalServerError)
        }

        let seen = await paths.seen
        #expect(seen.count == 1)
        #expect(seen.allSatisfy { !FileManager.default.fileExists(atPath: $0) })
    }

    @Test func test_adapter_streamMultipart_longerThanTheLimit_is413() async throws {
        let plug: Plug = { conn in
            let conn = try await bodyParser()(conn)
            return conn.respond(status: .ok, body: .string("read"))
        }
        let body = Data("--XyZ\r\nContent-Disposition: form-data; name=\"doc\"; filename=\"big.bin\"\r\n\r\n".utf8)
            + Data(count: 50_000) + Data("\r\n--XyZ--\r\n".utf8)
        let app = Application(responder: NexusHummingbirdAdapter(plug: plug, streamMultipartUpTo: 10_000))

        try await app.test(.router) { client in
            let response = try await client.executeRequest(
                uri: "/upload",
                method: .post,
                headers: [.contentType: "multipart/form-data; boundary=XyZ"],
                body: ByteBuffer(bytes: body)
            )
            #expect(response.status == .contentTooLarge)
        }
    }

    @Test func test_adapter_peerData_isTheSocketPeer_evenWhenAProxyRewritesTheRemoteIP() async throws {
        let plug = pipeline([rewriteOn([.forwardedFor]), { conn in
            let peer = conn.peerData.map { "\(["127.0.0.1", "::1"].contains($0.address)) \($0.port > 0)" } ?? "none"
            return conn.respond(status: .ok, body: .string("\(peer) \(conn.remoteIP ?? "none")"))
        }])
        let app = Application(responder: NexusHummingbirdAdapter(plug: plug))

        try await app.test(.live) { client in
            let response = try await client.executeRequest(
                uri: "/", method: .get, headers: [HTTPField.Name("X-Forwarded-For")!: "203.0.113.9"], body: nil)
            #expect(String(buffer: response.body) == "true true 203.0.113.9")
        }
    }

    @Test func test_adapter_failingAsyncBeforeSend_returns500() async throws {
        struct StoreDown: Error {}
        let plug: Plug = { conn in
            conn.registerBeforeSend { _ async throws -> Connection in throw StoreDown() }
                .respond(status: .ok, body: .string("hello"))
        }

        try await withApp(plug: plug) { client in
            let response = try await client.executeRequest(uri: "/", method: .get, headers: [:], body: nil)
            #expect(response.status == .internalServerError)
        }
    }

    @Test func test_adapter_emptyBody_returnsEmptyResponse() async throws {
        let plug: Plug = { conn in
            conn.respond(status: .noContent)
        }

        try await withApp(plug: plug) { client in
            let response = try await client.executeRequest(
                uri: "/",
                method: .delete,
                headers: [:],
                body: nil
            )
            #expect(response.status == .noContent)
            #expect(response.body.readableBytes == 0)
        }
    }

    @Test func test_adapter_staticFiles_rangeAndRevalidation_reachTheClient() async throws {
        let dir = NSTemporaryDirectory() + "nexus-adapter-static-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try Data("0123456789".utf8).write(to: URL(fileURLWithPath: dir + "/digits.txt"))

        try await withApp(plug: staticFiles(StaticFilesConfig(at: "/static", from: dir))) { client in
            let whole = try await client.executeRequest(uri: "/static/digits.txt", method: .get, headers: [:], body: nil)
            #expect(whole.status == .ok)
            #expect(String(buffer: whole.body) == "0123456789")
            let etag = try #require(whole.headers[.eTag])

            let part = try await client.executeRequest(
                uri: "/static/digits.txt", method: .get, headers: [.range: "bytes=2-5"], body: nil)
            #expect(part.status == .partialContent)
            #expect(part.headers[.contentRange] == "bytes 2-5/10")
            #expect(String(buffer: part.body) == "2345")

            let fresh = try await client.executeRequest(
                uri: "/static/digits.txt", method: .get, headers: [.ifNoneMatch: etag], body: nil)
            #expect(fresh.status == .notModified)
            #expect(fresh.body.readableBytes == 0)
        }
    }
}

// MARK: - Log capture

/// Collects error-level log lines. The lock guards `lines`.
private final class LogRecorder: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []

    var errors: [String] { lock.withLock { lines } }

    func record(_ line: String) { lock.withLock { lines.append(line) } }
}

private struct RecordingLogHandler: LogHandler {
    let recorder: LogRecorder
    var metadata: Logger.Metadata = [:]
    var logLevel: Logger.Level = .trace

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
        get { metadata[key] }
        set { metadata[key] = newValue }
    }

    func log(
        level: Logger.Level, message: Logger.Message, metadata: Logger.Metadata?,
        source: String, file: String, function: String, line: UInt
    ) {
        guard level >= .error else { return }
        recorder.record("\(message) \(metadata ?? [:])")
    }
}
