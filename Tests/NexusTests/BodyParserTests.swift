import Foundation
import Testing
import HTTPTypes
@testable import Nexus

@Suite("Body Parser Plug")
struct BodyParserTests {

    // MARK: - JSON Parsing

    @Test("Parses JSON body into parsedJSON")
    func test_bodyParser_json_parsesParsedJSON() async throws {
        let conn = try await bodyParser()(makeConn(
            method: .post,
            contentType: "application/json",
            body: Data(#"{"name":"Alice","age":30}"#.utf8)
        ))
        let json = conn.parsedJSON
        #expect(json != nil)
        #expect(try json?.string("name") == "Alice")
        #expect(try json?.int("age") == 30)
    }

    @Test("JSON parsing does not set bodyParams")
    func test_bodyParser_json_doesNotSetBodyParams() async throws {
        let conn = try await bodyParser()(makeConn(
            method: .post,
            contentType: "application/json",
            body: Data(#"{"key":"val"}"#.utf8)
        ))
        #expect(conn.bodyParams.isEmpty)
    }

    // MARK: - URL-Encoded Form Parsing

    @Test("Parses URL-encoded body into bodyParams")
    func test_bodyParser_urlEncoded_parsesBodyParams() async throws {
        let conn = try await bodyParser()(makeConn(
            method: .post,
            contentType: "application/x-www-form-urlencoded",
            body: Data("name=Bob&email=bob%40example.com".utf8)
        ))
        #expect(conn.bodyParams["name"] == "Bob")
        #expect(conn.bodyParams["email"] == "bob@example.com")
    }

    @Test("URL-encoded parsing does not set parsedJSON")
    func test_bodyParser_urlEncoded_doesNotSetJSON() async throws {
        let conn = try await bodyParser()(makeConn(
            method: .post,
            contentType: "application/x-www-form-urlencoded",
            body: Data("key=val".utf8)
        ))
        #expect(conn.parsedJSON == nil)
    }

    // MARK: - Multipart Parsing

    @Test("Parses multipart body into bodyParams and uploadedFiles")
    func test_bodyParser_multipart_parsesFieldsAndFiles() async throws {
        let boundary = "testboundary"
        let body = buildMultipartBody(boundary: boundary, parts: [
            ("Content-Disposition: form-data; name=\"title\"\r\n\r\nMy Doc", nil),
            ("Content-Disposition: form-data; name=\"file\"; filename=\"doc.txt\"\r\nContent-Type: text/plain\r\n\r\nfile content", nil),
        ])
        let conn = try await bodyParser()(makeConn(
            method: .post,
            contentType: "multipart/form-data; boundary=\(boundary)",
            body: body
        ))
        #expect(conn.bodyParams["title"] == "My Doc")
        let file = conn.uploadedFile("file")
        #expect(file?.filename == "doc.txt")
        #expect(file?.data == Data("file content".utf8))
    }

    // MARK: - GET Passthrough

    @Test("GET requests pass through without parsing")
    func test_bodyParser_getRequest_passesThrough() async throws {
        let conn = try await bodyParser()(makeConn(
            method: .get,
            contentType: "application/json",
            body: Data(#"{"key":"val"}"#.utf8)
        ))
        #expect(conn.parsedJSON == nil)
        #expect(conn.bodyParams.isEmpty)
    }

    @Test("DELETE requests are parsed, as in Plug.Parsers")
    func test_bodyParser_deleteRequest_isParsed() async throws {
        let conn = try await bodyParser()(makeConn(
            method: .delete,
            contentType: "application/json",
            body: Data(#"{"key":"val"}"#.utf8)
        ))
        #expect(try conn.parsedJSON?.string("key") == "val")
    }

    // MARK: - Unknown Content-Type

    @Test("Unknown content type passes through")
    func test_bodyParser_unknownContentType_passesThrough() async throws {
        let conn = try await bodyParser()(makeConn(
            method: .post,
            contentType: "application/xml",
            body: Data("<root/>".utf8)
        ))
        #expect(conn.parsedJSON == nil)
        #expect(conn.bodyParams.isEmpty)
        #expect(!conn.isHalted)
    }

    // MARK: - Missing Content-Type

    @Test("Missing content type passes through")
    func test_bodyParser_missingContentType_passesThrough() async throws {
        var request = HTTPRequest(method: .post, scheme: "https", authority: "example.com", path: "/")
        let conn = Connection(request: request, requestBody: .buffered(Data("data".utf8)))
        let result = try await bodyParser()(conn)
        #expect(result.parsedJSON == nil)
        #expect(!result.isHalted)
    }

    // MARK: - Opt-in strictness (Plug.Parsers parity)

    @Test("rejectMalformed answers 400 to a body its parser cannot read", arguments: [
        ("application/json", Data(#"{"name": "#.utf8)),
        ("application/x-www-form-urlencoded", Data([0x61, 0x3D, 0xFF, 0xFE])),
        ("multipart/form-data", Data("no boundary".utf8)),
    ])
    func test_bodyParser_rejectMalformed_unreadableBody_returns400(contentType: String, body: Data) async throws {
        let strict = bodyParser(BodyParserConfig(rejectMalformed: true))
        let conn = try await strict(makeConn(contentType: contentType, body: body))
        #expect(conn.response.status == .badRequest)
        #expect(conn.isHalted)

        let lenient = try await bodyParser()(makeConn(contentType: contentType, body: body))
        #expect(!lenient.isHalted)
        #expect(lenient.response.status == .ok)
    }

    @Test("rejectMalformed leaves readable and empty bodies alone")
    func test_bodyParser_rejectMalformed_readableOrEmptyBody_isNotRejected() async throws {
        let strict = bodyParser(BodyParserConfig(rejectMalformed: true))

        let json = try await strict(makeConn(contentType: "application/json", body: Data(#"{"key":"val"}"#.utf8)))
        #expect(try json.parsedJSON?.string("key") == "val")

        let form = try await strict(makeConn(contentType: "application/x-www-form-urlencoded", body: Data("a=1".utf8)))
        #expect(form.bodyParams["a"] == "1")

        let empty = try await strict(makeConn(contentType: "application/json", body: Data()))
        #expect(!empty.isHalted)
    }

    @Test("pass answers 415 to a content type no parser handles and pass does not list")
    func test_bodyParser_pass_unlistedContentType_returns415() async throws {
        let plug = bodyParser(BodyParserConfig(pass: []))
        let conn = try await plug(makeConn(contentType: "application/xml", body: Data("<root/>".utf8)))
        #expect(conn.response.status == .unsupportedMediaType)
        #expect(conn.isHalted)
    }

    @Test("pass lets listed content types through", arguments: [
        ["application/xml"], ["application/*"], ["*/*"], ["text/html", "APPLICATION/XML"],
    ])
    func test_bodyParser_pass_listedContentType_passesThrough(pass: [String]) async throws {
        let plug = bodyParser(BodyParserConfig(pass: pass))
        let conn = try await plug(makeConn(contentType: "Application/XML; charset=utf-8", body: Data("<root/>".utf8)))
        #expect(!conn.isHalted)
        #expect(conn.response.status == .ok)
    }

    @Test("A content type is matched on its media type, not on a mention in a parameter", arguments: [
        "text/plain; x=application/json", "text/plain;application/x-www-form-urlencoded", "application/jsonp",
    ])
    func test_bodyParser_contentTypeMentioningASupportedType_isNotParsed(contentType: String) async throws {
        let body = Data(#"{"email":"attacker@example.com"}"#.utf8)

        let lenient = try await bodyParser()(makeConn(contentType: contentType, body: body))
        let strict = try await bodyParser(.strict())(makeConn(contentType: contentType, body: body))

        #expect(lenient.parsedJSON == nil)
        #expect(lenient.bodyParams.isEmpty)
        #expect(strict.response.status == .unsupportedMediaType)
    }

    @Test("JSON is recognised by its media type, in any case, and with a +json suffix", arguments: [
        "application/json", "Application/JSON; charset=utf-8", " application/json ", "application/vnd.api+json",
        "application/merge-patch+json",
    ])
    func test_bodyParser_jsonMediaTypes_areParsed(contentType: String) async throws {
        let conn = try await bodyParser(.strict())(makeConn(contentType: contentType, body: Data(#"{"a":1}"#.utf8)))

        #expect(try conn.parsedJSON?.int("a") == 1)
    }

    @Test("pass never refuses a content type a parser handles")
    func test_bodyParser_pass_handledContentType_isParsed() async throws {
        let plug = bodyParser(BodyParserConfig(pass: []))
        let conn = try await plug(makeConn(contentType: "application/json", body: Data(#"{"key":"val"}"#.utf8)))
        #expect(try conn.parsedJSON?.string("key") == "val")
    }

    @Test("pass refuses a content type whose parser is switched off")
    func test_bodyParser_pass_disabledParser_returns415() async throws {
        let plug = bodyParser(BodyParserConfig(parsers: [.urlEncoded], pass: []))
        let conn = try await plug(makeConn(contentType: "application/json", body: Data(#"{"key":"val"}"#.utf8)))
        #expect(conn.response.status == .unsupportedMediaType)
    }

    @Test("pass refuses on the content type alone, before reading the body")
    func test_bodyParser_pass_unlistedContentTypeWithoutBody_returns415() async throws {
        var request = HTTPRequest(method: .post, scheme: "https", authority: "example.com", path: "/")
        request.headerFields[.contentType] = "application/xml"
        let conn = try await bodyParser(BodyParserConfig(pass: []))(Connection(request: request))
        #expect(conn.response.status == .unsupportedMediaType)
    }

    @Test("pass ignores requests without a content type and methods that carry no body")
    func test_bodyParser_pass_noContentTypeOrBodilessMethod_passesThrough() async throws {
        let plug = bodyParser(BodyParserConfig(pass: []))

        let request = HTTPRequest(method: .post, scheme: "https", authority: "example.com", path: "/")
        let untyped = try await plug(Connection(request: request, requestBody: .buffered(Data("data".utf8))))
        #expect(!untyped.isHalted)

        let get = try await plug(makeConn(method: .get, contentType: "application/xml", body: Data("<root/>".utf8)))
        #expect(!get.isHalted)
    }

    @Test("strict is the behaviour of Plug.Parsers")
    func test_bodyParser_strict_rejectsLikePlugParsers() async throws {
        let plug = bodyParser(.strict(pass: ["text/*"]))

        let malformed = try await plug(makeConn(contentType: "application/json", body: Data("{".utf8)))
        #expect(malformed.response.status == .badRequest)

        let unsupported = try await plug(makeConn(contentType: "application/xml", body: Data("<root/>".utf8)))
        #expect(unsupported.response.status == .unsupportedMediaType)

        let passed = try await plug(makeConn(contentType: "text/plain", body: Data("hello".utf8)))
        #expect(!passed.isHalted)

        let tooLarge = try await plug(makeConn(contentType: "application/json", body: Data(count: 8_000_001)))
        #expect(tooLarge.response.status == .contentTooLarge)
    }

    // MARK: - Oversized Body

    @Test("Oversized body returns 413")
    func test_bodyParser_oversizedBody_returns413() async throws {
        let config = BodyParserConfig(maxBodySize: 10)
        let conn = try await bodyParser(config)(makeConn(
            method: .post,
            contentType: "application/json",
            body: Data(String(repeating: "x", count: 20).utf8)
        ))
        #expect(conn.isHalted)
        #expect(conn.response.status == .contentTooLarge)
    }

    // MARK: - Idempotent

    @Test("Running twice does not re-parse")
    func test_bodyParser_idempotent() async throws {
        let plug = bodyParser()
        let conn = makeConn(
            method: .post,
            contentType: "application/x-www-form-urlencoded",
            body: Data("key=value".utf8)
        )
        let first = try await plug(conn)
        #expect(first.bodyParams["key"] == "value")

        // Run again — should be a no-op
        let second = try await plug(first)
        #expect(second.bodyParams["key"] == "value")
    }

    // MARK: - Selective Parsers

    @Test("Config with only JSON skips form parsing")
    func test_bodyParser_jsonOnly_skipsForm() async throws {
        let config = BodyParserConfig(parsers: [.json])
        let conn = try await bodyParser(config)(makeConn(
            method: .post,
            contentType: "application/x-www-form-urlencoded",
            body: Data("key=val".utf8)
        ))
        #expect(conn.bodyParams.isEmpty)
    }

    // MARK: - Typed Assign Keys

    @Test("Typed keys work with bodyParser results")
    func test_bodyParser_typedKeys() async throws {
        let conn = try await bodyParser()(makeConn(
            method: .post,
            contentType: "application/x-www-form-urlencoded",
            body: Data("name=typed".utf8)
        ))
        #expect(conn[BodyParamsKey.self]?["name"] == "typed")
    }

    // MARK: - PUT and PATCH

    @Test("PUT bodies are parsed")
    func test_bodyParser_putMethod_parses() async throws {
        let conn = try await bodyParser()(makeConn(
            method: .put,
            contentType: "application/json",
            body: Data(#"{"updated":true}"#.utf8)
        ))
        #expect(conn.parsedJSON != nil)
    }

    @Test("PATCH bodies are parsed")
    func test_bodyParser_patchMethod_parses() async throws {
        let conn = try await bodyParser()(makeConn(
            method: .patch,
            contentType: "application/json",
            body: Data(#"{"patched":true}"#.utf8)
        ))
        #expect(conn.parsedJSON != nil)
    }

    // MARK: - Does Not Halt

    @Test("Body parser does not halt on success")
    func test_bodyParser_doesNotHalt() async throws {
        let conn = try await bodyParser()(makeConn(
            method: .post,
            contentType: "application/json",
            body: Data(#"{"ok":true}"#.utf8)
        ))
        #expect(!conn.isHalted)
    }
}

// MARK: - Helpers

private func makeConn(
    method: HTTPRequest.Method = .post,
    contentType: String,
    body: Data
) -> Connection {
    var request = HTTPRequest(method: method, scheme: "https", authority: "example.com", path: "/")
    request.headerFields[.contentType] = contentType
    return Connection(request: request, requestBody: .buffered(body))
}

private func buildMultipartBody(boundary: String, parts: [(String, Data?)]) -> Data {
    var result = Data()
    let crlf = Data("\r\n".utf8)
    for (headers, _) in parts {
        result.append(Data("--\(boundary)\r\n".utf8))
        result.append(Data(headers.utf8))
        result.append(crlf)
    }
    result.append(Data("--\(boundary)--\r\n".utf8))
    return result
}
