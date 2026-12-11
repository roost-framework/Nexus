import Foundation
import HTTPTypes
import Testing

@testable import Nexus

@Suite("Streamed uploads")
struct StreamedUploadTests {

    private struct Part {
        var name: String
        var filename: String?
        var type: String?
        var body: Data
    }

    private func multipart(_ parts: [Part], boundary: String = "XyZ", closed: Bool = true) -> Data {
        var data = Data("preamble to ignore\r\n".utf8)
        for part in parts {
            var disposition = "form-data; name=\"\(part.name)\""
            if let filename = part.filename { disposition += "; filename=\"\(filename)\"" }
            data += Data("--\(boundary)\r\nContent-Disposition: \(disposition)\r\n".utf8)
            if let type = part.type { data += Data("Content-Type: \(type)\r\n".utf8) }
            data += Data("\r\n".utf8) + part.body + Data("\r\n".utf8)
        }
        if closed { data += Data("--\(boundary)--\r\nepilogue to ignore".utf8) }
        return data
    }

    /// The body delivered `chunk` bytes at a time.
    private func stream(_ data: Data, chunk: Int) -> RequestBody {
        .stream(AsyncThrowingStream { continuation in
            var offset = 0
            while offset < data.count {
                continuation.yield(data.subdata(in: offset..<min(offset + chunk, data.count)))
                offset += chunk
            }
            continuation.finish()
        })
    }

    private func upload(_ body: RequestBody, type: String = "multipart/form-data; boundary=XyZ", directory: String? = nil)
        -> Connection
    {
        var request = HTTPRequest(method: .post, scheme: "https", authority: "example.com", path: "/upload")
        request.headerFields[.contentType] = type
        let conn = Connection(request: request, requestBody: body)
        return directory.map { conn.putPrivate(Connection.uploadDirectoryKey, value: $0) } ?? conn
    }

    private func temporaryDirectory() -> String {
        NSTemporaryDirectory() + "nexus-upload-test-\(UUID().uuidString)"
    }

    /// Bytes that look like the start of a delimiter without being one.
    private let tricky = Data("line\r\n--Xy not yet\r\n-- XyZ\r\nx--XyZ needs a line break before it\r\n".utf8)
        + Data((0..<3_000).map { UInt8(truncatingIfNeeded: $0 &* 31) })

    @Test(arguments: [1, 3, 7, 64, 100_000])
    func test_streamedMultipart_writesFilesToDiskAndReadsFields(chunk: Int) async throws {
        let body = multipart([
            Part(name: "title", body: Data("Hello".utf8)),
            Part(name: "doc", filename: "report.bin", type: "application/octet-stream", body: tricky),
            Part(name: "note", filename: "empty.txt", type: "text/plain", body: Data()),
        ])

        let conn = try await bodyParser()(upload(stream(body, chunk: chunk)))

        #expect(conn.bodyParams["title"] == "Hello")
        let doc = try #require(conn.uploadedFile("doc"))
        let path = try #require(doc.path)
        #expect(FileManager.default.fileExists(atPath: path))
        #expect(doc.filename == "report.bin")
        #expect(doc.contentType == "application/octet-stream")
        #expect(doc.data == tricky)
        #expect(conn.uploadedFile("note")?.data == Data())
        _ = try await conn.runAllBeforeSend()
    }

    @Test func test_streamedMultipart_filesAreDeletedBeforeTheResponseIsSent() async throws {
        let body = multipart([Part(name: "doc", filename: "a.txt", type: "text/plain", body: Data("A".utf8))])
        let conn = try await bodyParser()(upload(stream(body, chunk: 5)))
        let path = try #require(conn.uploadedFile("doc")?.path)

        _ = try await conn.runAllBeforeSend()

        #expect(!FileManager.default.fileExists(atPath: path))
    }

    @Test func test_streamedMultipart_usesTheDirectoryTheAdapterGives() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let body = multipart([Part(name: "doc", filename: "a.txt", type: "text/plain", body: Data("A".utf8))])

        let conn = try await bodyParser()(upload(stream(body, chunk: 5), directory: directory))

        #expect(conn.uploadedFile("doc")?.path?.hasPrefix(directory + "/") == true)
    }

    @Test func test_streamedMultipart_uploadsAreReadableByTheServersUserOnly() async throws {
        let directory = temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: directory) }
        let body = multipart([Part(name: "doc", filename: "a.txt", type: nil, body: Data("secret".utf8))])

        let conn = try await bodyParser()(upload(stream(body, chunk: 64), directory: directory))

        let path = try #require(conn.uploadedFile("doc")?.path)
        let permissions = { (path: String) in
            try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
        }
        #expect(try permissions(directory) == 0o700)
        #expect(try permissions(path) == 0o600)
    }

    @Test func test_streamedMultipart_overTheLimit_is413AndLeavesNoFile() async throws {
        let directory = temporaryDirectory()
        let body = multipart([Part(name: "doc", filename: "big.bin", type: nil, body: Data(count: 10_000))])

        let conn = try await bodyParser(BodyParserConfig(maxBodySize: 1_000))(
            upload(stream(body, chunk: 512), directory: directory))

        #expect(conn.response.status == .contentTooLarge)
        #expect(conn.isHalted)
        #expect(!FileManager.default.fileExists(atPath: directory))
    }

    @Test(arguments: [
        ("1,001 parts", Data("--XyZ\r\n\r\n".utf8) + Data(String(repeating: "\r\n--XyZ\r\n\r\n", count: 1_000).utf8)),
        ("text fields over 1 MB", Data("--XyZ\r\nContent-Disposition: form-data; name=\"a\"\r\n\r\n".utf8)
            + Data(count: 600_000) + Data("\r\n--XyZ\r\nContent-Disposition: form-data; name=\"b\"\r\n\r\n".utf8)
            + Data(count: 400_001)),
    ])
    func test_streamedMultipart_tooManyPartsOrTooMuchText_is413(_ problem: String, _ start: Data) async throws {
        let directory = temporaryDirectory()
        let body = start + Data("\r\n--XyZ--".utf8)

        let conn = try await bodyParser()(upload(stream(body, chunk: 64 * 1_024), directory: directory))

        #expect(conn.response.status == .contentTooLarge)
        #expect(!FileManager.default.fileExists(atPath: directory))
    }

    @Test func test_streamedMultipart_atTheLimits_isRead() async throws {
        var body = Data("--XyZ\r\nContent-Disposition: form-data; name=\"text\"\r\n\r\n".utf8) + Data(count: 1_000_000)
        body += Data(String(repeating: "\r\n--XyZ\r\n\r\n", count: 999).utf8) + Data("\r\n--XyZ--".utf8)

        let conn = try await bodyParser()(upload(stream(body, chunk: 64 * 1_024)))

        #expect(conn.bodyParams["text"]?.utf8.count == 1_000_000)
    }

    @Test(arguments: [
        ("truncated", "multipart/form-data; boundary=XyZ"),
        ("no boundary", "multipart/form-data"),
        ("huge headers", "multipart/form-data; boundary=XyZ"),
    ])
    func test_streamedMultipart_unreadable_is400(_ problem: String, _ type: String) async throws {
        let directory = temporaryDirectory()
        let body: Data
        switch problem {
        case "truncated":
            body = multipart([Part(name: "doc", filename: "a.bin", type: nil, body: Data(count: 100))], closed: false)
        case "huge headers":
            body = Data("--XyZ\r\nX-Padding: \(String(repeating: "a", count: 20_000))\r\n\r\nbody\r\n--XyZ--".utf8)
        default:
            body = multipart([Part(name: "a", body: Data("1".utf8))])
        }

        let conn = try await bodyParser()(upload(stream(body, chunk: 256), type: type, directory: directory))

        // A streamed body cannot be handed on unread, so it is refused even by a lenient parser.
        #expect(conn.response.status == .badRequest)
        #expect(conn.isHalted)
        #expect(!FileManager.default.fileExists(atPath: directory))
    }

    @Test func test_streamedMultipart_repeatedNamesKeepTheLastValue_andNamelessPartsAreSkipped() async throws {
        let body = multipart([
            Part(name: "tag", body: Data("one".utf8)),
            Part(name: "tag", body: Data("two".utf8)),
            Part(name: "doc", filename: "first.txt", type: nil, body: Data("1".utf8)),
            Part(name: "doc", filename: "second.txt", type: nil, body: Data("2".utf8)),
        ])
        let nameless = Data("--XyZ\r\nContent-Disposition: form-data\r\n\r\nlost\r\n".utf8)

        let conn = try await bodyParser()(upload(stream(nameless + body.dropFirst(20), chunk: 9)))

        #expect(conn.bodyParams == ["tag": "two"])
        #expect(conn.uploadedFile("doc")?.filename == "second.txt")
        #expect(conn.uploadedFile("doc")?.data == Data("2".utf8))
        _ = try await conn.runAllBeforeSend()
    }

    @Test func test_streamedJSON_isReadAndParsedUnderTheLimit() async throws {
        let json = Data(#"{"name":"Ada"}"#.utf8)

        let parsed = try await bodyParser()(upload(stream(json, chunk: 4), type: "application/json"))
        let tooBig = try await bodyParser(BodyParserConfig(maxBodySize: 5))(
            upload(stream(json, chunk: 4), type: "application/json"))

        #expect(try parsed[ParsedJSONKey.self]?.string("name") == "Ada")
        // The body is now in memory, for the helpers that read it.
        guard case .buffered(let data) = parsed.requestBody else {
            Issue.record("the body was not kept")
            return
        }
        #expect(data == json)
        #expect(tooBig.response.status == .contentTooLarge)
    }

    @Test func test_bufferedMultipart_staysInMemory() async throws {
        let body = multipart([Part(name: "doc", filename: "a.txt", type: "text/plain", body: Data("A".utf8))])

        let conn = try await bodyParser()(upload(.buffered(body)))

        #expect(conn.uploadedFile("doc")?.path == nil)
        #expect(conn.uploadedFile("doc")?.data == Data("A".utf8))
    }
}
