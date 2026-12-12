import Foundation
import HTTPTypes

/// Configuration for the static file serving plug.
public struct StaticFilesConfig: Sendable {

    /// The URL path prefix to match (e.g. `"/static"`).
    public var at: String

    /// The filesystem directory to serve files from.
    ///
    /// Resolved to an absolute path at initialization time to avoid
    /// sensitivity to working directory changes after app startup.
    public var from: String

    /// When set, only files with these extensions are served.
    /// Other extensions pass through to downstream plugs.
    public var only: Set<String>?

    /// When set, files with these extensions are never served.
    /// They pass through to downstream plugs.
    public var except: Set<String>?

    /// When set, only requests whose first path segment after ``at`` is one
    /// of these are served, like the `only` option of `Plug.Static`. Any
    /// other request passes through untouched, without a look at the disk.
    /// Segments are compared as they appear in the URL, percent-encoded.
    ///
    /// Use it when serving from `"/"`, so that only the listed directories
    /// and files are ever looked up: `["assets", "images", "robots.txt"]`.
    public var onlyPaths: Set<String>?

    /// When set, requests whose first path segment after ``at`` starts with
    /// one of these are served as well, like the `only_matching` option of
    /// `Plug.Static`: `["favicon"]` serves `favicon-3f2a1c.ico`.
    public var onlyPathPrefixes: [String]?

    /// The number of bytes per stream chunk, forwarded to
    /// ``Connection/sendFile(path:contentType:offset:length:chunkSize:)``.
    public var chunkSize: Int

    /// Whether to serve `<file>.gz` in place of a file when it exists and
    /// the client accepts `gzip`.
    public var gzip: Bool

    /// Whether to serve `<file>.br` in place of a file when it exists and
    /// the client accepts `br`. Preferred over ``gzip`` at equal client quality.
    public var brotli: Bool

    /// The `Cache-Control` sent with a file that carries an `ETag`: the
    /// client keeps the file and revalidates it, getting a 304 when it has
    /// not changed.
    public var cacheControlForETags: String

    /// The `Cache-Control` sent when the query string starts with `vsn=`.
    /// Such a URL names one version of a file, so it is sent without an
    /// `ETag` and may be cached for good.
    public var cacheControlForVsnRequests: String

    /// Extra response headers for every file served, such as
    /// `Access-Control-Allow-Origin` for fonts loaded from another origin.
    public var headers: HTTPFields

    /// Creates a static files configuration.
    ///
    /// - Parameters:
    ///   - at: The URL path prefix to match (e.g. `"/static"`).
    ///   - from: The filesystem directory to serve from. Resolved to an
    ///     absolute path immediately.
    ///   - only: An optional allowlist of file extensions. Defaults to `nil`.
    ///   - except: An optional denylist of file extensions. Defaults to `nil`.
    ///   - onlyPaths: The first path segments served, if not all. Defaults to `nil`.
    ///   - onlyPathPrefixes: Prefixes of first path segments served as well.
    ///     Defaults to `nil`.
    ///   - chunkSize: Bytes per stream chunk. Defaults to 65 536.
    ///   - gzip: Serve precompressed `.gz` files. Defaults to `false`.
    ///   - brotli: Serve precompressed `.br` files. Defaults to `false`.
    ///   - cacheControlForETags: `Cache-Control` for files validated by
    ///     `ETag`. Defaults to `"public"`.
    ///   - cacheControlForVsnRequests: `Cache-Control` for `?vsn=` requests.
    ///     Defaults to `"public, max-age=31536000"`.
    ///   - headers: Extra response headers for served files. Defaults to none.
    public init(
        at: String,
        from: String,
        only: Set<String>? = nil,
        except: Set<String>? = nil,
        onlyPaths: Set<String>? = nil,
        onlyPathPrefixes: [String]? = nil,
        chunkSize: Int = 65_536,
        gzip: Bool = false,
        brotli: Bool = false,
        cacheControlForETags: String = "public",
        cacheControlForVsnRequests: String = "public, max-age=31536000",
        headers: HTTPFields = [:]
    ) {
        // Normalize: strip trailing slash from prefix
        self.at = at.hasSuffix("/") ? String(at.dropLast()) : at
        // Resolve to absolute path at config time
        let url = URL(fileURLWithPath: from).standardized
        self.from = url.path
        self.only = only
        self.except = except
        self.onlyPaths = onlyPaths
        self.onlyPathPrefixes = onlyPathPrefixes
        self.chunkSize = chunkSize
        self.gzip = gzip
        self.brotli = brotli
        self.cacheControlForETags = cacheControlForETags
        self.cacheControlForVsnRequests = cacheControlForVsnRequests
        self.headers = headers
    }
}

/// A plug that serves static files from a directory.
///
/// Maps a URL prefix to a filesystem directory and streams matching
/// files. This is the Nexus equivalent of Elixir's `Plug.Static`.
///
/// Only responds to GET and HEAD requests. Other methods pass through.
/// When a file is not found, sets 404 status **without halting**, so
/// downstream plugs (e.g. a router) can handle the path. Directories and
/// hidden paths (any segment starting with a dot, such as `.env` or
/// `.git/config`) are treated as not found; `.well-known` is the exception.
///
/// ```swift
/// let app = pipeline([
///     staticFiles(StaticFilesConfig(at: "/static", from: "./priv/static")),
///     router
/// ])
/// ```
///
/// - Parameter config: The static files configuration.
/// - Returns: A plug that serves static files.
public func staticFiles(_ config: StaticFilesConfig) -> Plug {
    { conn in
        // Only serve GET and HEAD
        guard conn.request.method == .get || conn.request.method == .head else {
            return conn
        }

        let fullPath = conn.request.path ?? "/"
        let requestPath = String(fullPath.split(separator: "?", maxSplits: 1).first ?? Substring(fullPath))

        // Must match the URL prefix
        let prefix = config.at
        guard requestPath == prefix || requestPath.hasPrefix(prefix + "/") else {
            return conn
        }

        // Strip prefix to get the relative path
        let relativePath: String
        if requestPath == prefix {
            // Requesting the prefix itself with no file — pass through
            return conn
        } else {
            relativePath = String(requestPath.dropFirst(prefix.count + 1))
        }

        // Reject empty relative paths
        guard !relativePath.isEmpty else {
            return conn
        }

        // Path filters: anything else is not ours to look up.
        if config.onlyPaths != nil || config.onlyPathPrefixes != nil {
            let first = relativePath.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
            let listed = config.onlyPaths?.contains(first) ?? false
            let prefixed = config.onlyPathPrefixes?.contains { first.hasPrefix($0) } ?? false
            guard listed || prefixed else { return conn }
        }

        // Decode each segment, as Plug.Static does. A segment that is `..` or
        // decodes to a separator or a NUL byte could reach another file.
        func refuse(_ status: HTTPResponse.Status) -> Connection {
            var copy = conn
            copy.response.status = status
            copy.responseBody = .string(status.reasonPhrase)
            copy.isHalted = true
            return copy
        }
        var segments: [String] = []
        for raw in relativePath.split(separator: "/", omittingEmptySubsequences: true) {
            guard let segment = raw.removingPercentEncoding else { return refuse(.badRequest) }
            guard segment != "..", !segment.contains(where: { "/\\\0".contains($0) }) else {
                return refuse(.forbidden)
            }
            segments.append(segment)
        }
        let decodedPath = segments.joined(separator: "/")

        // Extension filtering
        let ext = (decodedPath as NSString).pathExtension.lowercased()
        if let only = config.only, !only.contains(ext) {
            var copy = conn
            copy.response.status = .notFound
            copy.responseBody = .string("Not Found")
            return copy
        }
        if let except = config.except, except.contains(ext) {
            var copy = conn
            copy.response.status = .notFound
            copy.responseBody = .string("Not Found")
            return copy
        }

        // Resolve the full filesystem path
        let fileURL = URL(fileURLWithPath: config.from)
            .appendingPathComponent(decodedPath)
            .standardized
        let filePath = fileURL.path

        // Defense in depth: verify resolved path is still under the root
        let resolvedRoot = URL(fileURLWithPath: config.from).standardized.path
        guard filePath.hasPrefix(resolvedRoot) else {
            var copy = conn
            copy.response.status = .forbidden
            copy.responseBody = .string("Forbidden")
            copy.isHalted = true
            return copy
        }

        // Hidden paths (`.env`, `.git/…`) are never served; `.well-known` is
        // the one dot-directory meant to be public (RFC 8615).
        // ponytail: no opt-out, add a config flag if another dot path must be served.
        let isHidden = segments.contains { $0.hasPrefix(".") && $0 != ".well-known" }

        // Check that a regular, visible file exists
        var isDirectory: ObjCBool = false
        guard !isHidden,
            FileManager.default.fileExists(atPath: filePath, isDirectory: &isDirectory),
            !isDirectory.boolValue
        else {
            // 404 without halting — let downstream plugs handle it
            var copy = conn
            copy.response.status = .notFound
            copy.responseBody = .string("Not Found")
            return copy
        }

        var served = conn
        var range = conn.request.headerFields[.range]

        // A precompressed sibling replaces the file for a client that accepts
        // its encoding. Byte ranges address the file itself, so they skip it.
        let encodings = (config.brotli ? [("br", ".br")] : []) + (config.gzip ? [("gzip", ".gz")] : [])
        var servedPath = filePath
        if !encodings.isEmpty {
            served = served.varying(on: "Accept-Encoding")
        }
        if range == nil, let accepted = conn.request.headerFields[.acceptEncoding] {
            for (encoding, suffix) in HTTPPreference.preferredEncodings(accepted, from: encodings, name: { $0.0 }) {
                var isCompressedDirectory: ObjCBool = false
                guard FileManager.default.fileExists(atPath: filePath + suffix, isDirectory: &isCompressedDirectory),
                    !isCompressedDirectory.boolValue
                else { continue }
                servedPath = filePath + suffix
                served.response.headerFields[.contentEncoding] = encoding
                break
            }
        }

        let attributes = try FileManager.default.attributesOfItem(atPath: servedPath)
        let size = (attributes[.size] as? NSNumber)?.intValue ?? 0

        // A `?vsn=` URL names one version of the file and is cached outright;
        // anything else is revalidated against an ETag of its size and date.
        if conn.queryString.hasPrefix("vsn=") {
            served.response.headerFields[.cacheControl] = config.cacheControlForVsnRequests
        } else {
            let modified = (attributes[.modificationDate] as? Date)?.timeIntervalSince1970 ?? 0
            let etag = "\"\(String(size, radix: 16))-\(String(Int(modified * 1_000_000), radix: 16))\""
            served.response.headerFields[.cacheControl] = config.cacheControlForETags
            served.response.headerFields[.eTag] = etag
            if conn.ifNoneMatch(matches: etag) {
                served.response.status = .notModified
                served.responseBody = .empty
                served.isHalted = true
                return served
            }
        }
        served.response.headerFields[.acceptRanges] = "bytes"
        for field in config.headers {
            served.response.headerFields[field.name] = field.value
        }

        // This plug supplies an ETag as its strong validator. A date or weak tag cannot resume a download.
        if let validator = conn.request.headerFields[.ifRange],
            !validator.hasPrefix("\"") || validator != served.response.headerFields[.eTag]
        {
            range = nil
        }

        var status = HTTPResponse.Status.ok
        var offset = 0
        var length: Int?
        switch range.flatMap({ ByteRange($0, size: size) }) {
        case .unsatisfiable:
            served.response.status = .rangeNotSatisfiable
            served.response.headerFields[.contentRange] = "bytes */\(size)"
            served.responseBody = .empty
            served.isHalted = true
            return served
        case .slice(let first, let last) where first > 0 || last < size - 1:
            status = .partialContent
            offset = first
            length = last - first + 1
            served.response.headerFields[.contentRange] = "bytes \(first)-\(last)/\(size)"
        default:
            break
        }

        var result = try served.sendFile(
            path: servedPath,
            contentType: mimeType(forExtension: (filePath as NSString).pathExtension),
            offset: UInt64(offset),
            length: length,
            chunkSize: config.chunkSize
        )
        result.response.status = status

        // HEAD: keep headers but clear the body
        if conn.request.method == .head {
            result.responseBody = .empty
        }
        return result
    }
}

extension Connection {
    /// Whether the request's `If-None-Match` names `etag`, so the client's
    /// copy is still good and a 304 can be sent.
    func ifNoneMatch(matches etag: String) -> Bool {
        (request.headerFields[.ifNoneMatch] ?? "").split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .contains { $0 == "*" || $0 == etag || $0 == "W/" + etag }
    }
}

/// One `Range: bytes=` request against a file of a known size. Anything it
/// cannot read (another unit, several ranges, a malformed or reversed range)
/// is `nil`, and the whole file is served, as `Plug.Static` does.
private enum ByteRange {
    case slice(first: Int, last: Int)
    case unsatisfiable

    init?(_ header: String, size: Int) {
        guard header.hasPrefix("bytes="), !header.contains(",") else { return nil }
        let bounds = header.dropFirst(6).split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false)
        guard bounds.count == 2 else { return nil }
        func number(_ text: Substring) -> Int? {
            text.utf8.allSatisfy { (48...57).contains($0) } ? Int(text) : nil
        }

        if bounds[0].isEmpty {
            // `-N`: the last N bytes.
            guard let count = number(bounds[1]), count > 0 else { return nil }
            self = .slice(first: max(size - count, 0), last: size - 1)
            return
        }
        guard let first = number(bounds[0]) else { return nil }
        guard first < size else {
            self = .unsatisfiable
            return
        }
        if bounds[1].isEmpty {
            self = .slice(first: first, last: size - 1)
            return
        }
        guard let last = number(bounds[1]), last >= first else { return nil }
        self = .slice(first: first, last: min(last, size - 1))
    }
}
