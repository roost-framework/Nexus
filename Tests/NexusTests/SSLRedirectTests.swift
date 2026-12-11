import Testing
import HTTPTypes
@testable import Nexus

@Suite("SSLRedirect Plug")
struct SSLRedirectTests {

    private func makeConnection(
        method: HTTPRequest.Method = .get,
        scheme: String = "http",
        authority: String = "example.com",
        path: String = "/"
    ) -> Connection {
        Connection(request: HTTPRequest(method: method, scheme: scheme, authority: authority, path: path))
    }

    @Test("test_sslRedirect_httpRequest_redirectsToHttps")
    func test_sslRedirect_httpRequest_redirectsToHttps() async throws {
        let plug = sslRedirect()
        let result = try await plug(makeConnection(scheme: "http", path: "/users"))
        #expect(result.response.status == .movedPermanently)
        let location = result.response.headerFields[HTTPField.Name("Location")!]
        #expect(location == "https://example.com/users")
        #expect(result.isHalted == true)
    }

    @Test("test_sslRedirect_httpsRequest_passesThrough")
    func test_sslRedirect_httpsRequest_passesThrough() async throws {
        let plug = sslRedirect()
        let result = try await plug(makeConnection(scheme: "https"))
        #expect(result.isHalted == false)
    }

    @Test("test_sslRedirect_customHost_usesOverride")
    func test_sslRedirect_customHost_usesOverride() async throws {
        let plug = sslRedirect(host: "api.example.com")
        let result = try await plug(makeConnection(scheme: "http", path: "/health"))
        let location = result.response.headerFields[HTTPField.Name("Location")!]
        #expect(location == "https://api.example.com/health")
    }

    @Test func test_sslRedirect_https_setsHSTS() async throws {
        let result = try await sslRedirect()(makeConnection(scheme: "https"))
        #expect(result.response.headerFields[.strictTransportSecurity] == "max-age=31536000")
    }

    @Test func test_sslRedirect_hstsOptions_areAppended() async throws {
        let plug = sslRedirect(expires: 60, subdomains: true, preload: true)
        let result = try await plug(makeConnection(scheme: "https"))
        #expect(result.response.headerFields[.strictTransportSecurity] == "max-age=60; preload; includeSubDomains")
    }

    @Test func test_sslRedirect_hstsDisabled_setsNoHeader() async throws {
        let result = try await sslRedirect(hsts: false)(makeConnection(scheme: "https"))
        #expect(result.response.headerFields[.strictTransportSecurity] == nil)
    }

    @Test func test_sslRedirect_http_setsNoHSTS() async throws {
        let result = try await sslRedirect()(makeConnection(scheme: "http"))
        #expect(result.response.headerFields[.strictTransportSecurity] == nil)
    }

    @Test(arguments: [HTTPRequest.Method.get, .head])
    func test_sslRedirect_safeMethod_redirectsWith301(method: HTTPRequest.Method) async throws {
        let result = try await sslRedirect()(makeConnection(method: method))
        #expect(result.response.status == .movedPermanently)
    }

    @Test(arguments: [HTTPRequest.Method.post, .put, .patch, .delete])
    func test_sslRedirect_otherMethod_redirectsWith307(method: HTTPRequest.Method) async throws {
        let result = try await sslRedirect()(makeConnection(method: method, path: "/orders?id=1"))
        #expect(result.response.status == .temporaryRedirect)
        #expect(result.response.headerFields[.location] == "https://example.com/orders?id=1")
        #expect(result.isHalted)
    }

    @Test(arguments: ["localhost", "localhost:4000", "127.0.0.1:8080"])
    func test_sslRedirect_defaultExcludedHost_passesThrough(authority: String) async throws {
        let result = try await sslRedirect()(makeConnection(authority: authority))
        #expect(result.isHalted == false)
        #expect(result.response.headerFields[.location] == nil)
    }

    @Test func test_sslRedirect_excludedHost_getsNoHSTS() async throws {
        let result = try await sslRedirect()(makeConnection(scheme: "https", authority: "localhost"))
        #expect(result.response.headerFields[.strictTransportSecurity] == nil)
    }

    @Test func test_sslRedirect_customExcludedHosts_replaceTheDefault() async throws {
        let plug = sslRedirect(excludeHosts: ["internal.example.com"])
        #expect(try await plug(makeConnection(authority: "internal.example.com")).isHalted == false)
        #expect(try await plug(makeConnection(authority: "localhost")).isHalted)
    }

    @Test func test_sslRedirect_excludedPath_passesThrough() async throws {
        let plug = sslRedirect(excludePaths: ["/health"])
        #expect(try await plug(makeConnection(path: "/health?probe=1")).isHalted == false)
        #expect(try await plug(makeConnection(path: "/healthy")).isHalted)
    }

    @Test("A host that is not a host name or an IP address is refused, not copied into Location", arguments: [
        "good.example@evil.example", "evil.example/", "evil.example\\", "evil.example?", "evil.example#",
        "evil example", "",
    ])
    func test_sslRedirect_invalidHost_is400(host: String) async throws {
        var conn = makeConnection(path: "/x")
        conn.request.authority = host

        let result = try await sslRedirect()(conn)

        #expect(result.response.status == .badRequest)
        #expect(result.response.headerFields[.location] == nil)
        #expect(result.isHalted)
    }

    @Test func test_sslRedirect_invalidHost_withAConfiguredHost_redirectsThere() async throws {
        var conn = makeConnection(path: "/x")
        conn.request.authority = "good.example@evil.example"

        let result = try await sslRedirect(host: "example.com")(conn)

        #expect(result.response.headerFields[.location] == "https://example.com/x")
    }

    @Test(arguments: [
        ("my_host.example:8080", "https://my_host.example/"), ("[::1]:8080", "https://[::1]/"),
        ("192.0.2.1", "https://192.0.2.1/"), ("XN--BCHER-KVA.example", "https://XN--BCHER-KVA.example/"),
    ])
    func test_sslRedirect_hostNamesAndAddresses_areRedirected(authority: String, location: String) async throws {
        let result = try await sslRedirect(excludeHosts: [])(makeConnection(authority: authority))
        #expect(result.response.headerFields[.location] == location)
    }

    @Test func test_sslRedirect_dropsThePort() async throws {
        let result = try await sslRedirect()(makeConnection(authority: "example.com:8080", path: "/users"))
        #expect(result.response.headerFields[.location] == "https://example.com/users")
    }
}
