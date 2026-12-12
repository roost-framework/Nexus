import Testing
import Foundation
import HTTPTypes
@testable import Nexus

@Suite("Form Params")
struct FormParamsTests {

    private func makeConnection(body: RequestBody = .empty, contentType: String? = nil) -> Connection {
        var request = HTTPRequest(
            method: .post,
            scheme: "https",
            authority: "example.com",
            path: "/"
        )
        request.headerFields[.contentType] = contentType
        return Connection(request: request, requestBody: body)
    }

    @Test("test_formParams_emptyWhenBodyIsEmpty")
    func test_formParams_emptyWhenBodyIsEmpty() {
        let conn = makeConnection(body: .empty)
        #expect(conn.formParams.isEmpty)
    }

    @Test("test_formParams_parsesSingleParam")
    func test_formParams_parsesSingleParam() {
        let conn = makeConnection(body: .buffered(Data("name=Alice".utf8)))
        #expect(conn.formParams["name"] == "Alice")
    }

    @Test("test_formParams_parsesMultipleParams")
    func test_formParams_parsesMultipleParams() {
        let conn = makeConnection(body: .buffered(Data("name=Alice&age=30&city=NYC".utf8)))
        #expect(conn.formParams["name"] == "Alice")
        #expect(conn.formParams["age"] == "30")
        #expect(conn.formParams["city"] == "NYC")
    }

    @Test("test_formParams_decodesPlusAsSpace")
    func test_formParams_decodesPlusAsSpace() {
        let conn = makeConnection(body: .buffered(Data("greeting=hello+world".utf8)))
        #expect(conn.formParams["greeting"] == "hello world")
    }

    @Test("test_formParams_percentDecodes")
    func test_formParams_percentDecodes() {
        let conn = makeConnection(body: .buffered(Data("city=S%C3%A3o+Paulo".utf8)))
        #expect(conn.formParams["city"] == "São Paulo")
    }

    @Test("test_formParams_lastValueWinsForDuplicates")
    func test_formParams_lastValueWinsForDuplicates() {
        let conn = makeConnection(body: .buffered(Data("a=1&a=2".utf8)))
        #expect(conn.formParams["a"] == "2")
    }

    @Test("test_formParams_handlesEmptyValue")
    func test_formParams_handlesEmptyValue() {
        let conn = makeConnection(body: .buffered(Data("active&q=test".utf8)))
        #expect(conn.formParams["active"] == "")
        #expect(conn.formParams["q"] == "test")
    }

    @Test("test_formParams_handlesValueWithEquals")
    func test_formParams_handlesValueWithEquals() {
        let conn = makeConnection(body: .buffered(Data("data=a=b=c".utf8)))
        #expect(conn.formParams["data"] == "a=b=c")
    }

    @Test("test_formParams_returnsEmptyForStreamBody")
    func test_formParams_returnsEmptyForStreamBody() {
        let stream = AsyncThrowingStream<Data, any Error> { _ in }
        let conn = makeConnection(body: .stream(stream))
        #expect(conn.formParams.isEmpty)
    }

    @Test("test_formParams_urlEncodedContentType_parsesAsBefore")
    func test_formParams_urlEncodedContentType_parsesAsBefore() {
        let conn = makeConnection(
            body: .buffered(Data("name=Ada+Lovelace&city=S%C3%A3o+Paulo&a=1&a=2".utf8)),
            contentType: "application/x-www-form-urlencoded; charset=utf-8"
        )
        #expect(conn.formParams == ["name": "Ada Lovelace", "city": "São Paulo", "a": "2"])
    }

    @Test("test_formParams_urlEncoded_ignoresBodyParams")
    func test_formParams_urlEncoded_ignoresBodyParams() {
        let conn = makeConnection(
            body: .buffered(Data("_method=PATCH".utf8)),
            contentType: "application/x-www-form-urlencoded"
        ).assign(BodyParamsKey.self, value: ["_method": "DELETE"])
        #expect(conn.formParams == ["_method": "PATCH"])
    }

    // MARK: - Multipart

    @Test("test_formParams_multipartWithFile_returnsOnlyTextFields")
    func test_formParams_multipartWithFile_returnsOnlyTextFields() {
        let form = multipartForm(
            [("title", "Quarterly report"), ("_method", "PATCH"), ("_csrf_token", "token")],
            files: [("attachment", "report.pdf", Data("%PDF-1.7\r\n\r\nname=value".utf8))]
        )
        let conn = makeConnection(body: .buffered(form.body), contentType: form.contentType)
        #expect(conn.formParams == ["title": "Quarterly report", "_method": "PATCH", "_csrf_token": "token"])
    }

    @Test("test_formParams_multipartFilePartNamedLikeAField_isNotAField")
    func test_formParams_multipartFilePartNamedLikeAField_isNotAField() {
        let form = multipartForm([], files: [("_method", "method.txt", Data("DELETE".utf8))])
        let conn = makeConnection(body: .buffered(form.body), contentType: form.contentType)
        #expect(conn.formParams.isEmpty)
    }

    @Test("test_formParams_multipartValues_areNotURLDecoded")
    func test_formParams_multipartValues_areNotURLDecoded() {
        let form = multipartForm([("q", "a+b%20c&d=e"), ("q", "last")])
        let conn = makeConnection(body: .buffered(form.body), contentType: form.contentType)
        #expect(conn.formParams == ["q": "last"])

        let single = multipartForm([("q", "a+b%20c&d=e")])
        #expect(makeConnection(body: .buffered(single.body), contentType: single.contentType).formParams == ["q": "a+b%20c&d=e"])
    }

    @Test("test_formParams_multipartQuotedBoundary_readsTheBoundaryFromContentType")
    func test_formParams_multipartQuotedBoundary_readsTheBoundaryFromContentType() {
        let form = multipartForm([("name", "Ada")], boundary: "quoted-boundary")
        let conn = makeConnection(
            body: .buffered(form.body),
            contentType: "Multipart/Form-Data; charset=utf-8; boundary=\"quoted-boundary\""
        )
        #expect(conn.formParams == ["name": "Ada"])
    }

    @Test("test_formParams_multipartWrongBoundary_isEmpty")
    func test_formParams_multipartWrongBoundary_isEmpty() {
        let form = multipartForm([("name", "Ada")], boundary: "sent-boundary")
        let conn = makeConnection(body: .buffered(form.body), contentType: "multipart/form-data; boundary=other")
        #expect(conn.formParams.isEmpty)
    }

    @Test("test_formParams_multipartWithoutBoundary_isEmpty")
    func test_formParams_multipartWithoutBoundary_isEmpty() {
        let form = multipartForm([("name", "Ada")])
        let conn = makeConnection(body: .buffered(form.body), contentType: "multipart/form-data")
        #expect(conn.formParams.isEmpty)
    }

    @Test("test_formParams_multipartAfterBodyParser_returnsBodyParams")
    func test_formParams_multipartAfterBodyParser_returnsBodyParams() {
        let form = multipartForm([("_method", "PATCH")])
        let conn = makeConnection(body: .buffered(form.body), contentType: form.contentType)
            .assign(BodyParamsKey.self, value: ["_method": "DELETE"])
        #expect(conn.formParams == ["_method": "DELETE"])
    }

    @Test("test_formParams_streamedMultipart_isReadOnlyByBodyParser")
    func test_formParams_streamedMultipart_isReadOnlyByBodyParser() async throws {
        let form = multipartForm([("_method", "PUT"), ("title", "Draft")])
        let stream = AsyncThrowingStream<Data, any Error> { continuation in
            continuation.yield(form.body)
            continuation.finish()
        }
        let conn = makeConnection(body: .stream(stream), contentType: form.contentType)
        #expect(conn.formParams.isEmpty)

        let parsed = try await bodyParser()(conn)
        #expect(parsed.formParams == ["_method": "PUT", "title": "Draft"])
    }
}
