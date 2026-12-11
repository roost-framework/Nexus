import Foundation
import HTTPTypes

/// The set of content types the ``bodyParser(_:)`` plug will parse.
public enum BodyParserType: Sendable, Hashable {
    /// Parse `application/json` bodies into ``ParsedJSONKey``.
    case json
    /// Parse `application/x-www-form-urlencoded` bodies into ``BodyParamsKey``.
    case urlEncoded
    /// Parse `multipart/form-data` bodies into ``BodyParamsKey`` and ``UploadedFilesKey``.
    case multipart
}

/// Configuration for the ``bodyParser(_:)`` plug.
public struct BodyParserConfig: Sendable {

    /// Content types to parse. Defaults to all supported types.
    public var parsers: Set<BodyParserType>

    /// Maximum body size in bytes before the parser rejects with 413.
    /// Defaults to `nil` (no additional limit beyond the adapter's).
    ///
    /// A buffered body is already in memory when this is checked: what
    /// bounds memory is the adapter's limit, such as the `maxRequestBodySize`
    /// of `NexusHummingbirdAdapter`. A streamed body is read only up to this
    /// size.
    public var maxBodySize: Int?

    /// The content types that may go through unparsed. A request whose
    /// content type no parser handles and this list does not match is
    /// answered 415.
    ///
    /// An entry is a media type (`"text/plain"`), a whole type (`"text/*"`)
    /// or `"*/*"`. `nil`, the default, lets every content type through; an
    /// empty list lets none through, which is the default of `Plug.Parsers`.
    public var pass: [String]?

    /// Whether a body its parser cannot read (invalid JSON, a form that is
    /// not UTF-8, multipart without a boundary) is answered 400. Defaults to
    /// `false`: such a body passes through unparsed.
    public var rejectMalformed: Bool

    /// Creates a body parser configuration.
    ///
    /// - Parameters:
    ///   - parsers: The content types to parse. Defaults to JSON, URL-encoded, and multipart.
    ///   - maxBodySize: Optional size limit. Bodies exceeding this are rejected with 413.
    ///   - pass: The content types that may go through unparsed; any other
    ///     that no parser handles is rejected with 415. Defaults to `nil`,
    ///     which lets every content type through.
    ///   - rejectMalformed: Whether a body its parser cannot read is rejected
    ///     with 400. Defaults to `false`.
    public init(
        parsers: Set<BodyParserType> = [.json, .urlEncoded, .multipart],
        maxBodySize: Int? = nil,
        pass: [String]? = nil,
        rejectMalformed: Bool = false
    ) {
        self.parsers = parsers
        self.maxBodySize = maxBodySize
        self.pass = pass
        self.rejectMalformed = rejectMalformed
    }

    /// The behaviour of `Plug.Parsers`: 400 for a body that cannot be read,
    /// 415 for a content type that no parser handles and `pass` does not
    /// list, 413 over `maxBodySize`.
    ///
    /// ```swift
    /// let app = pipeline([bodyParser(.strict(pass: ["text/*"])), router.callAsFunction])
    /// ```
    ///
    /// - Parameters:
    ///   - parsers: The content types to parse. Defaults to JSON, URL-encoded, and multipart.
    ///   - maxBodySize: The size limit. Defaults to 8 MB, as in `Plug.Parsers`.
    ///   - pass: The content types that may go through unparsed. Defaults to none.
    /// - Returns: A strict configuration.
    public static func strict(
        parsers: Set<BodyParserType> = [.json, .urlEncoded, .multipart],
        maxBodySize: Int = 8_000_000,
        pass: [String] = []
    ) -> BodyParserConfig {
        BodyParserConfig(parsers: parsers, maxBodySize: maxBodySize, pass: pass, rejectMalformed: true)
    }
}

/// Creates a plug that automatically parses the request body based on
/// `Content-Type` and stores the result in typed assigns.
///
/// This is the Nexus equivalent of Elixir's `Plug.Parsers`. Add it
/// early in the pipeline so route handlers can read parsed data from
/// assigns without choosing a parser:
///
/// ```swift
/// let app = pipeline([
///     bodyParser(),
///     router.callAsFunction,
/// ])
///
/// POST("/submit") { conn in
///     let name = conn.bodyParams["name"]       // from form or multipart
///     let file = conn.uploadedFile("doc")       // from multipart
///     let json = conn.parsedJSON                // from JSON
///     // ...
/// }
/// ```
///
/// | Content-Type | Assigns populated |
/// |---|---|
/// | `application/json` | ``ParsedJSONKey`` |
/// | `application/x-www-form-urlencoded` | ``BodyParamsKey`` |
/// | `multipart/form-data` | ``BodyParamsKey`` + ``UploadedFilesKey`` |
///
/// - Parameter config: Parser configuration. Defaults to parsing all types.
/// - Returns: A plug that parses request bodies by Content-Type.
public func bodyParser(_ config: BodyParserConfig = .init()) -> Plug {
    { conn in
        // Only parse methods that typically carry a body
        let method = conn.request.method
        guard method == .post || method == .put || method == .patch || method == .delete else {
            return conn
        }

        let contentType = conn.request.headerFields[.contentType]
        let lowered = contentType?.lowercased()
        let mediaType = conn.requestMediaType
        let parser = config.parsers.first { $0.accepts(mediaType) }

        // A content type nobody handles is refused before the body is parsed,
        // and before a streamed body is read, unless the configuration lets
        // it pass. The adapter has already read a buffered body.
        if parser == nil, let lowered, let pass = config.pass, !isMediaType(lowered, listedIn: pass) {
            return conn.respond(status: .unsupportedMediaType, body: .string("Unsupported Media Type"))
        }

        // A streamed body is read here, once: multipart to disk, the others
        // into memory, where the connection keeps them for later readers.
        var conn = conn
        let data: Data
        switch conn.requestBody {
        case .empty:
            return conn
        case .buffered(let buffered):
            data = buffered
        case .stream(let stream):
            guard let parser else { return conn }
            if parser == .multipart {
                return try await parseStreamedMultipart(conn, stream, contentType: contentType, config: config)
            }
            guard let collected = try await collect(stream, limit: config.maxBodySize) else {
                return conn.respond(status: .contentTooLarge, body: .string("Payload Too Large"))
            }
            data = collected
            conn.requestBody = .buffered(collected)
        }

        // Check size limit
        if let maxSize = config.maxBodySize, data.count > maxSize {
            return conn.respond(
                status: .contentTooLarge,
                body: .string("Payload Too Large")
            )
        }

        // Don't re-parse if already parsed (idempotent)
        if conn[BodyParamsKey.self] != nil || conn[ParsedJSONKey.self] != nil {
            return conn
        }

        // An unreadable body passes through unparsed, or is refused when asked.
        let unreadable = config.rejectMalformed && !data.isEmpty
            ? conn.respond(status: .badRequest, body: .string("Bad Request"))
            : conn

        switch parser {
        case .json:
            guard let parsed = try? JSONSerialization.jsonObject(with: data) else { return unreadable }
            return conn.assign(ParsedJSONKey.self, value: JSONValue(parsed))

        case .urlEncoded:
            guard let body = String(data: data, encoding: .utf8) else { return unreadable }
            return conn.assign(BodyParamsKey.self, value: parseURLEncoded(body, decodePlus: true))

        case .multipart:
            guard let boundary = MultipartParser.extractBoundary(from: contentType ?? ""),
                let result = try? MultipartParser.parse(data: data, boundary: boundary)
            else { return unreadable }
            return conn
                .assign(BodyParamsKey.self, value: result.fields)
                .assign(UploadedFilesKey.self, value: result.files)

        case nil:
            return conn
        }
    }
}

extension BodyParserType {
    /// Whether this parser reads a body of `mediaType`, lowercased and
    /// without parameters.
    fileprivate func accepts(_ mediaType: String) -> Bool {
        switch self {
        case .json: isJSONMediaType(mediaType)
        case .urlEncoded: mediaType == "application/x-www-form-urlencoded"
        case .multipart: mediaType == "multipart/form-data"
        }
    }
}

/// Whether a `Content-Type` value matches one of the `pass` entries: the
/// exact media type, `type/*`, or `*/*`.
private func isMediaType(_ contentType: String, listedIn pass: [String]) -> Bool {
    let mediaType = contentType.split(separator: ";", maxSplits: 1).first.map {
        $0.trimmingCharacters(in: .whitespaces)
    } ?? ""
    let type = mediaType.split(separator: "/", maxSplits: 1).first.map(String.init) ?? ""
    return pass.contains { entry in
        let entry = entry.lowercased()
        return entry == "*/*" || entry == mediaType || entry == type + "/*"
    }
}

/// The whole stream, or `nil` once it passes `limit` bytes.
private func collect(_ stream: AsyncThrowingStream<Data, any Error>, limit: Int?) async throws -> Data? {
    var data = Data()
    for try await chunk in stream {
        data.append(chunk)
        if let limit, data.count > limit { return nil }
    }
    return data
}

/// Parses a streamed multipart body, writing its files to the directory the
/// adapter names, or to one of its own that is removed before the response
/// is sent. A body that cannot be read is refused: it cannot be handed on.
private func parseStreamedMultipart(
    _ conn: Connection,
    _ stream: AsyncThrowingStream<Data, any Error>,
    contentType: String?,
    config: BodyParserConfig
) async throws -> Connection {
    var conn = conn
    conn.requestBody = .empty
    guard let boundary = MultipartParser.extractBoundary(from: contentType ?? "") else {
        return conn.respond(status: .badRequest, body: .string("Bad Request"))
    }
    let given = conn.privateData[Connection.uploadDirectoryKey] as? String
    let directory = given ?? (NSTemporaryDirectory() as NSString).appendingPathComponent("nexus-uploads-\(UUID().uuidString)")
    do {
        let result = try await MultipartParser.parse(
            stream: stream, boundary: boundary, directory: directory, maxBodySize: config.maxBodySize)
        var parsed = conn
            .assign(BodyParamsKey.self, value: result.fields)
            .assign(UploadedFilesKey.self, value: result.files)
        if given == nil, !result.files.isEmpty {
            parsed = parsed.registerBeforeSend { (c: Connection) async throws -> Connection in
                try? FileManager.default.removeItem(atPath: directory)
                return c
            }
        }
        return parsed
    } catch {
        try? FileManager.default.removeItem(atPath: directory)
        switch error {
        case MultipartParser.StreamError.tooLarge:
            return conn.respond(status: .contentTooLarge, body: .string("Payload Too Large"))
        case MultipartParser.StreamError.malformed:
            return conn.respond(status: .badRequest, body: .string("Bad Request"))
        default:
            throw error
        }
    }
}
