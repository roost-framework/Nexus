import Nexus

/// Limits a group of routes to one host, like the `:host` option of
/// `Plug.Router`.
///
/// `host` is either a full host, such as `"admin.example.com"`, or a prefix
/// ending with a dot, such as `"api."`, which matches every host that starts
/// with it. The comparison ignores case and the port.
///
/// ```swift
/// let router = Router {
///     host("api.") {
///         scope("/v1", through: [requireToken]) {
///             GET("/users", listUsers)
///         }
///     }
///     GET("/", homePage)   // every other host
/// }
/// ```
///
/// A request for another host does not see these routes at all: it falls
/// through to the routes that follow, and gets a 404 when none matches.
/// In nested `host` groups the innermost one applies.
///
/// - Parameters:
///   - host: The host, or a host prefix ending with a dot.
///   - routes: The routes to limit.
/// - Returns: The routes, limited to `host`.
public func host(
    _ host: String,
    @RouteBuilder _ routes: () -> [Route]
) -> [Route] {
    routes().map { route in
        Route(method: route.method, path: route.path, host: route.host ?? host, handler: route.handler)
    }
}

/// Limits WebSocket routes to one host, as ``host(_:_:)->[Route]``
/// does for HTTP routes.
///
/// ```swift
/// let sockets = host("api.") {
///     [WS("/socket", onUpgrade: authorize, onMessage: handle)]
/// }
/// let app = Application(responder: adapter, server: .nexusWebSocket(routes: sockets))
/// ```
///
/// A request for another host is not upgraded by these routes: it tries the
/// routes that follow.
///
/// - Parameters:
///   - host: The host, or a host prefix ending with a dot.
///   - routes: The WebSocket routes to limit.
/// - Returns: The routes, limited to `host`.
public func host(_ host: String, _ routes: () -> [WSRoute]) -> [WSRoute] {
    routes().map { route in
        var limited = route
        limited.host = route.host ?? host.lowercased()
        return limited
    }
}
