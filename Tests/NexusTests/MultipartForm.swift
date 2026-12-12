import Foundation

/// A `multipart/form-data` body as a browser posts it, with the
/// `Content-Type` that names its boundary.
///
/// - Parameters:
///   - fields: The text fields, in order.
///   - files: The file parts, in order, after the text fields.
///   - boundary: The boundary. Defaults to one shaped like a browser's.
/// - Returns: The `Content-Type` header value and the body.
func multipartForm(
    _ fields: [(name: String, value: String)],
    files: [(name: String, filename: String, data: Data)] = [],
    boundary: String = "----NexusFormBoundary7MA4YWxkTrZu0gW"
) -> (contentType: String, body: Data) {
    var body = Data()
    for field in fields {
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(Data("Content-Disposition: form-data; name=\"\(field.name)\"\r\n\r\n".utf8))
        body.append(Data(field.value.utf8))
        body.append(Data("\r\n".utf8))
    }
    for file in files {
        body.append(Data("--\(boundary)\r\n".utf8))
        body.append(
            Data(
                "Content-Disposition: form-data; name=\"\(file.name)\"; filename=\"\(file.filename)\"\r\n".utf8))
        body.append(Data("Content-Type: application/octet-stream\r\n\r\n".utf8))
        body.append(file.data)
        body.append(Data("\r\n".utf8))
    }
    body.append(Data("--\(boundary)--\r\n".utf8))
    return ("multipart/form-data; boundary=\(boundary)", body)
}
