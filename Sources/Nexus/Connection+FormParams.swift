import Foundation

// MARK: - Form Parameters

extension Connection {

    /// The text fields of a form posted in the request body: an
    /// `application/x-www-form-urlencoded` body or a `multipart/form-data` one.
    ///
    /// ``methodOverride()`` reads `_method` here and ``csrfProtection(_:)``
    /// reads the CSRF token, so both work for a form with a file input, with or
    /// without ``bodyParser(_:)`` before them. `Plug.Parsers` puts the same
    /// fields in `body_params`.
    ///
    /// A URL-encoded body is decoded with the same split-and-decode algorithm
    /// as ``queryParams``, with the addition of `+`-as-space decoding per the
    /// HTML specification. A body without a `Content-Type`, or with another
    /// one that is not multipart, is read the same way.
    ///
    /// A multipart body gives its text parts. A file part, one whose
    /// `Content-Disposition` has a `filename`, is not a text field: read it
    /// from ``uploadedFiles``. The boundary comes from the `Content-Type`;
    /// without one the result is empty. Once ``bodyParser(_:)`` has run, its
    /// ``bodyParams`` are returned, so the body is not parsed again.
    ///
    /// For duplicate keys the last value wins, matching Elixir Plug's
    /// `fetch_query_params` semantics.
    ///
    /// Only a body already in memory is read, so the adapter's limit, such as
    /// the `maxRequestBodySize` of `NexusHummingbirdAdapter`, bounds the work.
    /// A `.stream` body is not read here: the result is empty, or for a
    /// multipart body the fields that ``bodyParser(_:)`` read from the stream.
    /// An adapter that streams multipart bodies therefore needs
    /// ``bodyParser(_:)`` before ``methodOverride()`` and
    /// ``csrfProtection(_:)``.
    public var formParams: [String: String] {
        if requestMediaType == "multipart/form-data" {
            return multipartFormFields
        }
        guard case .buffered(let data) = requestBody,
              let body = String(data: data, encoding: .utf8) else {
            return [:]
        }
        return parseURLEncoded(body, decodePlus: true)
    }

    /// The text fields of a multipart body: those ``bodyParser(_:)`` stored,
    /// or else those of the buffered body, its file parts skipped unread.
    private var multipartFormFields: [String: String] {
        if let parsed = self[BodyParamsKey.self] {
            return parsed
        }
        guard case .buffered(let data) = requestBody,
              let contentType = request.headerFields[.contentType],
              let boundary = MultipartParser.extractBoundary(from: contentType) else {
            return [:]
        }
        return MultipartParser.fields(data: data, boundary: boundary)
    }
}
