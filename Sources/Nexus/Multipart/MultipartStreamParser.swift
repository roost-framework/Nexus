import Foundation

extension MultipartParser {

    /// Why a streamed multipart body was not read.
    enum StreamError: Error {
        /// The body is longer than the limit, or has too many parts or too
        /// much text.
        case tooLarge
        /// The body is truncated or not multipart.
        case malformed
    }

    /// The most bytes a part's header block may take.
    static let maxHeaderSize = 16 * 1_024

    /// The most parts a streamed body may have, files included, as in Go's
    /// `mime/multipart`. It also bounds the files written and the work done
    /// per byte received.
    static let maxParts = 1_000

    /// The most bytes of text fields a streamed body may hold, all fields
    /// together: they are kept in memory, unlike files.
    static let maxFieldsSize = 1_000_000

    /// Parses a streamed `multipart/form-data` body as it arrives, as
    /// `Plug.Parsers.MULTIPART` does: each file part is written to a new file
    /// in `directory`, created when the first file arrives, and only text
    /// fields are kept in memory.
    ///
    /// - Parameters:
    ///   - stream: The request body.
    ///   - boundary: The boundary from the `Content-Type` header.
    ///   - directory: Where to write files.
    ///   - maxBodySize: The most bytes to read, or `nil` for no limit.
    /// - Returns: The text fields, and the files with their ``MultipartFile/path``.
    /// - Throws: ``StreamError``, a file system error or the stream's error.
    ///   Files already written are left for the caller to remove.
    static func parse(
        stream: AsyncThrowingStream<Data, any Error>,
        boundary: String,
        directory: String,
        maxBodySize: Int?
    ) async throws -> MultipartParams {
        var parser = StreamParser(boundary: boundary, directory: directory)
        defer { parser.abandon() }
        var received = 0
        for try await chunk in stream {
            received += chunk.count
            if let maxBodySize, received > maxBodySize { throw StreamError.tooLarge }
            try parser.consume(chunk)
            if parser.isDone { break }
        }
        guard parser.isDone else { throw StreamError.malformed }
        return MultipartParams(fields: parser.fields, files: parser.files)
    }
}

/// The state of a streamed multipart body between two chunks.
private struct StreamParser {
    enum State {
        /// Before the first boundary.
        case preamble
        /// Right after a boundary: the end marker or the line break before headers.
        case afterBoundary
        case headers
        case body
        case done
    }

    /// Where the current part goes.
    enum Sink {
        case discard
        case field(name: String, data: Data)
        case file(name: String, filename: String, contentType: String?, path: String, handle: FileHandle)
    }

    let delimiter: Data
    let directory: String
    var state = State.preamble
    /// Bytes not processed yet. The body is read as if it started with a line
    /// break, so the first boundary is found like the others.
    var buffer = Data("\r\n".utf8)
    var sink = Sink.discard
    var fields: [String: String] = [:]
    var files: [String: MultipartFile] = [:]
    var directoryCreated = false
    var parts = 0
    var fieldBytes = 0

    init(boundary: String, directory: String) {
        delimiter = Data("\r\n--\(boundary)".utf8)
        self.directory = directory
    }

    var isDone: Bool {
        if case .done = state { return true }
        return false
    }

    mutating func consume(_ chunk: Data) throws {
        buffer.append(chunk)
        while try step() {}
    }

    /// Closes the file being written, if any, after a failure.
    mutating func abandon() {
        if case .file(_, _, _, _, let handle) = sink { try? handle.close() }
        sink = .discard
    }

    /// Advances by one state, or returns `false` when more bytes are needed.
    private mutating func step() throws -> Bool {
        switch state {
        case .preamble:
            guard let range = buffer.range(of: delimiter) else {
                keepTail()
                return false
            }
            drop(upTo: range.upperBound)
            state = .afterBoundary

        case .afterBoundary:
            if buffer.starts(with: Data("--".utf8)) {
                state = .done
                return false
            }
            guard let lineEnd = buffer.range(of: Data("\r\n".utf8)) else {
                guard buffer.count < 1_024 else { throw MultipartParser.StreamError.malformed }
                return false
            }
            // Only transport padding may follow a boundary on its line.
            guard buffer[buffer.startIndex..<lineEnd.lowerBound].allSatisfy({ $0 == 0x20 || $0 == 0x09 }) else {
                throw MultipartParser.StreamError.malformed
            }
            drop(upTo: lineEnd.upperBound)
            state = .headers

        case .headers:
            let headerBlock: Data
            if buffer.starts(with: Data("\r\n".utf8)) {
                headerBlock = Data()
                drop(upTo: buffer.startIndex + 2)
            } else if let end = buffer.range(of: Data("\r\n\r\n".utf8)) {
                headerBlock = Data(buffer[buffer.startIndex..<end.lowerBound])
                drop(upTo: end.upperBound)
            } else {
                guard buffer.count <= MultipartParser.maxHeaderSize else { throw MultipartParser.StreamError.malformed }
                return false
            }
            guard headerBlock.count <= MultipartParser.maxHeaderSize else { throw MultipartParser.StreamError.malformed }
            sink = try openSink(headerBlock)
            state = .body

        case .body:
            guard let range = buffer.range(of: delimiter) else {
                let keep = delimiter.count - 1
                if buffer.count > keep {
                    let end = buffer.endIndex - keep
                    try write(buffer[buffer.startIndex..<end])
                    drop(upTo: end)
                }
                return false
            }
            try write(buffer[buffer.startIndex..<range.lowerBound])
            drop(upTo: range.upperBound)
            try closeSink()
            state = .afterBoundary

        case .done:
            return false
        }
        return true
    }

    /// Keeps only the bytes that could be the start of a delimiter.
    private mutating func keepTail() {
        let keep = delimiter.count - 1
        if buffer.count > keep { drop(upTo: buffer.endIndex - keep) }
    }

    private mutating func drop(upTo index: Data.Index) {
        buffer = Data(buffer[index...])
    }

    private mutating func openSink(_ headerBlock: Data) throws -> Sink {
        parts += 1
        guard parts <= MultipartParser.maxParts else { throw MultipartParser.StreamError.tooLarge }
        guard let text = String(data: headerBlock, encoding: .utf8) else { return .discard }
        let headers = MultipartParser.parsePartHeaders(text)
        guard let disposition = headers["content-disposition"],
            let name = MultipartParser.extractParam(from: disposition, param: "name")
        else { return .discard }
        guard let filename = MultipartParser.extractParam(from: disposition, param: "filename") else {
            return .field(name: name, data: Data())
        }
        if !directoryCreated {
            // Only the server's user may read uploads, even in a shared /tmp.
            try FileManager.default.createDirectory(
                atPath: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            directoryCreated = true
        }
        // Never the client's name: it could be anything, `../` included.
        let path = directory + "/" + UUID().uuidString
        guard FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o600]),
            let handle = FileHandle(forWritingAtPath: path)
        else { throw CocoaError(.fileWriteUnknown) }
        let contentType = headers["content-type"]?.trimmingCharacters(in: .whitespaces)
        return .file(name: name, filename: filename, contentType: contentType, path: path, handle: handle)
    }

    private mutating func write(_ bytes: Data) throws {
        guard !bytes.isEmpty else { return }
        switch sink {
        case .discard:
            break
        case .field(let name, var data):
            fieldBytes += bytes.count
            guard fieldBytes <= MultipartParser.maxFieldsSize else { throw MultipartParser.StreamError.tooLarge }
            sink = .discard  // so the append does not copy the field
            data.append(bytes)
            sink = .field(name: name, data: data)
        case .file(_, _, _, _, let handle):
            try handle.write(contentsOf: bytes)
        }
    }

    private mutating func closeSink() throws {
        switch sink {
        case .discard:
            break
        case .field(let name, let data):
            if let value = String(data: data, encoding: .utf8) { fields[name] = value }
        case .file(let name, let filename, let contentType, let path, let handle):
            try handle.close()
            files[name] = MultipartFile(filename: filename, contentType: contentType, path: path)
        }
        sink = .discard
    }
}
