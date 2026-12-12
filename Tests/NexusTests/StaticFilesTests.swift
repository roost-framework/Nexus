import Foundation
import HTTPTypes
import Testing

@testable import Nexus

@Suite("StaticFiles")
struct StaticFilesTests {

    /// Creates a temporary directory with test files and returns the path.
    private func makeTempDir() throws -> String {
        let tmp = NSTemporaryDirectory() + "nexus-static-tests-\(UUID().uuidString)"
        try FileManager.default.createDirectory(
            atPath: tmp,
            withIntermediateDirectories: true
        )
        // Create test files
        try Data("body { color: red; }".utf8).write(
            to: URL(fileURLWithPath: tmp + "/style.css")
        )
        try Data("console.log('hi')".utf8).write(
            to: URL(fileURLWithPath: tmp + "/app.js")
        )
        try Data("<html></html>".utf8).write(
            to: URL(fileURLWithPath: tmp + "/index.html")
        )
        // Create a subdirectory with a file
        let subdir = tmp + "/images"
        try FileManager.default.createDirectory(
            atPath: subdir,
            withIntermediateDirectories: true
        )
        try Data("PNG".utf8).write(
            to: URL(fileURLWithPath: subdir + "/logo.png")
        )
        return tmp
    }

    private func cleanup(_ path: String) {
        try? FileManager.default.removeItem(atPath: path)
    }

    private func buildConn(
        method: HTTPRequest.Method = .get,
        path: String
    ) -> Connection {
        let request = HTTPRequest(
            method: method,
            scheme: "https",
            authority: "example.com",
            path: path
        )
        return Connection(request: request)
    }

    @Test func test_staticFiles_GET_servesExistingFile() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let conn = buildConn(path: "/static/style.css")
        let result = try await plug(conn)

        #expect(result.response.status == .ok)
        #expect(result.isHalted == true)
        #expect(result.response.headerFields[.contentType] == "text/css")
    }

    @Test func test_staticFiles_GET_servesNestedFile() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let conn = buildConn(path: "/static/images/logo.png")
        let result = try await plug(conn)

        #expect(result.response.status == .ok)
        #expect(result.isHalted == true)
        #expect(result.response.headerFields[.contentType] == "image/png")
    }

    @Test func test_staticFiles_GET_nonMatchingPrefix_passesThrough() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let conn = buildConn(path: "/api/users")
        let result = try await plug(conn)

        #expect(result.response.status == .ok)
        #expect(result.isHalted == false)
    }

    @Test func test_staticFiles_GET_pathTraversal_returns403() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let conn = buildConn(path: "/static/../../../etc/passwd")
        let result = try await plug(conn)

        #expect(result.response.status == .forbidden)
        #expect(result.isHalted == true)
    }

    @Test func test_staticFiles_GET_nullByte_doesNotServeFile() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        // Null bytes in paths are either rejected or cause the file to not be found
        let conn = buildConn(path: "/static/style.css\0.html")
        let result = try await plug(conn)

        // The file "style.css\0.html" does not exist, so it should not be served
        #expect(result.response.status != .ok)
    }

    @Test func test_staticFiles_GET_fileNotFound_returns404WithoutHalting() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let conn = buildConn(path: "/static/nonexistent.css")
        let result = try await plug(conn)

        #expect(result.response.status == .notFound)
        #expect(result.isHalted == false)
    }

    @Test func test_staticFiles_POST_passesThrough() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let conn = buildConn(method: .post, path: "/static/style.css")
        let result = try await plug(conn)

        // POST should pass through unchanged
        #expect(result.isHalted == false)
    }

    @Test func test_staticFiles_HEAD_servesHeadersWithEmptyBody() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let conn = buildConn(method: .head, path: "/static/style.css")
        let result = try await plug(conn)

        #expect(result.response.status == .ok)
        #expect(result.isHalted == true)
        #expect(result.response.headerFields[.contentType] == "text/css")
        if case .empty = result.responseBody {
            // Expected — HEAD has no body
        } else {
            Issue.record("HEAD response should have empty body")
        }
    }

    @Test func test_staticFiles_only_allowsListedExtensions() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(
            StaticFilesConfig(at: "/static", from: dir, only: ["css"])
        )

        // .css should be served
        let cssConn = buildConn(path: "/static/style.css")
        let cssResult = try await plug(cssConn)
        #expect(cssResult.response.status == .ok)
        #expect(cssResult.isHalted == true)

        // .js should pass through
        let jsConn = buildConn(path: "/static/app.js")
        let jsResult = try await plug(jsConn)
        #expect(jsResult.isHalted == false)
    }

    @Test func test_staticFiles_except_blocksListedExtensions() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(
            StaticFilesConfig(at: "/static", from: dir, except: ["js"])
        )

        // .css should be served
        let cssConn = buildConn(path: "/static/style.css")
        let cssResult = try await plug(cssConn)
        #expect(cssResult.response.status == .ok)

        // .js should pass through
        let jsConn = buildConn(path: "/static/app.js")
        let jsResult = try await plug(jsConn)
        #expect(jsResult.isHalted == false)
    }

    @Test func test_staticFiles_prefixOnly_passesThrough() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let conn = buildConn(path: "/static")
        let result = try await plug(conn)

        // Requesting the prefix itself with no file should pass through
        #expect(result.isHalted == false)
    }

    @Test func test_staticFiles_GET_hiddenFile_isNotServed() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }
        try Data("SECRET=1".utf8).write(to: URL(fileURLWithPath: dir + "/.env"))
        try FileManager.default.createDirectory(atPath: dir + "/.git", withIntermediateDirectories: true)
        try Data("[core]".utf8).write(to: URL(fileURLWithPath: dir + "/.git/config"))

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        for path in ["/static/.env", "/static/.git/config"] {
            let result = try await plug(buildConn(path: path))

            #expect(result.response.status == .notFound)
            #expect(result.isHalted == false)
        }
    }

    @Test func test_staticFiles_GET_wellKnown_isServed() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }
        try FileManager.default.createDirectory(atPath: dir + "/.well-known", withIntermediateDirectories: true)
        try Data("Contact: x".utf8).write(to: URL(fileURLWithPath: dir + "/.well-known/security.txt"))

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let result = try await plug(buildConn(path: "/static/.well-known/security.txt"))

        #expect(result.response.status == .ok)
        #expect(result.isHalted == true)
    }

    @Test func test_staticFiles_GET_directory_returns404WithoutHalting() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let result = try await plug(buildConn(path: "/static/images"))

        #expect(result.response.status == .notFound)
        #expect(result.isHalted == false)
    }

    // MARK: - Caching, ranges and precompressed files (Plug.Static parity)

    private func buildConn(path: String, headers: HTTPFields) -> Connection {
        var conn = buildConn(path: path)
        conn.request.headerFields = headers
        return conn
    }

    private func sentBody(_ conn: Connection) async throws -> Data {
        guard case .producer(let produce) = conn.responseBody else { return Data() }
        return try await collectProducer(produce).reduce(Data(), +)
    }

    @Test func test_staticFiles_GET_setsETagAndCacheControl() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let result = try await plug(buildConn(path: "/static/style.css"))

        let etag = try #require(result.response.headerFields[.eTag])
        #expect(etag.hasPrefix("\"") && etag.hasSuffix("\"") && etag.count > 2)
        #expect(result.response.headerFields[.cacheControl] == "public")
        #expect(result.response.headerFields[.acceptRanges] == "bytes")
    }

    @Test func test_staticFiles_matchingIfNoneMatch_returns304() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let first = try await plug(buildConn(path: "/static/style.css"))
        let etag = try #require(first.response.headerFields[.eTag])

        let result = try await plug(buildConn(path: "/static/style.css", headers: [.ifNoneMatch: etag]))

        #expect(result.response.status == .notModified)
        #expect(result.isHalted)
        #expect(result.response.headerFields[.eTag] == etag)
        if case .empty = result.responseBody {} else { Issue.record("a 304 carries no body") }
    }

    @Test func test_staticFiles_staleIfNoneMatch_servesTheFile() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let result = try await plug(buildConn(path: "/static/style.css", headers: [.ifNoneMatch: "\"stale\""]))

        #expect(result.response.status == .ok)
        #expect(try await sentBody(result) == Data("body { color: red; }".utf8))
    }

    @Test func test_staticFiles_changedFile_changesTheETag() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let before = try await plug(buildConn(path: "/static/style.css")).response.headerFields[.eTag]
        try Data("body { color: blue; margin: 0; }".utf8).write(to: URL(fileURLWithPath: dir + "/style.css"))
        let after = try await plug(buildConn(path: "/static/style.css")).response.headerFields[.eTag]

        #expect(before != after)
    }

    @Test func test_staticFiles_vsnQuery_setsLongCacheWithoutETag() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let result = try await plug(buildConn(path: "/static/app.js?vsn=d41d8"))

        #expect(result.response.status == .ok)
        #expect(result.response.headerFields[.cacheControl] == "public, max-age=31536000")
        #expect(result.response.headerFields[.eTag] == nil)
    }

    @Test(arguments: [
        ("bytes=5-8", "bytes 5-8/20", "{ co"),
        ("bytes=14-", "bytes 14-19/20", "red; }"),
        ("bytes=-4", "bytes 16-19/20", "d; }"),
        ("bytes=18-400", "bytes 18-19/20", " }"),
    ])
    func test_staticFiles_range_returns206WithTheSlice(range: String, contentRange: String, body: String) async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let result = try await plug(buildConn(path: "/static/style.css", headers: [.range: range]))

        #expect(result.response.status == .partialContent)
        #expect(result.response.headerFields[.contentRange] == contentRange)
        #expect(String(decoding: try await sentBody(result), as: UTF8.self) == body)
    }

    @Test func ifRangeRequiresTheCurrentStrongETag() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }
        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let path = "/static/app.js"
        let old = try await plug(buildConn(path: path))
        let oldTag = try #require(old.response.headerFields[.eTag])
        let content = Data("updated asset".utf8)
        try content.write(to: URL(fileURLWithPath: dir + "/app.js"))
        let current = try await plug(buildConn(path: path))
        let tag = try #require(current.response.headerFields[.eTag])

        for stale in [oldTag, "W/" + tag, "Sat, 12 Dec 2026 10:00:00 GMT"] {
            let response = try await plug(buildConn(path: path, headers: [.range: "bytes=-5", .ifRange: stale]))
            #expect(response.response.status == .ok)
            #expect(response.response.headerFields[.contentRange] == nil)
            #expect(try await sentBody(response) == content)
        }
        let resumed = try await plug(buildConn(path: path, headers: [.range: "bytes=-5", .ifRange: tag]))
        #expect(resumed.response.status == .partialContent)
        #expect(try await sentBody(resumed) == Data("asset".utf8))
    }

    @Test func test_staticFiles_rangePastTheEnd_returns416() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let result = try await plug(buildConn(path: "/static/style.css", headers: [.range: "bytes=50-"]))

        #expect(result.response.status == .rangeNotSatisfiable)
        #expect(result.response.headerFields[.contentRange] == "bytes */20")
        #expect(result.isHalted)
    }

    @Test(arguments: ["bytes=abc", "bytes=9-2", "items=0-4", "bytes=0-1,4-5", "bytes=0-19", "bytes=-0"])
    func test_staticFiles_unusableRange_servesTheWholeFile(range: String) async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let result = try await plug(buildConn(path: "/static/style.css", headers: [.range: range]))

        #expect(result.response.status == .ok)
        #expect(result.response.headerFields[.contentRange] == nil)
        #expect(try await sentBody(result) == Data("body { color: red; }".utf8))
    }

    @Test func test_staticFiles_gzip_servesThePrecompressedFile() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }
        try Data("GZ".utf8).write(to: URL(fileURLWithPath: dir + "/app.js.gz"))

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir, gzip: true))
        let plain = try await plug(buildConn(path: "/static/app.js"))
        let result = try await plug(buildConn(path: "/static/app.js", headers: [.acceptEncoding: "br, gzip"]))

        #expect(result.response.headerFields[.contentEncoding] == "gzip")
        #expect(result.response.headerFields[.vary] == "Accept-Encoding")
        #expect(result.response.headerFields[.contentType] == plain.response.headerFields[.contentType])
        #expect(try await sentBody(result) == Data("GZ".utf8))

        #expect(plain.response.headerFields[.contentEncoding] == nil)
        #expect(plain.response.headerFields[.vary] == "Accept-Encoding")
        #expect(try await sentBody(plain) == Data("console.log('hi')".utf8))
    }

    @Test func test_staticFiles_brotli_isPreferredOverGzip() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }
        try Data("GZ".utf8).write(to: URL(fileURLWithPath: dir + "/app.js.gz"))
        try Data("BR".utf8).write(to: URL(fileURLWithPath: dir + "/app.js.br"))

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir, gzip: true, brotli: true))
        let result = try await plug(buildConn(path: "/static/app.js", headers: [.acceptEncoding: "gzip, br"]))

        #expect(result.response.headerFields[.contentEncoding] == "br")
        #expect(try await sentBody(result) == Data("BR".utf8))
    }

    @Test(arguments: [
        ("gzip;q=0, identity;q=1", nil), ("*;q=1, gzip;q=0, br;q=0", nil),
        ("xgzip, bri", nil), ("br;q=0.5, identity;q=0.8", nil),
        ("BR;q=0.3, gzip;q=0.8", "gzip"), ("*;q=0.5, br;q=0", "gzip"),
    ] as [(String, String?)])
    func precompressedFilesHonorEncodingPreferences(header: String, expected: String?) async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }
        try Data("GZ".utf8).write(to: URL(fileURLWithPath: dir + "/app.js.gz"))
        try Data("BR".utf8).write(to: URL(fileURLWithPath: dir + "/app.js.br"))
        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir, gzip: true, brotli: true))
        let result = try await plug(buildConn(path: "/static/app.js", headers: [.acceptEncoding: header]))
        #expect(result.response.headerFields[.contentEncoding] == expected)
        #expect(try await sentBody(result) == Data((expected == "gzip" ? "GZ" : "console.log('hi')").utf8))
    }

    @Test func test_staticFiles_gzipWithoutCompressedFile_servesThePlainFile() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir, gzip: true))
        let result = try await plug(buildConn(path: "/static/app.js", headers: [.acceptEncoding: "gzip"]))

        #expect(result.response.headerFields[.contentEncoding] == nil)
        #expect(try await sentBody(result) == Data("console.log('hi')".utf8))
    }

    @Test func test_staticFiles_gzipNotConfigured_ignoresCompressedFiles() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }
        try Data("GZ".utf8).write(to: URL(fileURLWithPath: dir + "/app.js.gz"))

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let result = try await plug(buildConn(path: "/static/app.js", headers: [.acceptEncoding: "gzip"]))

        #expect(result.response.headerFields[.contentEncoding] == nil)
        #expect(result.response.headerFields[.vary] == nil)
    }

    @Test func test_staticFiles_rangeRequest_skipsPrecompressedFiles() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }
        try Data("GZ".utf8).write(to: URL(fileURLWithPath: dir + "/app.js.gz"))

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir, gzip: true))
        let result = try await plug(
            buildConn(path: "/static/app.js", headers: [.acceptEncoding: "gzip", .range: "bytes=0-6"])
        )

        #expect(result.response.status == .partialContent)
        #expect(result.response.headerFields[.contentEncoding] == nil)
        #expect(try await sentBody(result) == Data("console".utf8))
    }

    @Test func test_staticFiles_HEAD_keepsCachingHeadersWithoutBody() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))
        let result = try await plug(buildConn(method: .head, path: "/static/style.css"))

        #expect(result.response.headerFields[.eTag] != nil)
        if case .empty = result.responseBody {} else { Issue.record("HEAD carries no body") }
    }

    @Test func test_staticFiles_headers_areSetOnServedFilesOnly() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let config = StaticFilesConfig(at: "/static", from: dir, headers: [.accessControlAllowOrigin: "*"])
        let plug = staticFiles(config)

        let served = try await plug(buildConn(path: "/static/style.css"))
        #expect(served.response.headerFields[.accessControlAllowOrigin] == "*")

        let missing = try await plug(buildConn(path: "/static/missing.css"))
        #expect(missing.response.headerFields[.accessControlAllowOrigin] == nil)
    }

    // MARK: - Path filters

    /// Whether the plug let the connection through without touching it.
    private func untouched(_ conn: Connection) -> Bool {
        guard case .empty = conn.responseBody else { return false }
        return !conn.isHalted && conn.response.status == .ok && conn.response.headerFields.isEmpty
    }

    @Test func test_staticFiles_onlyPaths_servesTheListedFirstSegmentsOnly() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/", from: dir, onlyPaths: ["images", "app.js"]))

        #expect(try await plug(buildConn(path: "/images/logo.png")).response.status == .ok)
        #expect(try await sentBody(try await plug(buildConn(path: "/app.js"))) == Data("console.log('hi')".utf8))
        #expect(untouched(try await plug(buildConn(path: "/style.css"))))
        #expect(untouched(try await plug(buildConn(path: "/users/42"))))
        #expect(untouched(try await plug(buildConn(path: "/app.js.map"))))
    }

    @Test func test_staticFiles_onlyPathPrefixes_servesFirstSegmentsStartingWithThem() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }
        try Data("ICO".utf8).write(to: URL(fileURLWithPath: dir + "/favicon-3f2a1c.ico"))

        let plug = staticFiles(StaticFilesConfig(at: "/", from: dir, onlyPaths: ["images"], onlyPathPrefixes: ["favicon"]))

        #expect(try await sentBody(try await plug(buildConn(path: "/favicon-3f2a1c.ico"))) == Data("ICO".utf8))
        #expect(try await plug(buildConn(path: "/images/logo.png")).response.status == .ok)
        #expect(untouched(try await plug(buildConn(path: "/app.js"))))
    }

    @Test func test_staticFiles_onlyPaths_doesNotLetARequestReachTheFilesystem() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let plug = staticFiles(StaticFilesConfig(at: "/", from: dir, onlyPaths: ["images"]))

        #expect(untouched(try await plug(buildConn(path: "/../etc/passwd"))))
        #expect(untouched(try await plug(buildConn(path: "/missing.css"))))
    }

    // MARK: - Percent-encoded paths

    @Test func test_staticFiles_percentEncodedPath_servesTheDecodedFile() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }
        try Data("SPACE".utf8).write(to: URL(fileURLWithPath: dir + "/hello world.txt"))
        try Data("ACCENT".utf8).write(to: URL(fileURLWithPath: dir + "/café.txt"))

        let plug = staticFiles(StaticFilesConfig(at: "/static", from: dir))

        #expect(try await sentBody(try await plug(buildConn(path: "/static/hello%20world.txt"))) == Data("SPACE".utf8))
        #expect(try await sentBody(try await plug(buildConn(path: "/static/caf%C3%A9.txt"))) == Data("ACCENT".utf8))
    }

    @Test(arguments: ["/static/%2e%2e/secret.txt", "/static/%2E%2E/secret.txt", "/static/images%2F..%2F..%2Fsecret.txt",
                      "/static/images%5Clogo.png", "/static/style.css%00.png"])
    func test_staticFiles_encodedTraversalOrSeparator_isForbidden(path: String) async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let result = try await staticFiles(StaticFilesConfig(at: "/static", from: dir))(buildConn(path: path))

        #expect(result.response.status == .forbidden)
        #expect(result.isHalted)
    }

    @Test func test_staticFiles_malformedPercentEncoding_isABadRequest() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }

        let result = try await staticFiles(StaticFilesConfig(at: "/static", from: dir))(buildConn(path: "/static/a%zz.css"))

        #expect(result.response.status == .badRequest)
        #expect(result.isHalted)
    }

    @Test func test_staticFiles_encodedHiddenFile_isNotServed() async throws {
        let dir = try makeTempDir()
        defer { cleanup(dir) }
        try Data("SECRET=1".utf8).write(to: URL(fileURLWithPath: dir + "/.env"))

        let result = try await staticFiles(StaticFilesConfig(at: "/static", from: dir))(buildConn(path: "/static/%2Eenv"))

        #expect(result.response.status == .notFound)
    }
}
