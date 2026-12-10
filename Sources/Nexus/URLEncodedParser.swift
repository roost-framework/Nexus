/// Parses a URL-encoded string (e.g. `"a=1&b=hello+world"`) into a dictionary.
///
/// Splits on `&`, then splits each pair on `=` (at most once). Both keys and
/// values are percent-decoded. For duplicate keys the last value wins,
/// matching Elixir Plug's `fetch_query_params` semantics.
///
/// - Parameters:
///   - string: The URL-encoded string to parse.
///   - decodePlus: When `true`, `+` is replaced with a space before
///     percent-decoding. Set to `true` for `application/x-www-form-urlencoded`
///     bodies and URL query strings (as in Plug).
/// - Returns: A dictionary of decoded key–value pairs.
func parseURLEncoded(
    _ string: some StringProtocol,
    decodePlus: Bool
) -> [String: String] {
    Dictionary(urlEncodedPairs(string, decodePlus: decodePlus), uniquingKeysWith: { _, last in last })
}

/// Splits a URL-encoded string into its decoded key–value pairs, in order and
/// with duplicates, for the decoders that need more than a flat dictionary.
func urlEncodedPairs(
    _ string: some StringProtocol,
    decodePlus: Bool
) -> [(String, String)] {
    string.split(separator: "&").map { pair in
        let parts = pair.split(separator: "=", maxSplits: 1, omittingEmptySubsequences: false)
        var rawKey = String(parts[0])
        var rawValue = parts.count > 1 ? String(parts[1]) : ""
        if decodePlus {
            rawKey = rawKey.replacingOccurrences(of: "+", with: " ")
            rawValue = rawValue.replacingOccurrences(of: "+", with: " ")
        }
        return (rawKey.removingPercentEncoding ?? rawKey, rawValue.removingPercentEncoding ?? rawValue)
    }
}
