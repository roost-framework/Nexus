import Foundation

/// Where sessions are kept when the session cookie holds only their id, the
/// equivalent of `Plug.Session.Store`.
///
/// Pass one as ``SessionConfig/store`` to keep the session on the server: it
/// can then grow past the 4 KB of a cookie, and ``Connection/clearSession(drop:)``
/// revokes it for every copy of the cookie. Implement it over Redis or a
/// database; ``MemorySessionStore`` keeps sessions in memory.
///
/// Errors thrown by the store fail the request.
public protocol SessionStore: Sendable {
    /// The session saved under `id`, or `nil` when there is none or it has
    /// expired.
    ///
    /// - Parameter id: The session's id, from its cookie.
    /// - Returns: The session's data, or `nil`.
    func load(id: String) async throws -> [String: String]?

    /// Saves `data` under `id`, replacing what was there.
    ///
    /// - Parameters:
    ///   - id: The session's id.
    ///   - data: The session's data.
    ///   - maxAge: How many seconds the session lives without being saved
    ///     again, or `nil` for no limit: ``SessionConfig/maxAge``.
    func save(id: String, data: [String: String], maxAge: Int?) async throws

    /// Deletes the session saved under `id`, if any.
    ///
    /// - Parameter id: The session's id.
    func delete(id: String) async throws
}

/// A ``SessionStore`` that keeps sessions in the memory of the process.
///
/// For development and tests: sessions are lost when the process stops and
/// are not shared between processes. An expired session is dropped only when
/// it is next read, so abandoned sessions stay in memory until the process
/// stops: every visitor without a cookie whose session is written adds one.
public actor MemorySessionStore: SessionStore {
    private var sessions: [String: (data: [String: String], expires: Date?)] = [:]

    /// Creates an empty store.
    public init() {}

    public func load(id: String) -> [String: String]? {
        guard let session = sessions[id] else { return nil }
        if let expires = session.expires, expires <= Date() {
            sessions[id] = nil
            return nil
        }
        return session.data
    }

    public func save(id: String, data: [String: String], maxAge: Int?) {
        sessions[id] = (data, maxAge.map { Date().addingTimeInterval(TimeInterval($0)) })
    }

    public func delete(id: String) {
        sessions[id] = nil
    }
}
