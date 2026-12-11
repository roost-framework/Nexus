import Foundation
import HTTPTypes
import Testing

@testable import Nexus

@Suite("Nested params")
struct NestedParamsTests {

    private func conn(
        _ path: String,
        method: HTTPRequest.Method = .get,
        contentType: String? = nil,
        body: String? = nil
    ) -> Connection {
        var request = HTTPRequest(method: method, scheme: "https", authority: "example.com", path: path)
        request.headerFields[.contentType] = contentType
        return Connection(request: request, requestBody: body.map { .buffered(Data($0.utf8)) } ?? .empty)
    }

    // MARK: - Query string (Plug.Conn.Query.decode)

    @Test func test_nestedParams_plainKey_lastValueWins() throws {
        #expect(try conn("/?foo=bar&foo=baz").nestedParams.string("foo") == "baz")
    }

    @Test func test_nestedParams_brackets_nestObjects() throws {
        let params = conn("/?user[name]=Ada&user[address][city]=Paris&user[address][zip]=75001").nestedParams

        #expect(try params.object("user").string("name") == "Ada")
        #expect(try params.object("user").object("address").string("city") == "Paris")
        #expect(try params.object("user").object("address").string("zip") == "75001")
    }

    @Test func test_nestedParams_emptyBrackets_makeAListInOrder() throws {
        let ids = try conn("/?ids[]=3&ids[]=1&ids[]=2").nestedParams.array("ids")

        #expect(try ids.map { try $0.stringValue() } == ["3", "1", "2"])
    }

    @Test func test_nestedParams_listOfObjects_startsAnElementWhenAKeyRepeats() throws {
        let users = try conn("/?users[][name]=Ada&users[][role]=admin&users[][name]=Bob").nestedParams.array("users")

        #expect(users.count == 2)
        #expect(try users[0].string("name") == "Ada")
        #expect(try users[0].string("role") == "admin")
        #expect(try users[1].string("name") == "Bob")
    }

    @Test func test_nestedParams_keyWithoutValue_isAnEmptyString() throws {
        #expect(try conn("/?flag&other=1").nestedParams.string("flag") == "")
    }

    @Test func test_nestedParams_percentEncodedKeysAndPlus_areDecoded() throws {
        let params = conn("/?user%5Bfull+name%5D=Ada+Lovelace%21").nestedParams

        #expect(try params.object("user").string("full name") == "Ada Lovelace!")
    }

    @Test func test_nestedParams_conflictingShapes_lastOneWins() throws {
        #expect(try conn("/?a=1&a[b]=2").nestedParams.object("a").string("b") == "2")
        #expect(try conn("/?a[b]=2&a=1").nestedParams.string("a") == "1")
        #expect(try conn("/?a[]=1&a[b]=2").nestedParams.object("a").string("b") == "2")
    }

    @Test(arguments: ["a[b", "a]", "[]", "[a]", ""])
    func test_nestedParams_keyThatIsNotBracketNotation_staysLiteral(key: String) throws {
        let encoded = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key

        #expect(try conn("/?\(encoded)=1").nestedParams.string(key) == "1")
    }

    @Test func test_nestedParams_absurdlyDeepKey_staysLiteralAndDoesNotCrash() throws {
        let key = "a" + String(repeating: "[x]", count: 5_000)

        #expect(try conn("/", method: .post, contentType: "application/x-www-form-urlencoded", body: "\(key)=1")
            .nestedParams.string(key) == "1")
    }

    @Test func test_nestedParams_depthLimit_is31Brackets() throws {
        let nested = "a" + String(repeating: "[x]", count: 31)
        let literal = "a" + String(repeating: "[x]", count: 32)
        let params = conn("/", method: .post, contentType: "application/x-www-form-urlencoded",
                          body: "\(nested)=1&\(literal)=2").nestedParams

        var node = try params.object("a")
        for _ in 1..<31 { node = try node.object("x") }
        #expect(try node.string("x") == "1")
        #expect(try params.string(literal) == "2")
    }

    @Test func test_nestedParams_bracketsWithCombiningMarks_neverNestDeeperThanTheLimit() throws {
        let key = "a[" + String(repeating: "x][\u{301}", count: 100_000) + "]"
        let body = key.addingPercentEncoding(withAllowedCharacters: .alphanumerics)! + "=1"

        let params = conn("/", method: .post, contentType: "application/x-www-form-urlencoded", body: body).nestedParams

        var depth = 0
        var node = params
        while case .some(let object) = node.raw as? [String: Any], let child = object.values.first {
            depth += 1
            node = JSONValue(child)
        }
        #expect(depth <= 32)
    }

    @Test func test_nestedParams_noParams_isAnEmptyObject() {
        #expect(throws: NexusHTTPError.self) { try conn("/").nestedParams.string("anything") }
    }

    // MARK: - Body and path

    @Test func test_nestedParams_formBody_winsOverQuery() throws {
        let params = conn(
            "/?a=query&b=query",
            method: .post,
            contentType: "application/x-www-form-urlencoded; charset=utf-8",
            body: "a=body&user%5Bname%5D=Ada&tags%5B%5D=x&tags%5B%5D=y"
        ).nestedParams

        #expect(try params.string("a") == "body")
        #expect(try params.string("b") == "query")
        #expect(try params.object("user").string("name") == "Ada")
        #expect(try params.array("tags").count == 2)
    }

    @Test func test_nestedParams_jsonBody_winsOverQuery() async throws {
        let request = conn(
            "/?n=query&page=2",
            method: .post,
            contentType: "application/json",
            body: #"{"user":{"name":"Ada"},"n":1}"#
        )

        for params in [request.nestedParams, try await bodyParser()(request).nestedParams] {
            #expect(try params.object("user").string("name") == "Ada")
            #expect(try params.int("n") == 1)
            #expect(try params.string("page") == "2")
        }
    }

    @Test func test_nestedParams_jsonBodyThatIsNotAnObject_isUnderJSONKey() throws {
        let params = conn("/", method: .post, contentType: "application/json", body: "[1,2,3]").nestedParams

        #expect(try params.array("_json").count == 3)
    }

    @Test func test_nestedParams_multipartFields_areNested() async throws {
        let body = "--xyz\r\nContent-Disposition: form-data; name=\"user[name]\"\r\n\r\nAda\r\n--xyz--\r\n"
        let parsed = try await bodyParser()(
            conn("/", method: .post, contentType: "multipart/form-data; boundary=xyz", body: body))

        #expect(try parsed.nestedParams.object("user").string("name") == "Ada")
    }

    @Test func test_nestedParams_pathParams_winOverQueryAndBody() throws {
        let params = conn("/users/7?id=query", method: .post, contentType: "application/json", body: #"{"id":"body"}"#)
            .mergeParams(["id": "7"])
            .nestedParams

        #expect(try params.string("id") == "7")
    }

    @Test func test_nestedParams_bodyOfAnotherMediaType_isLeftOut() throws {
        let params = conn("/?a=1", method: .post, contentType: "text/plain; x=application/json", body: #"{"b":2}"#)
            .nestedParams

        #expect(try params.string("a") == "1")
        #expect(throws: (any Error).self) { try params.int("b") }
    }
}
