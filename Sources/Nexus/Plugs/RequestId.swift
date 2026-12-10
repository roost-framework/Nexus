import Foundation
import HTTPTypes

/// A plug that gives each connection a request ID.
///
/// When the request already carries an ID in the `X-Request-Id` header, set
/// by a proxy or a calling service, and it is 20 to 200 bytes long, that ID
/// is kept so one request can be followed across services. Otherwise a new
/// one is generated.
///
/// Sets the `X-Request-Id` response header and stores the ID in
/// ``Connection/assigns`` under the key `"request_id"`.
///
/// ```swift
/// let app = pipeline([requestId(), logger, router])
/// ```
///
/// - Parameter generator: A closure that produces a unique ID string.
///   Defaults to `UUID().uuidString`.
/// - Parameter headerName: The request header to read an existing ID from,
///   and the response header to set. Defaults to `"X-Request-Id"`.
/// - Returns: A plug that assigns a request ID.
public func requestId(
    generator: @escaping @Sendable () -> String = { UUID().uuidString },
    headerName: String = "X-Request-Id"
) -> Plug {
    { conn in
        let field = HTTPField.Name(headerName)
        let inbound = field.flatMap { conn.request.headerFields[$0] }
        let id = inbound.flatMap { (20...200).contains($0.utf8.count) ? $0 : nil } ?? generator()
        var copy = conn
            .assign(RequestIdKey.self, value: id)
            .assign(key: "request_id", value: id)
        if let field {
            copy.response.headerFields[field] = id
        }
        return copy
    }
}
