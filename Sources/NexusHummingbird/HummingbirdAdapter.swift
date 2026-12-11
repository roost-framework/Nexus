#if !Hummingbird
#error("NexusHummingbird needs the Hummingbird package trait: remove `traits: []` from the Nexus dependency")
#endif

import Foundation
import Hummingbird
import HummingbirdCore
import Logging
import NIOCore
import Nexus

/// Bridges a Nexus plug pipeline to Hummingbird's request handling layer.
///
/// `NexusHummingbirdAdapter` converts an incoming `Request` from Hummingbird
/// into a Nexus ``Connection``, runs it through a ``Plug`` pipeline, and
/// converts the resulting ``Connection`` back into a Hummingbird `Response`.
///
/// The adapter implements Hummingbird's `HTTPResponder` protocol, making it
/// directly usable as the responder for an `Application`:
///
/// ```swift
/// let adapter = NexusHummingbirdAdapter(plug: pipeline([
///     logger,
///     authPlug,
///     router.handle,
/// ]))
/// let app = Application(responder: adapter)
/// try await app.runService()
/// ```
///
/// ## Error Handling (ADR-004)
///
/// - **Halted connections** (HTTP-level rejections): The adapter reads
///   `connection.response` and `connection.responseBody` and returns them
///   as a Hummingbird `Response`.
/// - **Thrown `HTTPStatusError`**, such as a `NexusHTTPError`: The adapter
///   responds with the error's status and message, as
///   ``Nexus/rescueErrors(_:)`` does. The response is
///   built from the connection the failing plug received, so headers and
///   before-send hooks set by earlier plugs still apply.
/// - **Any other thrown error** (infrastructure failure): The adapter logs it
///   at error level on the request logger and returns a bare
///   `500 Internal Server Error`.
public struct NexusHummingbirdAdapter: Sendable {

    private let plug: Plug
    private let maxRequestBodySize: Int
    private let maxStreamedMultipartSize: Int?

    /// Creates an adapter that wraps the given plug pipeline.
    ///
    /// - Parameters:
    ///   - plug: The root plug that handles every incoming request.
    ///   - maxRequestBodySize: Maximum number of bytes to buffer from the
    ///     request body. Defaults to 4 MB (4,194,304 bytes).
    ///   - streamMultipartUpTo: When set, a `multipart/form-data` body is not
    ///     buffered: it reaches the pipeline as a stream of at most this many
    ///     bytes, and ``Nexus/bodyParser(_:)`` writes its files to disk as
    ///     they arrive. Each request's files are deleted once it is over. A
    ///     longer body is answered 413. Defaults to `nil`: buffered, within
    ///     `maxRequestBodySize`.
    public init(plug: @escaping Plug, maxRequestBodySize: Int = 4_194_304, streamMultipartUpTo: Int? = nil) {
        // A thrown HTTPStatusError is an intentional HTTP response (ADR-004).
        self.plug = rescueErrors(plug)
        self.maxRequestBodySize = maxRequestBodySize
        self.maxStreamedMultipartSize = streamMultipartUpTo
    }
}

extension NexusHummingbirdAdapter {
    /// The request body as a Nexus stream, read as the pipeline asks for it.
    /// Past `limit` bytes it throws a 413.
    private static func stream(_ body: HummingbirdCore.RequestBody, limit: Int) -> AsyncThrowingStream<Data, any Error> {
        let reader = BodyReader(body.makeAsyncIterator(), limit: limit)
        return AsyncThrowingStream(unfolding: { try await reader.next() })
    }
}

/// Only the stream's consumer calls `next`, one call at a time.
private final class BodyReader: @unchecked Sendable {
    private var base: HummingbirdCore.RequestBody.AsyncIterator
    private var remaining: Int

    init(_ base: HummingbirdCore.RequestBody.AsyncIterator, limit: Int) {
        self.base = base
        self.remaining = limit
    }

    func next() async throws -> Data? {
        guard let buffer = try await base.next() else { return nil }
        remaining -= buffer.readableBytes
        guard remaining >= 0 else { throw NexusHTTPError(.contentTooLarge, message: "Payload Too Large") }
        return Data(buffer.readableBytesView)
    }
}

// MARK: - HTTPResponder

extension NexusHummingbirdAdapter: HTTPResponder {

    public typealias Context = NexusRequestContext

    /// Converts a Hummingbird request into a Nexus ``Connection``, runs it
    /// through the plug pipeline, and converts the result back into a
    /// Hummingbird response.
    ///
    /// The adapter populates ``Nexus/Connection/remoteIP`` from the NIO
    /// channel's remote address when available.
    ///
    /// - Parameters:
    ///   - request: The incoming Hummingbird request.
    ///   - context: The Hummingbird request context.
    /// - Returns: A Hummingbird `Response` built from the pipeline result.
    /// - Throws: Only if body collection exceeds ``maxRequestBodySize``.
    ///   Pipeline errors are logged and converted to 500 responses per ADR-004.
    public func respond(
        to request: Request,
        context: NexusRequestContext
    ) async throws -> Response {
        // 1. Convert Hummingbird Request → Nexus Connection
        let nexusRequestBody: Nexus.RequestBody
        var uploadDirectory: String?
        if let limit = maxStreamedMultipartSize,
            Connection(request: request.head).requestMediaType == "multipart/form-data"
        {
            nexusRequestBody = .stream(Self.stream(request.body, limit: limit))
            uploadDirectory = (NSTemporaryDirectory() as NSString)
                .appendingPathComponent("nexus-uploads-\(UUID().uuidString)")
        } else {
            let buffer = try await request.body.collect(upTo: maxRequestBodySize)
            nexusRequestBody = buffer.readableBytes > 0 ? .buffered(Data(buffer.readableBytesView)) : .empty
        }
        // Uploads end with the request, however it ends.
        defer { if let uploadDirectory { try? FileManager.default.removeItem(atPath: uploadDirectory) } }
        var connection = Connection(
            request: request.head,
            requestBody: nexusRequestBody
        )
        if let uploadDirectory {
            connection = connection.putPrivate(Connection.uploadDirectoryKey, value: uploadDirectory)
        }

        // 1b. Populate remote IP from the NIO channel
        if let ip = context.remoteAddress?.ipAddress, let port = context.remoteAddress?.port {
            connection = connection.putPrivate(Connection.peerDataKey, value: PeerData(address: ip, port: port))
        }
        if let ip = context.remoteAddress?.ipAddress {
            connection = connection.assign(key: Connection.remoteIPKey, value: ip)
        }

        // 2. Run the plug pipeline, catching infrastructure errors (ADR-004)
        let result: Connection
        do {
            result = try await plug(connection)
        } catch {
            // A cancelled request means the client went away, not that the server failed.
            if !(error is CancellationError) {
                context.logger.error(
                    "Unhandled error in Nexus pipeline",
                    metadata: ["error": "\(String(reflecting: PipelineError.unwrap(error, fallback: connection).error))"]
                )
            }
            return Response(status: .internalServerError)
        }

        // 3. Run lifecycle hooks before serializing the response (ADR-006)
        let finalResult: Connection
        do {
            finalResult = try await result.runAllBeforeSend()
        } catch {
            if !(error is CancellationError) {
                context.logger.error(
                    "Nexus before-send callback failed",
                    metadata: ["error": "\(String(reflecting: error))"]
                )
            }
            return Response(status: .internalServerError)
        }

        // 4. Convert Nexus Connection → Hummingbird Response
        let responseBody: HummingbirdCore.ResponseBody
        switch finalResult.responseBody {
        case .empty:
            responseBody = HummingbirdCore.ResponseBody()
        case .buffered(let data):
            responseBody = HummingbirdCore.ResponseBody(
                byteBuffer: ByteBuffer(bytes: data)
            )
        case .stream(let stream):
            responseBody = HummingbirdCore.ResponseBody(
                asyncSequence: stream.map { ByteBuffer(bytes: $0) }
            )
        case .producer(let produce):
            responseBody = HummingbirdCore.ResponseBody { transport in
                let sink = HummingbirdBodyWriter(base: transport)
                var writer: any Nexus.ResponseBodyWriter = sink
                try Task.checkCancellation()
                try await produce(&writer)
                try Task.checkCancellation()
                try await sink.base.finish(nil)
            }
        }

        var response = Response(
            status: finalResult.response.status,
            headers: finalResult.response.headerFields,
            body: responseBody
        )
        let status = finalResult.response.status.code
        if request.head.method == .head || status < 200 || [204, 205, 304].contains(status) {
            // Empty transport bodies must not replace representation metadata with a generated zero length.
            let contentLength: String?
            switch status {
            case ..<200, 204: contentLength = nil
            case 205: contentLength = "0"
            case 304: contentLength = finalResult.response.headerFields[.contentLength]
            default:
                contentLength = finalResult.response.headerFields[.contentLength] ?? response.headers[.contentLength]
            }
            response.body = .init()
            response.headers[.contentLength] = contentLength
            response.headers[.transferEncoding] = nil
        }
        return response
    }
}

/// Confined to the response task; the mutable Hummingbird writer never escapes it.
private final class HummingbirdBodyWriter: Nexus.ResponseBodyWriter {
    var base: any HummingbirdCore.ResponseBodyWriter

    init(base: any HummingbirdCore.ResponseBodyWriter) {
        self.base = base
    }

    func write(_ data: Data) async throws {
        try Task.checkCancellation()
        try await base.write(ByteBuffer(bytes: data))
        try Task.checkCancellation()
    }
}
