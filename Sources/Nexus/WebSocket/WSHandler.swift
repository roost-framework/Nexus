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
/// is open, from any task. Throwing closes the connection.
///
/// This is the equivalent of `init/1` in Elixir's `WebSock`.
///
/// ```swift
/// let open: WSOpenHandler = { ws in
///     await presence.join(ws.id)
///     try await ws.send(.text("welcome"))
/// }
/// ```
///
/// > Important: To send messages the client did not ask for, use a
/// > ``WSPushHandler``. Keeping connections and awaiting `send` on each of
/// > them in turn lets one client that stops reading hold back all the
/// > others.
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
///     await presence.leave(ws.id)
/// }
/// ```
public typealias WSCloseHandler = @Sendable (WSConnection) async -> Void

/// A function that runs for as long as a WebSocket connection is open and
/// sends it the messages the client did not ask for.
///
/// It starts after the ``WSOpenHandler``, next to the message loop, and is
/// cancelled when the connection ends. When it returns, the server closes
/// the connection: it has nothing more to send. When it throws, the server
/// logs the error and closes the connection.
///
/// ```swift
/// let push: WSPushHandler = { ws in
///     for await message in await hub.subscribe("room:lobby", as: ws.id) {
///         try await ws.send(message)
///     }
/// }
/// ```
public typealias WSPushHandler = @Sendable (WSConnection) async throws -> Void
