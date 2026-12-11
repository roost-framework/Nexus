import Testing
import HTTPTypes
@testable import Nexus

@Suite("NexusHTTPError")
struct NexusHTTPErrorTests {

    @Test("test_nexusHTTPError_storesStatusAndMessage")
    func test_nexusHTTPError_storesStatusAndMessage() {
        let error = NexusHTTPError(.notFound, message: "User not found")
        #expect(error.status == .notFound)
        #expect(error.message == "User not found")
    }

    @Test("test_nexusHTTPError_defaultsToEmptyMessage")
    func test_nexusHTTPError_defaultsToEmptyMessage() {
        let error = NexusHTTPError(.forbidden)
        #expect(error.message == "")
    }
}

@Suite("rescueErrors")
struct RescueErrorsTests {

    @Test("rescueErrors answers from the connection the failing plug received")
    func test_rescueErrors_keepsHeadersAndBeforeSendHooks() async throws {
        let stamp: Plug = { conn in
            var copy = conn
            copy.response.headerFields[.server] = "Nexus"
            return copy.registerBeforeSend { $0.assign(key: "hook_ran", value: true) }
        }
        let failing: Plug = { _ in throw NexusHTTPError(.notFound, message: "nope") }
        let app = rescueErrors(pipeline([stamp, failing]))

        let result = try await app(makeConnection()).runBeforeSend()
        #expect(result.response.status == .notFound)
        #expect(result.response.headerFields[.server] == "Nexus")
        #expect(result.assigns["hook_ran"] as? Bool == true)
    }

    private func makeConnection(path: String = "/") -> Connection {
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: path)
        return Connection(request: request)
    }

    @Test("test_rescueErrors_noError_passesThroughNormally")
    func test_rescueErrors_noError_passesThroughNormally() async throws {
        let plug: Plug = { conn in conn.respond(status: .ok, body: .string("OK")) }
        let app = rescueErrors(plug)
        let result = try await app(makeConnection())
        #expect(result.response.status == .ok)
    }

    @Test("test_rescueErrors_catchesNexusHTTPError_returnsHaltedResponse")
    func test_rescueErrors_catchesNexusHTTPError_returnsHaltedResponse() async throws {
        let plug: Plug = { _ in throw NexusHTTPError(.notFound, message: "Not here") }
        let app = rescueErrors(plug)
        let result = try await app(makeConnection())
        #expect(result.isHalted == true)
    }

    @Test("test_rescueErrors_setsCorrectStatusCode")
    func test_rescueErrors_setsCorrectStatusCode() async throws {
        let plug: Plug = { _ in throw NexusHTTPError(.forbidden, message: "Denied") }
        let app = rescueErrors(plug)
        let result = try await app(makeConnection())
        #expect(result.response.status == .forbidden)
    }

    @Test("test_rescueErrors_includesMessageInBody")
    func test_rescueErrors_includesMessageInBody() async throws {
        let plug: Plug = { _ in throw NexusHTTPError(.badRequest, message: "Invalid input") }
        let app = rescueErrors(plug)
        let result = try await app(makeConnection())
        if case .buffered(let data) = result.responseBody {
            #expect(String(data: data, encoding: .utf8) == "Invalid input")
        } else {
            Issue.record("Expected .buffered responseBody")
        }
    }

    @Test("test_rescueErrors_emptyMessage_returnsEmptyBody")
    func test_rescueErrors_emptyMessage_returnsEmptyBody() async throws {
        let plug: Plug = { _ in throw NexusHTTPError(.unauthorized) }
        let app = rescueErrors(plug)
        let result = try await app(makeConnection())
        #expect(result.response.status == .unauthorized)
        if case .empty = result.responseBody { } else {
            Issue.record("Expected .empty responseBody")
        }
    }

    @Test("test_rescueErrors_nonNexusError_propagates")
    func test_rescueErrors_nonNexusError_propagates() async {
        struct InfraError: Error {}
        let plug: Plug = { _ in throw InfraError() }
        let app = rescueErrors(plug)
        await #expect(throws: InfraError.self) {
            try await app(makeConnection())
        }
    }

    @Test("test_rescueErrors_preservesOriginalConnectionHeaders")
    func test_rescueErrors_preservesOriginalConnectionHeaders() async throws {
        let failPlug: Plug = { _ in throw NexusHTTPError(.notFound, message: "gone") }
        let app = rescueErrors(failPlug)
        // Set a header on the connection before it enters rescueErrors
        var conn = makeConnection()
        conn.response.headerFields[.server] = "Nexus"
        let result = try await app(conn)
        #expect(result.response.status == .notFound)
        #expect(result.response.headerFields[.server] == "Nexus")
    }

    // MARK: - Errors of your own (Plug.Exception)

    private struct RecordNotFound: HTTPStatusError {
        let table: String
        var status: HTTPResponse.Status { .notFound }
    }

    private struct Throttled: HTTPStatusError {
        var status: HTTPResponse.Status { .tooManyRequests }
        var message: String { "Slow down" }
    }

    @Test("An error of your own answers with its status and, by default, an empty body")
    func test_rescueErrors_httpStatusError_answersItsStatusWithoutItsDescription() async throws {
        let app = rescueErrors({ _ in throw RecordNotFound(table: "users") })
        let result = try await app(makeConnection())
        #expect(result.isHalted)
        #expect(result.response.status == .notFound)
        guard case .empty = result.responseBody else {
            Issue.record("The error's description must not reach the client")
            return
        }
    }

    @Test("An error of your own may give the body")
    func test_rescueErrors_httpStatusError_messageIsTheBody() async throws {
        let app = rescueErrors({ _ in throw Throttled() })
        let result = try await app(makeConnection())
        #expect(result.response.status == .tooManyRequests)
        guard case .buffered(let data) = result.responseBody else {
            Issue.record("Expected a buffered body")
            return
        }
        #expect(String(decoding: data, as: UTF8.self) == "Slow down")
    }

    @Test("debugger shows an error of your own with its status")
    func test_debugger_httpStatusError_usesItsStatus() async throws {
        let app = debugger({ _ in throw RecordNotFound(table: "users") }, style: .plainText)
        let result = try await app(makeConnection())
        #expect(result.response.status == .notFound)
    }
}
