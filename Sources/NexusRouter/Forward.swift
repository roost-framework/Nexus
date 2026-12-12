import Nexus
import HTTPTypes

/// Delegates requests matching a path prefix to another router.
///
/// Strips the prefix from the request path before dispatching to the
/// target router, so the sub-router's routes are relative to the prefix.
///
/// ```swift
/// let apiRouter = Router {
///     GET("/users") { conn in conn.json(value: ["users": []]) }
/// }
/// let app = Router {
///     GET("/health") { conn in conn.respond(status: .ok) }
///     forward("/api", to: apiRouter)
/// }
/// // GET /api/users → dispatches to apiRouter's GET /users
/// ```
///
/// - Parameters:
///   - prefix: The path prefix to match and strip (e.g., `"/api"` or
///     `"/orgs/:org"`; parameters reach the sub-router through `conn.params`).
///   - router: The sub-router to delegate to.
/// - Returns: A route array entry that the ``RouteBuilder`` can accept.
public func forward(_ prefix: String, to router: Router) -> [Route] {
    let normalizedPrefix = prefix.hasSuffix("/")
        ? String(prefix.dropLast())
        : prefix

    let prefixSegmentCount = normalizedPrefix.split(separator: "/").count

    // The router only calls this handler once `prefix/*` has matched, so the
    // prefix is stripped by segment count. Comparing strings instead would miss
    // parameterised prefixes (`/orgs/:org`) and a bare prefix followed by a
    // query string (`/api?x=1`).
    let handler: Plug = { conn in
        let originalPath = conn.request.path ?? "/"
        let parts = originalPath.split(separator: "?", maxSplits: 1, omittingEmptySubsequences: false)
        var copy = conn
        let count = copy.privateData.removeValue(forKey: Route.wildcardPrefixCountKey) as? Int ?? prefixSegmentCount
        let rest = (parts.first ?? "").split(separator: "/").dropFirst(count)
        copy.request.path = "/" + rest.joined(separator: "/") + (parts.count > 1 ? "?" + parts[1] : "")

        let result = try await router.handle(copy)

        // Restore the original path on the result
        var final = result
        final.request.path = originalPath
        return final
    }

    // Use a wildcard route that matches the prefix itself and anything under it
    return [
        Route(method: .get, path: normalizedPrefix + "/*", handler: handler),
        Route(method: .post, path: normalizedPrefix + "/*", handler: handler),
        Route(method: .put, path: normalizedPrefix + "/*", handler: handler),
        Route(method: .delete, path: normalizedPrefix + "/*", handler: handler),
        Route(method: .patch, path: normalizedPrefix + "/*", handler: handler),
        Route(method: .head, path: normalizedPrefix + "/*", handler: handler),
        Route(method: .options, path: normalizedPrefix + "/*", handler: handler),
    ]
}
