// MARK: - Remote IP

extension Connection {

    /// The well-known assigns key where the remote IP address is stored.
    ///
    /// Server adapters populate this key during connection construction.
    /// A plug that reads proxy headers (e.g. `X-Forwarded-For`) can
    /// overwrite this key to reflect the true client IP.
    public static let remoteIPKey = "_nexus_remote_ip"

    /// The remote IP address of the client, if available.
    ///
    /// Populated by the server adapter (e.g., `NexusHummingbirdAdapter`).
    /// Returns `nil` when the adapter does not provide this information
    /// or in testing contexts where no real connection exists.
    ///
    /// To set the remote IP in tests, use
    /// `TestConnection.build(remoteIP: "127.0.0.1")`.
    public var remoteIP: String? {
        self[RemoteIPKey.self] ?? assigns[Self.remoteIPKey] as? String
    }
}

// MARK: - Peer

/// The other end of the client's socket, as the adapter saw it.
public struct PeerData: Sendable, Equatable {
    /// The peer's IP address.
    public var address: String
    /// The peer's port.
    public var port: Int

    /// Creates peer data.
    ///
    /// - Parameters:
    ///   - address: The peer's IP address.
    ///   - port: The peer's port.
    public init(address: String, port: Int) {
        self.address = address
        self.port = port
    }
}

extension Connection {

    /// The private data key where a server adapter stores ``peerData``.
    public static let peerDataKey = "nexus.peer"

    /// The other end of the socket, as `get_peer_data` gives it in Plug, or
    /// `nil` when the adapter does not know it.
    ///
    /// Unlike ``remoteIP``, which ``rewriteOn(_:)`` replaces with the address
    /// a proxy reports, this is always the socket's peer: behind a proxy,
    /// the proxy itself.
    public var peerData: PeerData? { privateData[Self.peerDataKey] as? PeerData }
}
