import Foundation
import HTTPTypes
import Nexus
import Testing

@testable import NexusRouter

@Suite("Host routes")
struct HostTests {

    private func request(
        _ authority: String?,
        method: HTTPRequest.Method = .get,
        path: String = "/"
    ) -> Connection {
        Connection(request: HTTPRequest(method: method, scheme: "https", authority: authority, path: path))
    }

    private func says(_ text: String) -> Plug {
        { conn in conn.respond(status: .ok, body: .string(text)) }
    }

    private func body(_ conn: Connection) -> String {
        guard case .buffered(let data) = conn.responseBody else { return "" }
        return String(decoding: data, as: UTF8.self)
    }

    private var site: Router {
        Router {
            host("api.") { GET("/", says("api")) }
            host("admin.example.com") { GET("/", says("admin")) }
            GET("/", says("site"))
        }
    }

    @Test(arguments: [
        ("admin.example.com", "admin"),
        ("api.example.com", "api"),
        ("api.other.org", "api"),
        ("API.Example.com:8443", "api"),
        ("www.example.com", "site"),
        ("apis.example.com", "site"),
        ("api", "site"),
        ("admin.example.com.evil.org", "site"),
    ])
    func test_host_routesTheRequestByItsHost(authority: String, expected: String) async throws {
        #expect(body(try await site.handle(request(authority))) == expected)
    }

    @Test func test_host_requestWithoutAHost_onlyMatchesUnconstrainedRoutes() async throws {
        #expect(body(try await site.handle(request(nil))) == "site")
    }

    @Test func test_host_noRouteForThisHost_is404() async throws {
        let router = Router { host("api.") { GET("/", says("api")) } }

        #expect(try await router.handle(request("www.example.com")).response.status == .notFound)
    }

    @Test func test_host_405ListsOnlyTheMethodsOfThisHost() async throws {
        let router = Router {
            host("api.") { POST("/items", says("created")) }
            host("admin.") { DELETE("/items", says("deleted")) }
        }

        let wrongMethod = try await router.handle(request("api.example.com", path: "/items"))
        #expect(wrongMethod.response.status == .methodNotAllowed)
        #expect(wrongMethod.response.headerFields[.allow] == "POST")

        #expect(try await router.handle(request("www.example.com", path: "/items")).response.status == .notFound)
    }

    @Test func test_host_headFallsBackToGETOfTheSameHostOnly() async throws {
        let router = Router { host("api.") { GET("/", says("api")) } }

        #expect(try await router.handle(request("api.example.com", method: .head)).response.status == .ok)
        #expect(try await router.handle(request("www.example.com", method: .head)).response.status == .notFound)
    }

    @Test func test_host_composesWithScopeInBothOrders() async throws {
        let router = Router {
            host("api.") { scope("/v1") { GET("/users", says("v1")) } }
            scope("/v2", through: []) { host("api.") { GET("/users", says("v2")) } }
        }

        #expect(body(try await router.handle(request("api.example.com", path: "/v1/users"))) == "v1")
        #expect(body(try await router.handle(request("api.example.com", path: "/v2/users"))) == "v2")
        #expect(try await router.handle(request("www.example.com", path: "/v1/users")).response.status == .notFound)
        #expect(try await router.handle(request("www.example.com", path: "/v2/users")).response.status == .notFound)
    }

    @Test func test_host_nested_theInnermostWins() async throws {
        let router = Router {
            host("api.") {
                host("admin.") { GET("/", says("admin")) }
                GET("/", says("api"))
            }
        }

        #expect(body(try await router.handle(request("admin.example.com"))) == "admin")
        #expect(body(try await router.handle(request("api.example.com"))) == "api")
    }

    @Test func test_host_wrapsAForwardedRouter() async throws {
        let api = Router { GET("/ping", says("pong")) }
        let router = Router { host("api.") { forward("/v1", to: api) } }

        #expect(body(try await router.handle(request("api.example.com", path: "/v1/ping"))) == "pong")
        #expect(try await router.handle(request("www.example.com", path: "/v1/ping")).response.status == .notFound)
    }

    // MARK: - WebSocket routes

    private func socket(_ path: String) -> WSRoute {
        WS(path, onUpgrade: { _ in WSConnection(send: { _ in }) }, onMessage: { _, _ in })
    }

    @Test func test_host_limitsWebSocketRoutes() {
        let routes = host("API.") { [socket("/ws/a"), socket("/ws/b")] }

        #expect(routes.map(\.host) == ["api.", "api."])
        #expect(socket("/ws").host == nil)
    }

    @Test(arguments: [
        ("api.", "api.example.com", true),
        ("api.", "example.com", false),
        ("api.", nil, false),
        ("example.com", "example.com", true),
        ("example.com", "www.example.com", false),
    ] as [(String, String?, Bool)])
    func test_host_webSocketRouteMatchesItsHostOnly(constraint: String, requestHost: String?, expected: Bool) {
        let route = host(constraint) { [socket("/ws")] }[0]

        #expect(route.matches(host: requestHost) == expected)
        #expect(socket("/ws").matches(host: requestHost))
    }

    @Test func test_host_nestedWebSocketGroups_theInnermostWins() {
        let routes = host("api.") { host("admin.") { [socket("/ws")] } + [socket("/ws")] }

        #expect(routes.map(\.host) == ["admin.", "api."])
    }
}
