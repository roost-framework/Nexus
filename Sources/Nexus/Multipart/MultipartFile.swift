import Foundation

/// A file extracted from a `multipart/form-data` request body.
///
/// Each file part has a ``filename`` from the `Content-Disposition` header,
/// an optional ``contentType`` from the part's `Content-Type` header,
/// and the raw file ``data``.
///
/// A file streamed to disk by ``bodyParser(_:)`` also has a ``path``, as
/// `Plug.Upload` does. It is deleted at the end of the request: move or copy
/// it to keep it.
public struct MultipartFile: Sendable, Equatable {

    /// The original filename from the `Content-Disposition` header.
    ///
    /// Chosen by the client: never use it as a path as it is.
    public let filename: String

    /// The MIME type from the part's `Content-Type` header, if present.
    public let contentType: String?

    /// Where the file was written, when ``bodyParser(_:)`` streamed it to
    /// disk; `nil` when the file is held in memory.
    public let path: String?

    private let bytes: Data

    /// The raw file data.
    ///
    /// For a file on disk, the file mapped into memory on each access: its
    /// pages are read as they are used. Empty when it cannot be read, as
    /// once the request is over and the file deleted. Prefer ``path`` to
    /// move or copy a large file.
    public var data: Data {
        guard let path else { return bytes }
        return (try? Data(contentsOf: URL(fileURLWithPath: path), options: .alwaysMapped)) ?? Data()
    }

    /// Creates a multipart file.
    ///
    /// - Parameters:
    ///   - filename: The original filename.
    ///   - contentType: The part's MIME type.
    ///   - data: The raw file bytes.
    public init(filename: String, contentType: String?, data: Data) {
        self.filename = filename
        self.contentType = contentType
        self.path = nil
        self.bytes = data
    }

    /// Creates a multipart file kept on disk.
    ///
    /// - Parameters:
    ///   - filename: The original filename.
    ///   - contentType: The part's MIME type.
    ///   - path: Where the file's bytes are.
    public init(filename: String, contentType: String?, path: String) {
        self.filename = filename
        self.contentType = contentType
        self.path = path
        self.bytes = Data()
    }
}
