/// An error thrown by a plug, paired with the connection that plug received.
///
/// ``pipe(_:_:)`` (and so ``pipeline(_:)``) and the router wrap whatever a plug
/// throws. ``onError(_:handler:)``, ``rescueErrors(_:)``, ``debugger(_:style:)``
/// and the server adapter unwrap it, so they answer from the connection as it
/// was at the point of failure: response headers, assigns and before-send
/// hooks set by earlier plugs are kept.
///
/// This is the Nexus equivalent of `Plug.Conn.WrapperError`.
///
/// If you catch errors around a pipeline yourself, unwrap before matching on
/// the error type:
///
/// ```swift
/// do {
///     return try await app(conn)
/// } catch {
///     let (failed, cause) = PipelineError.unwrap(error, fallback: conn)
///     guard cause is DatabaseError else { throw error }
///     return failed.respond(status: .serviceUnavailable)
/// }
/// ```
public struct PipelineError: Error {

    /// The connection the failing plug received.
    public let connection: Connection

    /// The error the plug threw.
    public let underlying: any Error

    /// Splits a caught error into the connection to answer from and the error
    /// a plug threw.
    ///
    /// - Parameters:
    ///   - error: The caught error, wrapped or not.
    ///   - fallback: The connection to use when `error` is not wrapped.
    public static func unwrap(
        _ error: any Error,
        fallback: Connection
    ) -> (connection: Connection, error: any Error) {
        guard let wrapped = error as? PipelineError else { return (fallback, error) }
        return (wrapped.connection, wrapped.underlying)
    }

    /// Runs `plug` and wraps what it throws.
    ///
    /// An error that is already wrapped is rethrown as is: the innermost plug
    /// has seen the most of the pipeline. `CancellationError` is never wrapped,
    /// so cancellation checks keep working.
    package static func capturing(_ connection: Connection, _ plug: Plug) async throws -> Connection {
        do {
            return try await plug(connection)
        } catch let error as PipelineError {
            throw error
        } catch let error as CancellationError {
            throw error
        } catch {
            throw PipelineError(connection: connection, underlying: error)
        }
    }
}
