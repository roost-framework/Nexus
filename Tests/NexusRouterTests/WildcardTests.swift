import Testing
import HTTPTypes
import Nexus
@testable import NexusRouter

@Suite("Wildcard Paths")
struct WildcardTests {

    // MARK: - PathPattern

    @Test("test_pathPattern_wildcard_matchesAnyRemaining")
    func test_pathPattern_wildcard_matchesAnyRemaining() {
        let pattern = PathPattern("/files/*")
        let result = pattern.match("/files/docs/readme.txt")
        #expect(result != nil)
    }

    @Test("test_pathPattern_wildcard_matchesZeroRemaining")
    func test_pathPattern_wildcard_matchesZeroRemaining() {
        let pattern = PathPattern("/files/*")
        let result = pattern.match("/files/")
        #expect(result != nil)
    }

    @Test("test_pathPattern_namedWildcard_capturesRest")
    func test_pathPattern_namedWildcard_capturesRest() {
        let pattern = PathPattern("/files/*rest")
        let result = pattern.match("/files/docs/readme.txt")
        #expect(result?["rest"] == "docs/readme.txt")
    }

    @Test("test_pathPattern_namedWildcard_capturesEmptyForTrailingSlash")
    func test_pathPattern_namedWildcard_capturesEmptyForTrailingSlash() {
        let pattern = PathPattern("/files/*rest")
        let result = pattern.match("/files/")
        #expect(result?["rest"] == "")
    }

    @Test("test_pathPattern_wildcardWithPrefix_matchesCorrectly")
    func test_pathPattern_wildcardWithPrefix_matchesCorrectly() {
        let pattern = PathPattern("/api/v1/*")
        #expect(pattern.match("/api/v1/users") != nil)
        #expect(pattern.match("/api/v1/users/42") != nil)
        #expect(pattern.match("/api/v2/users") == nil)
    }

    @Test("test_pathPattern_wildcard_doesNotMatchDifferentPrefix")
    func test_pathPattern_wildcard_doesNotMatchDifferentPrefix() {
        let pattern = PathPattern("/files/*")
        #expect(pattern.match("/other/docs") == nil)
    }

    // MARK: - Router Integration

    @Test("test_router_wildcardRoute_matchesSubpaths")
    func test_router_wildcardRoute_matchesSubpaths() async throws {
        let router = Router {
            GET("/files/*path") { conn in
                let path = conn.params["path"] ?? ""
                return conn.respond(status: .ok, body: .string(path))
            }
        }
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/files/docs/readme.txt")
        let conn = Connection(request: request)
        let result = try await router.handle(conn)
        #expect(result.response.status == .ok)
        #expect(result.params["path"] == "docs/readme.txt")
    }
}

@Suite("Forward")
struct ForwardTests {

    private func makeConnection(
        method: HTTPRequest.Method = .get,
        path: String = "/"
    ) -> Connection {
        let request = HTTPRequest(
            method: method,
            scheme: "https",
            authority: "example.com",
            path: path
        )
        return Connection(request: request)
    }

    @Test("test_forward_delegatesToSubRouter")
    func test_forward_delegatesToSubRouter() async throws {
        let subRouter = Router {
            GET("/users") { conn in
                conn.respond(status: .ok, body: .string("users list"))
            }
        }
        let mainRouter = Router {
            GET("/health") { conn in conn.respond(status: .ok) }
            forward("/api", to: subRouter)
        }
        let result = try await mainRouter.handle(makeConnection(path: "/api/users"))
        #expect(result.response.status == .ok)
        if case .buffered(let data) = result.responseBody {
            #expect(String(data: data, encoding: .utf8) == "users list")
        } else {
            Issue.record("Expected .buffered responseBody")
        }
    }

    @Test("test_forward_stripsPrefix")
    func test_forward_stripsPrefix() async throws {
        let subRouter = Router {
            GET("/items/:id") { conn in
                conn.respond(status: .ok)
            }
        }
        let mainRouter = Router {
            forward("/api", to: subRouter)
        }
        let result = try await mainRouter.handle(makeConnection(path: "/api/items/42"))
        #expect(result.response.status == .ok)
        #expect(result.params["id"] == "42")
    }

    @Test("forward reaches the sub-router when the bare prefix carries a query string")
    func test_forward_barePrefixWithQuery_reachesSubRouter() async throws {
        let subRouter = Router {
            GET("/") { conn in conn.respond(status: .ok, body: .string(conn.request.path ?? "")) }
        }
        let mainRouter = Router {
            forward("/api", to: subRouter)
        }
        let result = try await mainRouter.handle(makeConnection(path: "/api?x=1"))
        #expect(result.isHalted)
        #expect(bodyText(result) == "/?x=1")
        #expect(result.request.path == "/api?x=1")
    }

    @Test("forward accepts a prefix with a path parameter")
    func test_forward_parameterPrefix_reachesSubRouter() async throws {
        let subRouter = Router {
            GET("/members") { conn in conn.respond(status: .ok, body: .string(conn.params["org"] ?? "")) }
        }
        let mainRouter = Router {
            forward("/orgs/:org", to: subRouter)
        }
        let result = try await mainRouter.handle(makeConnection(path: "/orgs/acme/members?page=2"))
        #expect(result.isHalted)
        #expect(bodyText(result) == "acme")
    }

    @Test("Scopes contribute their segments to the forward's mount point")
    func scopedForward() async throws {
        let catalog = Router {
            GET("/items") { conn in conn.respond(status: .ok, body: .string(conn.request.path ?? "")) }
        }
        let mounted = forward("/catalog", to: catalog)
        let router = Router {
            mounted
            scope("/v1", through: []) { scope("/:tenant") { mounted } }
        }
        for path in ["/catalog/items?page=1", "/v1/acme/catalog/items?page=1"] {
            let response = try await router.handle(makeConnection(path: path))
            #expect(response.response.status == .ok)
            #expect(bodyText(response) == "/items?page=1")
            #expect(response.request.path == path)
        }
    }

    private func bodyText(_ conn: Connection) -> String? {
        guard case .buffered(let data) = conn.responseBody else { return nil }
        return String(decoding: data, as: UTF8.self)
    }
}
