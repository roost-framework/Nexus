import Foundation

// MARK: - Lifecycle Hooks

extension Connection {

    /// Registers a callback to be invoked just before the response is sent.
    ///
    /// Callbacks are invoked in reverse registration order (LIFO) — the last
    /// registered callback runs first, mirroring Elixir Plug's
    /// `register_before_send` semantics.
    ///
    /// - Parameter callback: A function that may inspect or modify the
    ///   connection's response fields.
    /// - Returns: A new connection with the callback registered.
    public func registerBeforeSend(
        _ callback: @escaping @Sendable (Connection) -> Connection
    ) -> Connection {
        var copy = self
        copy.beforeSend.append(callback)
        return copy
    }

    /// Registers an asynchronous callback to be invoked just before the
    /// response is sent, for work that waits on I/O, such as saving the
    /// session to a ``SessionStore``.
    ///
    /// Asynchronous callbacks run after the synchronous ones, the last
    /// registered first. An error thrown by one fails the request: the
    /// Hummingbird adapter answers 500.
    ///
    /// - Parameter callback: A function that may inspect or modify the
    ///   connection's response fields.
    /// - Returns: A new connection with the callback registered.
    public func registerBeforeSend(
        _ callback: @escaping @Sendable (Connection) async throws -> Connection
    ) -> Connection {
        var copy = self
        copy.asyncBeforeSend.append(callback)
        return copy
    }

    /// Executes the synchronous ``beforeSend`` callbacks in LIFO order and
    /// returns the resulting connection with that list cleared.
    ///
    /// Asynchronous callbacks are left for ``runAllBeforeSend()``, which a
    /// server adapter calls in place of this method. An adapter that calls
    /// this one alone skips them: a server-side session is neither saved nor
    /// deleted, and uploads that ``bodyParser(_:)`` streamed to a directory of
    /// its own are not removed.
    ///
    /// - Returns: The connection after the synchronous callbacks have been applied.
    public func runBeforeSend() -> Connection {
        var result = self
        result.beforeSend = []
        for callback in beforeSend.reversed() {
            result = callback(result)
        }
        return result
    }

    /// Executes every before-send callback: the synchronous ones, then the
    /// asynchronous ones, each list in LIFO order. Each callback runs once.
    ///
    /// The server adapter must call this method before serializing the
    /// response.
    ///
    /// - Returns: The connection after all callbacks have been applied.
    /// - Throws: The first error thrown by an asynchronous callback.
    public func runAllBeforeSend() async throws -> Connection {
        var result = runBeforeSend()
        result.asyncBeforeSend = []
        for callback in asyncBeforeSend.reversed() {
            result = try await callback(result)
        }
        // Last, so that the callbacks see the body and connection as sent.
        let callbacks = Array(result.beforeChunk.reversed())
        result.beforeChunk = []
        if !callbacks.isEmpty {
            let sent = result
            result.responseBody = result.responseBody.beforeEachChunk { chunk in
                for callback in callbacks { try await callback(sent, chunk) }
            }
        }
        return result
    }

    /// Registers a callback that runs before each chunk of a streamed
    /// response body is written, as `register_before_chunk` does in Plug.
    ///
    /// It receives the connection as sent, after every before-send callback,
    /// and the chunk. Callbacks run the last registered first. A
    /// `.buffered` body is sent whole, not in chunks, and calls none.
    /// Throwing aborts the response, as a failing stream does.
    ///
    /// ```swift
    /// conn.registerBeforeChunk { conn, chunk in
    ///     metrics.recordBytes(chunk.count, route: conn.requestPath)
    /// }
    /// ```
    ///
    /// ``runAllBeforeSend()`` puts the callbacks around the body, so they
    /// need an adapter that calls it.
    ///
    /// - Parameter callback: Called with the connection and the chunk.
    /// - Returns: A connection with the callback registered.
    public func registerBeforeChunk(
        _ callback: @escaping @Sendable (Connection, Data) async throws -> Void
    ) -> Connection {
        var copy = self
        copy.beforeChunk.append(callback)
        return copy
    }
}

extension ResponseBody {
    /// The same body, calling `observe` before each chunk is written.
    fileprivate func beforeEachChunk(_ observe: @escaping @Sendable (Data) async throws -> Void) -> ResponseBody {
        switch self {
        case .empty, .buffered:
            return self
        case .stream(let stream):
            return .producer { writer in
                for try await chunk in stream {
                    try await observe(chunk)
                    try await writer.write(chunk)
                }
            }
        case .producer(let produce):
            return .producer { writer in
                var observed: any ResponseBodyWriter = ObservedWriter(base: writer, observe: observe)
                defer { if let observed = observed as? ObservedWriter { writer = observed.base } }
                try await produce(&observed)
            }
        }
    }
}

/// A writer that calls `observe` before passing each chunk on.
private struct ObservedWriter: ResponseBodyWriter {
    var base: any ResponseBodyWriter
    let observe: @Sendable (Data) async throws -> Void

    mutating func write(_ data: Data) async throws {
        try await observe(data)
        try await base.write(data)
    }
}
