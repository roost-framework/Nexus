import Nexus

/// A WebSocket route that pairs a path pattern with upgrade and message
/// handlers.
///
/// Created via the ``WS(_:onUpgrade:onOpen:onMessage:onClose:push:)`` builder function.
/// WebSocket routes are registered separately from HTTP routes and handled
/// by the server adapter's WebSocket upgrade mechanism.
public struct WSRoute: Sendable {

    /// The raw path pattern string (e.g., `"/ws/echo"`, `"/ws/:room"`).
    public let path: String

    /// The parsed path pattern used for matching.
    let pattern: PathPattern

    /// Called during the HTTP upgrade handshake to authorize the upgrade
    /// and produce the initial ``WSConnection``.
    public let connectHandler: WSConnectHandler

    /// Called for each message received on the WebSocket connection.
    public let messageHandler: WSHandler

    /// Called once when the connection is established, before its first
    /// message.
    public let openHandler: WSOpenHandler?

    /// Called once when the connection ends.
    public let closeHandler: WSCloseHandler?

    /// Runs while the connection is open, to send what the client did not
    /// ask for.
    public let pushHandler: WSPushHandler?

    /// The host this route is limited to, lowercased, or `nil` when it
    /// matches every host. See ``host(_:_:)->[WSRoute]``.
    public internal(set) var host: String?

    /// Creates a WebSocket route.
    ///
    /// - Parameters:
    ///   - path: The path pattern to match for WebSocket upgrades.
    ///   - connectHandler: The handler that runs during the upgrade handshake.
    ///   - messageHandler: The handler that processes incoming messages.
    ///   - openHandler: The handler that runs once the connection is
    ///     established. Defaults to `nil`.
    ///   - closeHandler: The handler that runs once the connection has ended.
    ///     Defaults to `nil`.
    ///   - pushHandler: The handler that runs while the connection is open
    ///     and pushes messages to the client. Defaults to `nil`.
    public init(
        path: String,
        connectHandler: @escaping WSConnectHandler,
        messageHandler: @escaping WSHandler,
        openHandler: WSOpenHandler? = nil,
        closeHandler: WSCloseHandler? = nil,
        pushHandler: WSPushHandler? = nil
    ) {
        self.path = path
        self.pattern = PathPattern(path)
        self.connectHandler = connectHandler
        self.messageHandler = messageHandler
        self.openHandler = openHandler
        self.closeHandler = closeHandler
        self.pushHandler = pushHandler
    }

    /// Attempts to match the given request path against this route's pattern.
    ///
    /// - Parameter requestPath: The raw request path string.
    /// - Returns: A dictionary of extracted parameters if the path matches,
    ///   or `nil` if it does not.
    public func match(_ requestPath: String) -> [String: String]? {
        pattern.match(requestPath)
    }

    /// Whether this route accepts a request for `requestHost`: always when
    /// the route has no ``host``, otherwise when the host is the same or,
    /// for a host ending with a dot, starts with it.
    ///
    /// - Parameter requestHost: The request's host, without the port, as
    ///   ``Nexus/Connection/host`` gives it. Case is ignored.
    /// - Returns: `true` when the route applies to that host.
    public func matches(host requestHost: String?) -> Bool {
        hostAccepts(host, requestHost?.lowercased())
    }
}

/// Creates a WebSocket route that matches the given path.
///
/// The `onUpgrade` closure inspects the HTTP ``Connection`` (with all
/// assigns populated by upstream plugs) and returns a ``WSConnection``.
/// Throw to reject the upgrade.
///
/// The `onMessage` closure is called for each message received on the
/// established connection.
///
/// `onOpen` and `onClose` bracket the connection: `onOpen` runs once before
/// the first message, `onClose` once after the connection has ended.
///
/// `push` runs for as long as the connection is open, to send messages the
/// client did not ask for; the connection is closed when it returns.
///
/// ```swift
/// WS("/ws/echo") { conn in
///     WSConnection(assigns: conn.assigns, send: { _ in })
/// } onMessage: { ws, message in
///     if case .text(let text) = message {
///         try await ws.send(.text("Echo: \(text)"))
///     }
/// }
/// ```
///
/// - Parameters:
///   - path: The path pattern to match for WebSocket upgrades.
///   - onUpgrade: Called during the upgrade handshake with the HTTP connection.
///   - onOpen: Called once when the connection is established. Defaults to `nil`.
///   - onMessage: Called for each incoming WebSocket message.
///   - onClose: Called once when the connection has ended. Defaults to `nil`.
///   - push: Runs while the connection is open and sends messages to the
///     client. Defaults to `nil`.
/// - Returns: A ``WSRoute`` that can be registered with the server adapter.
public func WS(
    _ path: String,
    onUpgrade: @escaping WSConnectHandler,
    onOpen: WSOpenHandler? = nil,
    onMessage: @escaping WSHandler,
    onClose: WSCloseHandler? = nil,
    push: WSPushHandler? = nil
) -> WSRoute {
    WSRoute(
        path: path,
        connectHandler: onUpgrade,
        messageHandler: onMessage,
        openHandler: onOpen,
        closeHandler: onClose,
        pushHandler: push
    )
}
