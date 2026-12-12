import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import HTTPTypes
import Nexus

extension TestConnection {

    /// Creates a new test connection that carries forward cookies from a
    /// previous response, simulating a browser's cookie jar.
    ///
    /// Applies each response's `Set-Cookie` headers to an independent cookie jar.
    /// Carries matching cookies until they expire or are deleted. An explicit
    /// `Cookie` header overrides the stored cookies by name for this request.
    ///
    /// ```swift
    /// // Login
    /// let loginConn = try await app(TestConnection.build(
    ///     method: .post, path: "/login",
    ///     body: .buffered(Data("user=admin&pass=secret".utf8))
    /// ))
    ///
    /// // Authenticated request with cookies carried forward
    /// let conn = try await app(TestConnection.recycle(loginConn, path: "/dashboard"))
    /// ```
    ///
    /// - Parameters:
    ///   - previous: The connection whose response cookies should be recycled.
    ///   - method: The HTTP method. Defaults to `.get`.
    ///   - path: The request path. Defaults to `"/"`.
    ///   - body: The request body. Defaults to `.empty`.
    ///   - headers: Request headers. Defaults to empty.
    ///   - scheme: The URL scheme. Defaults to `"https"`.
    ///   - authority: The host authority. Defaults to `"example.com"`.
    /// - Returns: A fresh connection with recycled cookies.
    public static func recycle(
        _ previous: Connection,
        method: HTTPRequest.Method = .get,
        path: String = "/",
        body: RequestBody = .empty,
        headers: HTTPFields = [:],
        scheme: String = "https",
        authority: String = "example.com"
    ) -> Connection {
        var next = build(method: method, path: path, body: body, headers: headers, scheme: scheme, authority: authority)
        guard let source = URL(string: previous.requestURL), let target = URL(string: next.requestURL),
            let jar = URLSessionConfiguration.ephemeral.httpCookieStorage
        else { return next }

        // Snapshot each step so two tests that recycle the same response can proceed independently.
        for cookie in previous.privateData[cookieJarKey] as? [HTTPCookie] ?? [] {
            jar.setCookie(cookie)
        }
        for field in previous.response.headerFields where field.name == .setCookie {
            let cookies = responseCookies(field.value, from: source)
            jar.setCookies(cookies, for: source, mainDocumentURL: source)
        }
        next.privateData[cookieJarKey] = jar.cookies
        let explicit = next.reqCookies
        let path = next.requestPath
        let now = Date()
        // FoundationNetworking on Linux filters by domain only.
        let matching = (jar.cookies(for: target) ?? []).filter { cookie in
            explicit[cookie.name] == nil && (!cookie.isSecure || target.scheme == "https")
                && (cookie.expiresDate ?? .distantFuture) > now
                && (path == cookie.path || path.hasPrefix(cookie.path.hasSuffix("/") ? cookie.path : cookie.path + "/"))
        }.sorted { $0.path.count == $1.path.count ? $0.name < $1.name : $0.path.count > $1.path.count }
        let pairs = matching.map { "\($0.name)=\($0.value)" }
            + explicit.sorted { $0.key < $1.key }.map { "\($0.key)=\($0.value)" }
        next.request.headerFields[.cookie] = pairs.isEmpty ? nil : pairs.joined(separator: "; ")
        return next
    }

    private static let cookieJarKey = "nexus.test.cookieJar"
}

private func responseCookies(_ header: String, from source: URL) -> [HTTPCookie] {
    let cookies = HTTPCookie.cookies(withResponseHeaderFields: ["Set-Cookie": header], for: source)
    #if canImport(FoundationNetworking)
    // FoundationNetworking defaults Path to "/" and ignores Max-Age on version-0 cookies.
    let attributes = header.split(separator: ";").dropFirst().compactMap { part -> (String, String)? in
        let pair = part.split(separator: "=", maxSplits: 1)
        guard pair.count == 2 else { return nil }
        return (pair[0].trimmingCharacters(in: .whitespaces).lowercased(), pair[1].trimmingCharacters(in: .whitespaces))
    }
    let path = attributes.last { $0.0 == "path" }?.1
    let age = attributes.last { $0.0 == "max-age" }.flatMap { Int($0.1) }
    return cookies.compactMap { cookie in
        guard var properties = cookie.properties else { return nil }
        // Its initializer reads Secure as a string, although properties returns a Bool.
        if cookie.isSecure { properties[.secure] = "TRUE" }
        if path?.hasPrefix("/") != true, let slash = source.path.lastIndex(of: "/") {
            properties[.path] = slash == source.path.startIndex ? "/" : String(source.path[..<slash])
        }
        if let age {
            properties[.maximumAge] = nil
            properties[.expires] = Date(timeIntervalSinceNow: Double(age))
        }
        return HTTPCookie(properties: properties)
    }
    #else
    return cookies
    #endif
}
