import HTTPTypes

/// A plug that forces HTTPS and enables HSTS, like `Plug.SSL`.
///
/// A request that is not `"https"` is redirected to the same location over
/// HTTPS: 301 for `GET` and `HEAD`, 307 for every other method, so that the
/// client repeats the request with its method and body. The redirect drops
/// the port, because HSTS expects HTTPS on 443; pass `host` to choose another.
///
/// A request that is already `"https"` passes through with a
/// `Strict-Transport-Security` header, which tells the browser to never use
/// plain HTTP for this host again.
///
/// > Warning: A browser remembers HSTS for `expires` seconds and there is no
/// > practical way to take it back. Start with a short `expires`, or pass
/// > `hsts: false`, until HTTPS is known to work for every visitor.
///
/// ```swift
/// let app = pipeline([sslRedirect(excludePaths: ["/health"]), logger, router])
/// ```
///
/// Behind a proxy that terminates TLS, run ``rewriteOn(_:)`` first so the
/// scheme reflects the original request.
///
/// Without `host`, the redirect goes to the request's host, which the client
/// chooses, or the proxy with `rewriteOn(.forwardedHost)`. A host that is not
/// a host name or an IP address is answered 400 rather than copied into
/// `Location`. A cache in front of the application may still store a 301 to
/// another host it was sent, so pass `host` in production.
///
/// - Parameters:
///   - host: The host to redirect to. Defaults to the request's host.
///   - hsts: Whether HTTPS responses carry `Strict-Transport-Security`.
///     Defaults to `true`.
///   - expires: The HSTS lifetime in seconds. Defaults to one year.
///   - subdomains: Whether HSTS also covers subdomains. Defaults to `false`.
///   - preload: Whether to ask for inclusion in browsers' HSTS preload lists.
///     Defaults to `false`.
///   - excludeHosts: Hosts that are neither redirected nor given HSTS.
///     Defaults to `localhost` and `127.0.0.1`; a custom set replaces them.
///   - excludePaths: Request paths that are neither redirected nor given
///     HSTS, such as a health check called over plain HTTP.
/// - Returns: A plug that enforces HTTPS.
public func sslRedirect(
    host: String? = nil,
    hsts: Bool = true,
    expires: Int = 31_536_000,
    subdomains: Bool = false,
    preload: Bool = false,
    excludeHosts: Set<String> = ["localhost", "127.0.0.1"],
    excludePaths: Set<String> = []
) -> Plug {
    let hstsValue = "max-age=\(expires)" + (preload ? "; preload" : "") + (subdomains ? "; includeSubDomains" : "")
    return { conn in
        if let requestHost = conn.host, excludeHosts.contains(requestHost.lowercased()) { return conn }
        if excludePaths.contains(conn.requestPath) { return conn }

        var copy = conn
        guard conn.request.scheme != "https" else {
            if hsts { copy.response.headerFields[.strictTransportSecurity] = hstsValue }
            return copy
        }

        let requestHost = conn.host.map { $0.contains(":") ? "[\($0)]" : $0 }
        if host == nil, let requestHost = conn.host, !isHostNameOrAddress(requestHost) {
            return conn.respond(status: .badRequest, body: .string("Bad Request"))
        }
        let isSafe = conn.request.method == .get || conn.request.method == .head
        copy.response.status = isSafe ? .movedPermanently : .temporaryRedirect
        copy.response.headerFields[.location] = "https://\(host ?? requestHost ?? "localhost")\(conn.request.path ?? "/")"
        copy.responseBody = .empty
        copy.isHalted = true
        return copy
    }
}

/// Whether `host` is a host name, an IPv4 address or an IPv6 address without
/// its brackets: nothing that would change the meaning of a URL around it.
private func isHostNameOrAddress(_ host: String) -> Bool {
    !host.isEmpty
        && host.utf8.allSatisfy { byte in
            switch byte {
            case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
                UInt8(ascii: "0")...UInt8(ascii: "9"):
                true
            default:
                "-._:".utf8.contains(byte)
            }
        }
}
