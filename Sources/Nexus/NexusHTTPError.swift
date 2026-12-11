import HTTPTypes

/// An error representing an intentional HTTP response.
///
/// Throw this from a handler when you want to signal an HTTP error status
/// without manually building a halted response. The ``rescueErrors(_:)``
/// plug wrapper catches these and converts them to halted connections.
///
/// ```swift
/// GET("/users/:id") { conn in
///     guard let user = try await findUser(conn.params["id"]) else {
///         throw NexusHTTPError(.notFound, message: "User not found")
///     }
///     return try conn.json(value: user)
/// }
/// ```
public struct NexusHTTPError: Error, Sendable {

    /// The HTTP status code for the response.
    public let status: HTTPResponse.Status

    /// A human-readable error message included in the response body.
    public let message: String

    /// Creates an HTTP error with the given status and message.
    ///
    /// - Parameters:
    ///   - status: The HTTP status code (e.g., `.notFound`, `.badRequest`).
    ///   - message: An optional message for the response body. Defaults to empty.
    public init(_ status: HTTPResponse.Status, message: String = "") {
        self.status = status
        self.message = message
    }
}

extension NexusHTTPError: HTTPStatusError {}

/// An error that names the HTTP status of its response, as an
/// implementation of `Plug.Exception` does in Plug.
///
/// Conform the errors of your domain to it, and ``rescueErrors(_:)``, the
/// server adapter, ``debugger(_:style:)`` and ``telemetry(_:prefix:)`` answer
/// a request that fails with one with its status, in place of 500:
///
/// ```swift
/// struct RecordNotFound: HTTPStatusError {
///     let table: String
///     var status: HTTPResponse.Status { .notFound }
/// }
/// ```
///
/// The response body is ``message``, empty unless you give one, so that
/// nothing an error carries reaches the client by accident.
public protocol HTTPStatusError: Error {
    /// The status of the response.
    var status: HTTPResponse.Status { get }

    /// The response body. Defaults to empty.
    var message: String { get }
}

extension HTTPStatusError {
    /// An empty body.
    public var message: String { "" }
}

/// Wraps a plug (or pipeline) so that any ``HTTPStatusError``, such as a
/// ``NexusHTTPError``, thrown inside is caught and converted to a halted
/// response with its status and message.
///
/// Other errors pass through to the server adapter's
/// generic 500 handler, preserving the ADR-004 contract. The response is
/// built from the connection the failing plug received (see
/// ``PipelineError``), so headers and before-send hooks set by earlier plugs
/// are preserved, whether those plugs sit outside or inside the wrapped
/// pipeline.
///
/// ```swift
/// let app = rescueErrors(pipeline([logger, auth, router]))
/// let adapter = NexusHummingbirdAdapter(plug: app)
/// ```
///
/// - Parameter plug: The plug or pipeline to wrap.
/// - Returns: A plug that catches an `HTTPStatusError` and halts gracefully.
public func rescueErrors(_ plug: @escaping Plug) -> Plug {
    { conn in
        do {
            return try await plug(conn)
        } catch {
            let (failed, cause) = PipelineError.unwrap(error, fallback: conn)
            guard let httpError = cause as? any HTTPStatusError else { throw error }
            var copy = failed
            copy.response.status = httpError.status
            copy.responseBody = httpError.message.isEmpty
                ? .empty
                : .string(httpError.message)
            copy.isHalted = true
            return copy
        }
    }
}
