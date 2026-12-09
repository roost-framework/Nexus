/// A function that handles an incoming WebSocket message.
///
/// Called once per message for the lifetime of the connection. The handler
/// receives the ``WSConnection`` (with its assigns and ``WSConnection/send``
/// function) and the incoming ``WSMessage``.
///
/// ```swift
/// let echo: WSHandler = { ws, message in
///     if case .text(let text) = message {
///         try await ws.send(.text("Echo: \(text)"))
///     }
/// }
/// ```
public typealias WSHandler = @Sendable (WSConnection, WSMessage) async throws -> Void

/// A function that inspects the HTTP ``Connection`` before a WebSocket
/// upgrade and produces the initial ``WSConnection``.
///
/// Throw from this handler to reject the upgrade (the server adapter will
/// return an appropriate HTTP error). Use it to authorize the upgrade,
/// extract path parameters, or propagate assigns from the HTTP pipeline.
///
/// ```swift
/// let connect: WSConnectHandler = { conn in
///     guard let token = conn.assigns["auth_token"] as? String else {
///         throw NexusHTTPError(.unauthorized)
///     }
///     return WSConnection(assigns: conn.assigns, send: { _ in })
/// }
/// ```
public typealias WSConnectHandler = @Sendable (Connection) async throws -> WSConnection

/// A function called once when a WebSocket connection is established,
/// before its first message.
///
/// The ``WSConnection`` it receives can send for as long as the connection
/// is open, from any task. Keep it (in an actor of your own, for example) to
/// push messages the client did not ask for, and forget it in the
/// ``WSCloseHandler``. Throwing closes the connection.
///
/// This is the equivalent of `init/1` in Elixir's `WebSock`.
///
/// ```swift
/// let open: WSOpenHandler = { ws in
///     await room.join(ws)
///     try await ws.send(.text("welcome"))
/// }
/// ```
public typealias WSOpenHandler = @Sendable (WSConnection) async throws -> Void

/// A function called once when a WebSocket connection ends, whoever ended
/// it and for whatever reason, including an error thrown by the
/// ``WSOpenHandler``.
///
/// Use it to release what the connection held. Sending is no longer
/// possible. This is the equivalent of `terminate/2` in Elixir's `WebSock`.
///
/// ```swift
/// let close: WSCloseHandler = { ws in
///     await room.leave(ws)
/// }
/// ```
public typealias WSCloseHandler = @Sendable (WSConnection) async -> Void
