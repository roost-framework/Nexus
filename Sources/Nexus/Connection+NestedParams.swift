import Foundation
import HTTPTypes

// MARK: - Nested Parameters

extension Connection {

    /// Every parameter of the request as one tree, the equivalent of
    /// `conn.params` in Plug.
    ///
    /// Bracket notation in the query string and in form bodies is decoded as
    /// `Plug.Conn.Query` does: `user[name]=Ada` nests an object, `ids[]=1`
    /// appends to a list, and a key given twice keeps its last value. A JSON
    /// body contributes its top-level keys, or the single key `_json` when
    /// it is not an object.
    ///
    /// ```swift
    /// // POST /users?notify=1   user[name]=Ada&user[roles][]=admin
    /// let params = conn.nestedParams
    /// let name = try params.object("user").string("name")
    /// let roles = try params.object("user").array("roles")
    /// let notify = try params.string("notify")
    /// ```
    ///
    /// Sources are merged at the top level: the body wins over the query
    /// string, and path parameters win over both. The accessors of
    /// ``JSONValue`` throw a 400 ``NexusHTTPError`` for a missing key or a
    /// value of another shape, so reading required parameters validates them.
    ///
    /// The body is read by its `Content-Type`. JSON and URL-encoded bodies
    /// need no other plug; multipart fields are available once
    /// ``bodyParser(_:)`` has run, and a multipart field given several times
    /// keeps its last value. Uploaded files stay in ``uploadedFiles``.
    public var nestedParams: JSONValue {
        var tree = decodeNestedParams(urlEncodedPairs(queryString, decodePlus: true))
        tree.merge(nestedBodyParams) { _, body in body }
        for (key, value) in params {
            tree[key] = value
        }
        return JSONValue(tree)
    }

    private var nestedBodyParams: [String: Any] {
        let mediaType = requestMediaType
        if isJSONMediaType(mediaType) {
            guard let json = parsedJSON?.raw ?? (try? jsonBody().raw) else { return [:] }
            return json as? [String: Any] ?? ["_json": json]
        }
        if mediaType == "application/x-www-form-urlencoded" {
            guard case .buffered(let data) = requestBody, let body = String(data: data, encoding: .utf8)
            else { return [:] }
            return decodeNestedParams(urlEncodedPairs(body, decodePlus: true))
        }
        // Multipart fields, already flattened by the body parser.
        return decodeNestedParams(bodyParams.sorted { $0.key < $1.key }.map { ($0.key, $0.value) })
    }
}

/// Builds the tree of dictionaries, arrays and strings that bracket notation
/// describes. Later pairs replace earlier ones where they disagree.
private func decodeNestedParams(_ pairs: [(String, String)]) -> [String: Any] {
    let root = ParamNode()
    for (key, value) in pairs {
        root.insert(value, at: nestedKeyPath(key))
    }
    return root.entries.mapValues(\.value)
}

/// `user[address][city]` is `["user", "address", "city"]` and `ids[]` is
/// `["ids", ""]`. A key that is not bracket notation, or that nests deeper
/// than any real form does, is one literal segment.
private func nestedKeyPath(_ key: String) -> [String] {
    guard key.hasSuffix("]"), let open = key.firstIndex(of: "["), open != key.startIndex else { return [key] }
    let inner = key[key.index(after: open)..<key.index(before: key.endIndex)]
    // One pass both counts and splits, so the limit holds for the very
    // segments made, and a huge key never becomes a huge array.
    var path = [String(key[..<open])]
    var segmentStart = inner.startIndex
    var index = inner.startIndex
    while index < inner.endIndex {
        let next = inner.index(after: index)
        if inner[index] == "]", next < inner.endIndex, inner[next] == "[" {
            path.append(String(inner[segmentStart..<index]))
            guard path.count < 32 else { return [key] }
            segmentStart = inner.index(after: next)
            index = segmentStart
        } else {
            index = next
        }
    }
    path.append(String(inner[segmentStart...]))
    return path
}

/// A node under construction. A class, so that inserting a pair touches only
/// the nodes on its path and a large body is decoded in linear time.
private final class ParamNode {
    private enum Shape { case leaf, list, map }
    private var shape = Shape.map
    private var leaf = ""
    private var items: [ParamNode] = []
    private(set) var entries: [String: ParamNode] = [:]

    init() {}

    private init(leaf: String) {
        self.shape = .leaf
        self.leaf = leaf
    }

    func insert(_ value: String, at path: [String]) {
        var node = self
        for (index, segment) in path.enumerated() {
            let isLast = index == path.count - 1
            guard segment.isEmpty, index > 0 else {
                // A named segment: this node is an object.
                node.become(.map)
                if isLast {
                    node.entries[segment] = ParamNode(leaf: value)
                } else if let child = node.entries[segment] {
                    node = child
                } else {
                    let child = ParamNode()
                    node.entries[segment] = child
                    node = child
                }
                continue
            }
            // `[]`: this node is a list.
            node.become(.list)
            if isLast {
                node.items.append(ParamNode(leaf: value))
            } else if let last = node.items.last, last.shape == .map, last.entries[path[index + 1]] == nil {
                // `users[][name]=a&users[][role]=b` describes one user: keep
                // filling the last element until one of its keys comes again.
                node = last
            } else {
                let element = ParamNode()
                node.items.append(element)
                node = element
            }
        }
    }

    /// Changes what this node is, dropping what it held under another shape.
    private func become(_ shape: Shape) {
        guard self.shape != shape else { return }
        self.shape = shape
        leaf = ""
        items = []
        entries = [:]
    }

    var value: Any {
        switch shape {
        case .leaf: leaf
        case .list: items.map(\.value)
        case .map: entries.mapValues(\.value)
        }
    }
}
