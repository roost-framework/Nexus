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
        return result
    }
}
