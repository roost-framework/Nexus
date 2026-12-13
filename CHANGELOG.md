# Changelog

All notable changes to Nexus are documented in this file.

The format is based on [Keep a Changelog](https://keepachangelog.com/en/1.1.0/),
and this project adheres to [Semantic Versioning](https://semver.org/spec/v2.0.0.html).

## [Unreleased]

## [3.5.1] - 2026-12-13

### Fixed

- A scoped `forward` strips its entire mount path before dispatching to the child router.
- Static files honor strong `If-Range` validators and the client's quality preferences for precompressed assets.
- `respondTo(html:json:)` includes `Vary: Accept` in the selected response.
- Both SSE formatting APIs preserve data lines separated by LF, CRLF or CR.
- `TestConnection.recycle` carries cookies across responses until they expire or are deleted.

## [3.5.0] - 2026-12-12

### Fixed

- `csrfProtection` and `methodOverride` read `_csrf_token` and `_method` from a `multipart/form-data` form, such as one
  with a file input, with or without `bodyParser` before them. Such a form was answered 403, and its `_method` was
  ignored. Both read `formParams`, which now returns the text fields of a multipart body, as `Plug.Parsers` puts them
  in `body_params`, and leaves out its file parts. The boundary comes from the `Content-Type`. Once `bodyParser` has
  run, its `bodyParams` are returned and the body is not parsed again. A streamed body is still not read, so an adapter
  that streams multipart bodies needs `bodyParser` before those plugs. URL-encoded bodies are read as before.

## [3.4.0] - 2026-12-11

### Added

- `HTTPStatusError`, the equivalent of `Plug.Exception`: an error of your own that names the status of its response.
  `rescueErrors`, the Hummingbird adapter, `debugger` and `telemetry` answer it with that status in place of 500. The
  body is its `message`, empty unless you give one. `NexusHTTPError` conforms to it.
- Signed and encrypted cookies, as `put_resp_cookie` makes them in Plug with `sign: true` or `encrypt: true`:
  `putRespCookie(_:sign:)` and `putRespCookie(_:encrypt:)` set them, `signedReqCookie(_:secret:previousSecrets:)` and
  `encryptedReqCookie(_:secret:previousSecrets:)` read them. The value is tied to the cookie's name, and with a
  `maxAge` it is refused once the cookie should have expired.
- `NexusTest` has the helpers of `Plug.Test`: `initTestSession(_:)`, `putReqCookie(_:_:)`, `deleteReqCookie(_:)`,
  `putPeerData(_:)`, and `sentChunks()` and `sentBody()` to read a response body as an adapter does. A session plug
  with a store keeps a session set by `initTestSession`, as the cookie session plug already did.

## [3.3.0] - 2026-12-11

### Added

- `host` limits WebSocket routes to one host, as it does for HTTP routes: `host("api.") { [WS(...)] }`. `WSRoute` has
  a `host` property and `matches(host:)`, which the Hummingbird adapter checks before upgrading.
- Server-side sessions, the equivalent of the `store` option of `Plug.Session`. `SessionConfig(store:)` takes a
  `SessionStore`, and the session cookie then holds only the session's id, signed. `clearSession()` deletes the
  session from the store, so an earlier copy of the cookie opens nothing, and a request still running with it does
  not write it back. `renewSession()` moves it to a new id.
  `MemorySessionStore` keeps sessions in memory, for development and tests.
- Asynchronous before-send callbacks: `registerBeforeSend` takes an `async throws` closure as well. They run after the
  synchronous ones, the last registered first, when the adapter calls the new `Connection.runAllBeforeSend()`.
- `Connection.registerBeforeChunk(_:)`, the `register_before_chunk` of Plug: a callback that runs before each chunk of
  a streamed or produced response body, with the connection as sent. A buffered body calls none.
- `csrfToken(for:conn:config:)`, the `get_csrf_token_for` of Plug: a token for a form that posts to another host,
  accepted only on that host. `CSRFConfig.allowHosts` lists other hosts whose tokens are accepted, a leading dot
  allowing every host that ends with the entry.
- `Connection.peerData`, the `get_peer_data` of Plug: the address and port of the socket's peer, which `rewriteOn`
  leaves alone, unlike `remoteIP`. The Hummingbird adapter sets it.
- Uploads on disk, the equivalent of `Plug.Upload`. `NexusHummingbirdAdapter(streamMultipartUpTo:)` hands
  `multipart/form-data` bodies to the pipeline as a stream of at most that many bytes, and `bodyParser` writes each
  file to disk as it arrives: `MultipartFile.path` says where. The files of a request are deleted when it is over.
  A streamed body may have 1,000 parts and 1 MB of text fields; more is answered 413. Only the server's user can read
  the files.
  `bodyParser` also reads other streamed bodies, into memory within `maxBodySize`.
- `StaticFilesConfig.onlyPaths` and `StaticFilesConfig.onlyPathPrefixes` limit the files served to some first path
  segments, like the `only` and `only_matching` options of `Plug.Static`. Any other request passes through without a
  look at the disk, which makes serving from `"/"` safe.

### Changed

- The Hummingbird adapter runs before-send callbacks with `runAllBeforeSend()` and answers 500 when an asynchronous
  one throws. An adapter of your own should call `runAllBeforeSend()` in place of `runBeforeSend()`, which runs only
  the synchronous callbacks.

### Fixed

- A multipart part whose `Content-Disposition` gives `filename` before `name` was stored under its file name: the
  `name` parameter was read inside `filename`.
- `staticFiles` percent-decodes the request path, as `Plug.Static` does: a file whose name has a space or a
  non-ASCII character was not found. A segment that decodes to `..`, a slash, a backslash or a NUL byte is refused
  with 403, and a malformed percent sequence with 400. A file whose name contains a literal `%` followed by two hex
  digits is now reached through its encoded name.

### Security

- In `.clearSession` mode, a request refused by `csrfProtection` could still write the session by renewing or
  dropping it: `renewSession()` and `configureSession(renew:)` or `configureSession(drop:)` undid the mode's ignore
  flag. A forged login form could sign the victim in to the attacker's account, and a forged logout form could sign
  them out. Nothing the refused request does to the session is written now.
- `bodyParser` and `nestedParams` picked a parser when the `Content-Type` merely contained a supported type, in a
  parameter for instance. `text/plain; x=application/json` was parsed as JSON, so a CORS-simple request, sent
  without a preflight, reached JSON routes, and a strict `bodyParser` did not answer 415. Content types are now
  compared on their media type alone, without parameters and case-insensitively. JSON also covers `+json` types
  such as `application/vnd.api+json`, as in `Plug.Parsers.JSON`.
- Without a `host`, `sslRedirect` copied the request's host into `Location` unchecked. A host that is not a host
  name or an IP address, such as `good.example@evil.example`, is now answered 400. A cache in front of the
  application may still store a redirect to a host taken from `X-Forwarded-Host`: pass `host` in production.
- `requestId` kept any inbound ID of 20 to 200 bytes, so a client could put quotes and spaces in the logs that print
  it. It now keeps only IDs made of ASCII letters, digits and `-_.:+/=`, and generates a new one for the others.
- `basicAuth(username:password:)` compares SHA-256 digests, so response times no longer reveal the length of the
  expected username or password.
- A bracketed form key nested deeper than the limit was split in full before the limit was checked: a 4 MB key built
  an array of millions of strings each time `nestedParams` was read. The key is now split and counted in one pass,
  which stops at the limit.

## [3.2.0] - 2026-12-10

### Added

- `staticFiles` answers as `Plug.Static` does. Each file carries an `ETag` and `Cache-Control: public`, and a request
  whose `If-None-Match` still matches gets 304. A URL whose query string starts with `vsn=` gets
  `Cache-Control: public, max-age=31536000` and no `ETag`. A single `Range: bytes=` header gets 206 with
  `Content-Range`, or 416 when it starts past the end of the file. With `gzip: true` or `brotli: true`, a `.gz` or
  `.br` file next to the requested one is served to a client that accepts the encoding.
- `sendFile` takes `offset` and `length` to send one part of a file.
- `sslRedirect` sends `Strict-Transport-Security` on HTTPS responses, with `hsts`, `expires`, `subdomains` and
  `preload` to control it, and takes `excludeHosts` and `excludePaths` for requests that must be left alone.
- `basicAuth(username:password:realm:)` checks one fixed pair of credentials in constant time.
  `Connection.parseBasicAuth()`, `Connection.requestBasicAuth(realm:)` and `encodeBasicAuth(username:password:)` are
  the pieces it is built from.
- `SignedToken.encrypt` and `SignedToken.decrypt`, for a token whose value the client must not read.
- `SessionConfig.encrypt` encrypts the session cookie as well as signing it.
- `Connection.nestedParams`, every parameter of the request as one tree, the equivalent of `conn.params` in Plug.
  Bracket notation is decoded as `Plug.Conn.Query` does: `user[name]=Ada` nests an object and `ids[]=1` appends to a
  list. A JSON body contributes its top-level keys; the body wins over the query string and path parameters win over
  both.
- `bodyParser` can be as strict as `Plug.Parsers`. `BodyParserConfig.pass` lists the content types that may go through
  unparsed, and any other that no parser handles is answered 415. `BodyParserConfig.rejectMalformed` answers 400 to a
  body its parser cannot read. `BodyParserConfig.strict()` turns both on with an 8 MB limit. The default stays lenient.
- `host("api.") { ... }` limits a group of routes to one host, or to every host starting with a prefix that ends with
  a dot, like the `:host` option of `Plug.Router`. `Route` has a `host` property.
- `SessionConfig.previousSecrets` keeps reading cookies made with a former secret, so the secret can be changed
  without signing everyone out.
- `CSRFConfig.onInvalidToken` chooses what happens to a request with a missing or wrong token: 403, as before, or
  `.clearSession`, which lets it through with an empty session. `Connection.deleteCSRFToken()` forgets the token, to
  call when a user signs in.
- `StaticFilesConfig.headers` adds response headers to every file served.

### Changed

- `sslRedirect` now behaves as `Plug.SSL` does. HTTPS responses carry `Strict-Transport-Security` for one year unless
  you pass `hsts: false`; a browser that has seen the header refuses plain HTTP for that host until it expires.
  Requests other than `GET` and `HEAD` are redirected with 307, not 301, so the client repeats them unchanged.
  `localhost` and `127.0.0.1` are no longer redirected; pass `excludeHosts: []` to redirect them. The redirect no
  longer repeats the request's port.
- `requestId` keeps the ID a request arrives with, when its `X-Request-Id` header is 20 to 200 bytes long, and only
  generates one otherwise.
- `basicAuth` calls `validate` when the username or the password is empty; it used to answer 401 without calling it.
  A `validate` closure must not accept an empty pair.
- `bodyParser` also parses the body of `DELETE` requests.

## [3.1.0] - 2026-12-09

### Added

- `PubSub`, publish/subscribe inside one process, the local half of `Phoenix.PubSub`. A subscriber is a buffered
  stream and `broadcast` never waits for one, so a client that stops reading cannot hold back the others. A
  subscription ends with the task that reads it; a subscriber that falls more than `buffer` messages behind is cut off.
  It feeds WebSockets and Server-Sent Events alike.
- `WS(...)` and `WSRoute` take a `push` handler that runs for as long as the connection is open, next to the message
  loop, and is cancelled when the connection ends. The server closes the connection when it returns, and logs the
  error and closes it when it throws.
- `WSConnection.id` identifies a connection, for example to leave the sender out of a broadcast
  (`broadcast(_:_:except:)`, the equivalent of `broadcast_from`).
- `SignedToken`, the equivalent of `Phoenix.Token`: signed tokens that expire and are bound to a purpose by a salt, for
  socket authentication, confirmation links and password resets.

### Fixed

- The README's server-push example kept the connections in an actor and awaited `send` on each of them in turn, so one
  client that stopped reading held back every other client. It now uses `PubSub` and a `push` handler.
- The WebSocket adapter logs an error thrown by a message handler. It used to drop it silently.

## [3.0.0] - 2026-12-09

### Added

- `WS(_:onUpgrade:onOpen:onMessage:onClose:)` and `WSRoute` take two optional lifecycle handlers, the equivalents of
  `init/1` and `terminate/2` in Elixir's `WebSock`. `onOpen` runs once when the connection is established and receives
  a `WSConnection` that can send from any task, so a server can push messages the client did not ask for. `onClose`
  runs once when the connection has ended. Until now a handler could only send while answering a message, and was
  never told that the client had left.

### Removed

- **Breaking:** the `NexusVapor` adapter, its `Vapor` package trait and the Vapor dependency. The adapter never called
  the next responder, which made its own WebSocket route unreachable, and plugs had no access to Vapor's `Request`.
  Hummingbird is the supported server.
- **Breaking:** the SwiftCheck generators in `NexusTest`: the `Arbitrary` conformances of `Connection`, `HTTPRequest`,
  `HTTPRequest.Method` and `HTTPField`, and the `Gen` helpers. They made every package that depends on Nexus fetch
  SwiftCheck, and exported conformances for types `NexusTest` does not own. `NexusTest` now depends only on `Nexus` and
  `swift-http-types`.

### Changed

- `NexusHummingbird` and its dependencies sit behind the new `Hummingbird` package trait, which is on by default. A
  package that only uses `Nexus`, `NexusRouter` or `NexusTest` can depend on Nexus with `traits: []`; SwiftPM then
  fetches 4 packages instead of 31. **Breaking** for a package that passed `traits: []` to skip Vapor in 2.1 and uses
  `NexusHummingbird`: remove `traits: []`, which now disables the adapter. The build says so.
- **Breaking:** `Connection.respond(status:body:)` keeps the response headers already set by earlier plugs, as Plug's
  `send_resp` does. A 404 from the router no longer drops CORS, cookie or request ID headers.
- **Breaking:** typed assigns are stored under the fully qualified name of the key type. Two keys with the same short
  name (`User.Key`, `Org.Key`) no longer read each other's value; code that read a typed assign through the string
  dictionary must use `String(reflecting:)` for the key.
- `JSONValue.int(_:)` and `intValue()` reject fractional numbers with a 400 instead of truncating them.
- **Breaking:** session cookies carry a signed timestamp and `SessionConfig.maxAge` is enforced by the server: a cookie
  written more than `maxAge` seconds ago is ignored. Cookies issued by earlier versions are rejected, so every user is
  signed out once on upgrade.
- `NexusHummingbirdAdapter` answers a thrown `NexusHTTPError` with its status and message, without `rescueErrors`.
  ADR-004 is amended accordingly.
- **Breaking:** an error thrown inside `pipe`, `pipeline` or a `Router` leaves it wrapped in the new `PipelineError`,
  which carries the connection the failing plug received (the equivalent of `Plug.Conn.WrapperError`). `onError`,
  `rescueErrors`, `debugger` and the adapter unwrap it and answer from that connection, so an error response keeps the
  headers, assigns and before-send hooks set by earlier plugs. Code that catches errors around a pipeline itself must
  call `PipelineError.unwrap(_:fallback:)` before matching on the error type. `CancellationError` is not wrapped.
- `csrfToken(conn:config:)` returns a masked token, the session token XORed with a fresh random pad, as
  `Plug.CSRFProtection` does. The value differs on every call, so a compressed response no longer leaks the session
  token (BREACH). `csrfProtection` accepts a masked token or the session token itself, so tokens handed out by earlier
  versions keep working.
- **Breaking:** `SessionConfig.init` stops the process when the secret is shorter than 32 bytes. The limit was
  documented but not checked.
- **Breaking:** `staticFiles` no longer serves a path with a segment that starts with a dot (`.env`, `.git/config`).
  It answers 404 without halting, as for a missing file. `.well-known` is still served.
- Nexus is now released under the MIT License.

### Fixed

- `staticFiles` and `Connection.sendFile` treat a directory as not found. A request for a directory used to get a 200
  whose body stream failed.
- `NexusHummingbirdAdapter` logs an error thrown by the pipeline on the request logger before answering 500. It used to
  drop it silently.
- `JSONValue.int(_:)` and `intValue()` no longer crash the process on a number outside the `Int` range, such as
  `1e300` in a request body.
- The router's 405 response carries the `Allow` header that RFC 9110 requires.
- `forward` now reaches the sub-router when the bare prefix carries a query string (`/api?x=1`) and when the prefix
  contains a path parameter (`/orgs/:org`). Both used to return an empty 200.
- The `debugger` page redacts `Cookie` and `Authorization` headers, sensitive query parameters and the session, and no
  longer prints the query string in the request line.
- The README install snippet names the package `Nexus`; `swift-nexus` did not resolve.

## [2.1.0] - 2026-10-07

### Changed

- `NexusVapor` and its Vapor dependency now sit behind the `Vapor` package trait, enabled by default. Packages that only
  use the Hummingbird adapter can depend on Nexus with `traits: []`, and SwiftPM then skips fetching Vapor and its
  dependencies (about 75 MB of sources).
- Nexus now requires Swift 6.1 (swift-tools-version 6.1), the first version with package traits. Swift 6.0 projects
  keep resolving Nexus 2.0.x.

### Fixed

- `HTTPRequest.arbitrary` no longer generates an authority made only of whitespace or control characters, which
  HTTPTypes stores as empty, breaking the generator's non-empty authority guarantee for some seeds.

## [2.0.0] - 2026-10-04

### Added

- `NexusVapor`, a Vapor 4 adapter for Nexus middleware, with HTTP request/response conversion and WebSocket integration.
- SwiftCheck property generators and expanded `NexusTest` request builders.
- Lazy `ResponseBody.producer` and `ResponseBodyWriter`, with transport backpressure and automatic
  completion in both adapters. Real TCP tests cover slow readers, disconnects, file and SSE delivery,
  producer errors, and suppression for HEAD/bodyless responses.
- Connection metadata (`port`, `requestURL`, `requestPath`, `queryString`, `pathInfo`), multi-value header access,
  header merge/prepend/update helpers, `mergeAssigns`, and separate `privateData` storage for framework metadata.
- Session renewal, session getter overloads, persistence options, and `clearSession(drop: false)`.
- Regression tests for compression wire formats, HTTP negotiation, session persistence, and actual Hummingbird
  and Vapor request/response conversion.

### Changed

- **Breaking:** `sendChunked` and `Connection.sseEvent` now use a scoped async writer. Add `try await`
  to writes, replace SSE continuation `yield` with `write`, remove `finish()` and nested producer tasks,
  and throw to abort. Both helpers halt the pipeline. `ResponseBody` switches must handle `.producer`.
  Caller-supplied `.stream(AsyncThrowingStream)` remains supported with caller-owned lifecycle/buffering.
- `sendFile` opens lazily, reads only after the previous write completes, and closes on stream exit.
  Invalid chunk sizes are rejected. Opening/reading failures after preparation abort the stream.
- Query and form parameters now use the last duplicate value; query `+` characters decode to spaces, matching
  Plug. Callers needing all query values can use `queryParameters`. Combined parameters prioritize path, body,
  then query values. These are observable changes from previous Nexus behavior.
- Compression uses system zlib on Apple platforms and Linux. Debian/Ubuntu builds require `zlib1g-dev`.

### Fixed

- Valid gzip and zlib-wrapped deflate output, quality-aware content negotiation, cache variation headers,
  existing content encodings, and `no-transform` handling.
- Repeated session plugs no longer overwrite changes or emit duplicate session cookies.
- Favicon HEAD and conditional requests, deterministic ETags, configurable caching, and method filtering.
- Timeout handling for zero, negative, non-finite, and extreme durations without trapping.
- Vapor request query strings, IPv6 authority, repeated headers and cookies, precollected body size limits,
  and propagation of streaming response failures.
- Both adapters preserve HEAD and 304 representation lengths and suppress bodies for HEAD and bodyless statuses.
- Linux-compatible test byte-buffer conversions and Swift Testing 6.0 assertions.
- Linux CI installs zlib headers and propagates build/test process failures instead of masking exit codes.
- Coverage reporting combines all test executables and profiles, uses matching LLVM tools on macOS and Linux,
  and enforces the 85% threshold on unique executable source lines from LCOV.
- Property tests now report SwiftCheck failures and exhausted generators through Swift Testing; corrected
  expectations for empty HTTP field values and assigns whose generated keys coincide.

### Migration and validation

- Update the package requirement to `from: "2.0.0"` and apply the streaming changes above.
- Review duplicate query/form keys and plus decoding; use `queryParameters` when every value is needed.
- Install zlib development headers on Linux. The manifest uses Swift tools 6.0.
- All 967 tests passed on macOS with Swift 6.4 and Linux arm64 with Swift 6.0.3, including
  live HTTP/1 TCP streaming checks on both adapters. Two intentional known-issue probes verify the
  property-test assertion bridge.
- Idle SSE producers should send heartbeat comments: disconnects are observed through failed writes,
  and immediate cancellation while waiting on unrelated work is not guaranteed.
- HTTP/2, TLS/proxy streaming, WebSocket behavioral parity, and load performance were not validated
  by the streaming pilot.

## [1.3.0] - 2026-04-02

### Added

- **NamedPipeline** (Spec 29) -- reusable, named middleware pipeline that can be declared once and
  applied to multiple routes or scopes. Conforms to `Sendable` and `ModulePlug`, works with
  `@PlugPipeline` result builder, and integrates via new `scope(_:through:)` overload accepting
  `NamedPipeline`. Supports conditionals, loops, halt propagation, and nested scope composition.

## [1.2.0] - 2026-03-29

Plug feature parity release. Adds 10 new source files, 9 test suites (98 tests), and closes the
critical gaps between Nexus and Elixir's Plug framework.

### Added

- **ModulePlug protocol** (Spec 17) -- lightweight alternative to `ConfigurablePlug` for plugs
  that carry configuration as plain init parameters. Includes `asPlug()` conversion to the
  universal `Plug` function type.
- **Header helpers** (Spec 18) -- convenience methods on `Connection`: `putRespHeader`,
  `deleteRespHeader`, `getRespHeader`, `putReqHeader`, `deleteReqHeader`, `getReqHeader`,
  and `putRespContentType`.
- **Nested assigns** (Spec 19) -- dot-path and array-path notation for hierarchical data storage
  in `Connection` assigns: `assign(dotPath:value:)`, `value(forDotPath:)`.
- **onError plug** (Spec 20) -- centralized error handling via `onError(_:handler:)` that catches
  errors from downstream plugs and lets the handler produce a recovery response.
- **Fetch session helpers** (Spec 24) -- `fetchSession`, `fetchSessionIfMissing`,
  `isSessionFetched`, and `clearSession` for explicit session loading control.
- **Route parameters access** (Spec 25) -- `pathParameters`, `queryParameters`, `parameters`
  (combined), `getParameter(_:)`, `getParameters(_:)`, and typed `getParameter(_:as:)` for
  convenient parameter extraction.
- **ContentNegotiation plug** (Spec 27) -- validates `Accept` headers against supported media
  types with quality-value support; returns 406 on mismatch.
- **Timeout plug** (Spec 27) -- wraps plug execution with a configurable duration; returns
  503 Service Unavailable on timeout.
- **Favicon plug** (Spec 27) -- serves a static icon for `/favicon.ico` requests.
- **PlugBuilder result builder** (Spec 26) -- declarative plug composition with Swift's
  `@resultBuilder`, supporting `if`/`else` conditional plugs and automatic `ModulePlug`/
  `ConfigurablePlug` conversion.
- **HTTPServerAdapter protocol** (Spec 22) -- abstraction layer for HTTP server backends.
- **NexusTest helpers** (Spec 23) -- `Connection.make(method:path:headers:body:)`,
  `Connection.makeJSON`, and `Connection.makeForm` factory methods for tests.
- **Specs 17--28** -- full specification documents for the Plug parity effort.

### Fixed

- **Linux CI build** -- `NSData.compressed(using:)` is Apple-only. Compression now gracefully
  returns `nil` on Linux via `#if canImport(Compression)`. Compression tests are skipped on
  platforms without the `Compression` framework.
- **sendFile race condition** -- fixed data race in `Connection+SendFile.swift`.

### Removed

- Stale specification files (specs 08--16) that shipped in 1.0.0.

## [1.1.0] - 2026-03-29

### Added

- Assign Plug Factory for dynamic plug creation from assigns.
- Typed Assigns with `AssignKey` protocol for type-safe connection data access.
- WebSocket support via Hummingbird WebSocket integration.
- Service injection pattern for dependency management.

## [1.0.0] - 2026-03-28

Initial stable release with 22+ built-in plugs, immutable `Connection` value type,
pipeline composition (`pipe`, `pipeline`), `ConfigurablePlug` protocol, full session/cookie
support, CSRF protection, CORS, BasicAuth, StaticFiles, BodyParser, and more.

[Unreleased]: https://github.com/roost-framework/Nexus/compare/3.5.1...HEAD
[3.5.1]: https://github.com/roost-framework/Nexus/compare/3.5.0...3.5.1
[3.5.0]: https://github.com/roost-framework/Nexus/compare/3.4.0...3.5.0
[3.4.0]: https://github.com/roost-framework/Nexus/compare/3.3.0...3.4.0
[3.3.0]: https://github.com/roost-framework/Nexus/compare/3.2.0...3.3.0
[3.2.0]: https://github.com/roost-framework/Nexus/compare/3.1.0...3.2.0
[3.1.0]: https://github.com/roost-framework/Nexus/compare/3.0.0...3.1.0
[3.0.0]: https://github.com/roost-framework/Nexus/compare/2.1.0...3.0.0
[2.1.0]: https://github.com/roost-framework/Nexus/compare/2.0.0...2.1.0
[2.0.0]: https://github.com/roost-framework/Nexus/compare/1.3.0...2.0.0
[1.3.0]: https://github.com/roost-framework/Nexus/compare/1.2.0...1.3.0
[1.2.0]: https://github.com/roost-framework/Nexus/compare/1.1.1...1.2.0
[1.1.0]: https://github.com/roost-framework/Nexus/compare/1.0.0...1.1.0
[1.0.0]: https://github.com/roost-framework/Nexus/releases/tag/1.0.0
