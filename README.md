# Nexus

A composable HTTP middleware pipeline library for Swift, inspired by [Elixir's Plug](https://hexdocs.pm/plug/readme.html). Nexus gives you a functional, value-type-based approach to building HTTP applications where middleware ("plugs") are plain functions that transform a `Connection` value flowing through a pipeline.

## Documentation

Browse the [documentation for the latest release](https://roost-framework.github.io/Nexus/docs/latest/),
or [pick a release](https://roost-framework.github.io/Nexus/docs/). Each release has its
own guides and API references for `Nexus`, `NexusRouter`, `NexusHummingbird`,
and `NexusTest`. Build a browsable DocC site for the current checkout with:

```sh
python3 Scripts/build_docs.py
```

## Table of Contents

- [Key Features](#key-features)
- [Tech Stack](#tech-stack)
- [Prerequisites](#prerequisites)
- [Getting Started](#getting-started)
- [Architecture](#architecture)
  - [Design Philosophy](#design-philosophy)
  - [Package Targets](#package-targets)
  - [Directory Structure](#directory-structure)
  - [Core Concepts](#core-concepts)
  - [Request Lifecycle](#request-lifecycle)
  - [Error Signalling Contract](#error-signalling-contract)
- [Usage Guide](#usage-guide)
  - [Defining Plugs](#defining-plugs)
  - [Composing Pipelines](#composing-pipelines)
  - [Routing](#routing)
  - [JSON Handling](#json-handling)
  - [Query and Form Parameters](#query-and-form-parameters)
  - [Cookies](#cookies)
  - [Response Headers](#response-headers)
  - [Streaming Responses and SSE](#streaming-responses-and-sse)
  - [File Serving](#file-serving)
  - [Static File Serving](#static-file-serving)
  - [Sessions](#sessions)
  - [CSRF Protection](#csrf-protection)
  - [Error Rescue](#error-rescue)
  - [Lifecycle Hooks](#lifecycle-hooks)
  - [Service Injection](#service-injection)
  - [Typed Assigns](#typed-assigns)
  - [WebSocket](#websocket)
  - [Configurable Plugs](#configurable-plugs)
  - [Running with Hummingbird](#running-with-hummingbird)
- [Built-in Plugs](#built-in-plugs)
- [Testing](#testing)
- [Available Commands](#available-commands)
- [CI](#ci)
- [Architecture Decision Records](#architecture-decision-records)
- [Contributing](#contributing)
- [License](#license)

## Key Features

- **Functional middleware** -- plugs are plain `@Sendable` closures, not protocol conformances
- **Value-type pipeline** -- `Connection` is a struct; every plug returns a new copy, never mutates in place
- **Layered targets** -- import only what you need: core pipeline, router DSL, or Hummingbird adapter
- **Swift 6 strict concurrency** -- `Sendable` throughout; the only `@unchecked Sendable` in core is `JSONValue`, which wraps immutable `JSONSerialization` output
- **Halt-first error contract** -- plugs halt for HTTP errors (4xx/5xx); a thrown `NexusHTTPError` becomes its response, and any other thrown error is logged and answered with a 500
- **Result-builder router** -- declarative route definitions with scoped middleware, path parameters, wildcards, and sub-router forwarding
- **Built-in middleware** -- request logging, request IDs, CORS, Basic auth, SSL redirect, sessions, CSRF protection, static file serving
- **JSON, form, and query param** parsing out of the box
- **Cookies** -- read request cookies and set response cookies with full RFC 6265 attribute support
- **Sessions** -- signed cookie-based sessions with HMAC-SHA256 (CryptoKit), session helpers on Connection
- **CSRF protection** -- token-based cross-site request forgery prevention with form param and header validation
- **Static file serving** -- directory-based file serving with path traversal protection and extension filtering
- **Service injection** -- `assign(_:value:)` plug factory for injecting database repos, API clients, or any shared service into the pipeline
- **Typed assigns** -- compile-time-safe `conn[KeyType.self]` access replacing stringly-typed casts, with built-in keys for request ID, session, and remote IP
- **WebSocket** -- real-time bidirectional communication with functional handlers, Hummingbird adapter integration, and HTTP pipeline assign propagation
- **Streaming** -- chunked response bodies, Server-Sent Events helper, and file serving
- **PubSub** -- topics inside the process that feed WebSockets and Server-Sent Events; a client that stops reading cannot hold back the others
- **Signed tokens** -- expiring tokens bound to a purpose, for socket authentication, confirmation links, and password resets
- **Test helpers** -- `NexusTest` target with `TestConnection` builders for writing tests without boilerplate

## Tech Stack

| Component | Technology |
|-----------|------------|
| **Language** | Swift 6.1+ |
| **Swift Tools Version** | 6.1 |
| **Platforms** | macOS 14+, iOS 17+, Linux |
| **HTTP Primitives** | [swift-http-types](https://github.com/apple/swift-http-types) (Apple) |
| **Server Adapter** | [Hummingbird 2](https://github.com/hummingbird-project/hummingbird) (optional) |
| **Testing** | Swift Testing (`import Testing`) |
| **Formatting** | swift-format (120-char lines, 4-space indent) |
| **CI** | GitHub Actions (macOS + Linux) |

## Prerequisites

- **Swift 6.1** or later. Install via [Xcode](https://developer.apple.com/xcode/), [swiftly](https://github.com/swiftlang/swiftly), or the [official Docker image](https://hub.docker.com/_/swift) (`swift:6.1`).
- **macOS 14+** (Sonoma) or **Linux** (Ubuntu 22.04+ recommended).
- Compression uses system zlib. Apple SDKs include it; on Debian/Ubuntu install `zlib1g-dev` before building
  (`apt-get install zlib1g-dev`). Swift Package Manager resolves the Swift dependencies.

## Getting Started

### 1. Add the Dependency

Add Nexus to your `Package.swift`:

```swift
dependencies: [
    .package(url: "https://github.com/roost-framework/Nexus.git", from: "3.5.0"),
]
```

`NexusHummingbird` and its Hummingbird dependency sit behind the `Hummingbird` trait, which is on by default. If you only
use the core, the router or the test helpers, disable default traits so SwiftPM never fetches Hummingbird or SwiftNIO:

```swift
.package(url: "https://github.com/roost-framework/Nexus.git", from: "3.5.0", traits: []),
```

Then add the targets you need:

```swift
.target(
    name: "MyApp",
    dependencies: [
        .product(name: "Nexus", package: "Nexus"),           // Core pipeline
        .product(name: "NexusRouter", package: "Nexus"),     // Router DSL
        .product(name: "NexusHummingbird", package: "Nexus"), // Hummingbird adapter
    ]
)
```

You can import each target independently. SwiftPM only compiles the targets your products depend on, so a pipeline-only app never builds Hummingbird, and with default traits disabled it does not download it either.

### 2. Clone for Development

```bash
git clone https://github.com/roost-framework/Nexus.git
cd Nexus
swift build
swift test
```

### 3. A Minimal Application

```swift
import Nexus
import NexusRouter
import NexusHummingbird
import Hummingbird

let router = Router {
    GET("/health") { conn in
        conn.respond(status: .ok, body: .string("OK"))
    }

    GET("/hello/:name") { conn in
        let name = conn.params["name"] ?? "world"
        return try conn.json(value: ["message": "Hello, \(name)!"])
    }
}

let app = pipeline([
    requestLogger(),
    requestId(),
    router.callAsFunction,
])

let adapter = NexusHummingbirdAdapter(plug: rescueErrors(app))
let server = Application(responder: adapter)
try await server.runService()
```

## Architecture

### Design Philosophy

Nexus draws directly from Elixir's Plug library. The core ideas are:

1. **A plug is a function.** Any `@Sendable (Connection) async throws -> Connection` closure qualifies. No protocol conformance, no registration, no ceremony.

2. **Connection is data, not a reference.** `Connection` is a value type (struct). Plugs receive a copy, transform it, and return a new copy. This eliminates shared-mutable-state bugs and plays naturally with Swift's concurrency model.

3. **Halt, don't throw, for HTTP responses.** A 401 Unauthorized is not an "error" in the infrastructure sense -- it is a valid HTTP response. Plugs that want to respond early set the status, body, and call `connection.halted()`. Throwing is reserved for genuinely unexpected failures (database down, file I/O error, etc.).

4. **Composition over configuration.** Pipelines are built by composing functions with `pipe(_:_:)` and `pipeline(_:)`. The router is a plug. Middleware is a plug. Your application is a plug.

### Package Targets

Nexus ships as a single Swift package with five library targets. Import only what you need:

```
                  ┌──────────────────────┐
                  │   NexusHummingbird    │
                  │  (Hummingbird 2 adapter)  │
                  └──────────┬───────────┘
                             │
              ┌──────────────┤
              │              │
   ┌──────────┴──────────┐   │
   │     NexusRouter     │   │
   │  (Result-builder DSL)│   │
   └──────────┬──────────┘   │
              │              │
              └──────┬───────┘
                     │
          ┌──────────┴──────────┐       ┌──────────────────┐
          │       Nexus         │       │    NexusTest      │
          │  (Core: Connection, │◄──────│  (TestConnection  │
          │   Plug, Body, Plugs)│       │   builders)       │
          └──────────┬──────────┘       └──────────────────┘
                     │
          ┌──────────┴──────────┐
          │  swift-http-types   │
          │  (Apple, HTTP only) │
          └─────────────────────┘
```

| Target | Description | External Dependencies |
|--------|-------------|----------------------|
| **Nexus** | Core. `Connection`, `Plug` typealias, `RequestBody`/`ResponseBody`, built-in plugs, JSON/form/query/cookie helpers. | `swift-http-types`, `swift-metrics`, system zlib, `swift-crypto` on Linux |
| **NexusRouter** | Result-builder HTTP router with path parameters, wildcards, scoped middleware, sub-router forwarding, and WebSocket route builder. | `Nexus` |
| **NexusHummingbird** | Bridges Nexus pipelines to Hummingbird 2's `HTTPResponder` protocol. Includes WebSocket upgrade adapter. | `Nexus` + `NexusRouter` + `Hummingbird` + `HummingbirdWebSocket` |
| **NexusTest** | `TestConnection` builders for tests. | `Nexus` + `swift-http-types` |

### Directory Structure

```
swift-nexus/
├── Sources/
│   ├── Nexus/                          # Core target
│   │   ├── Connection.swift            # The Connection value type
│   │   ├── Plug.swift                  # Plug typealias + pipe/pipeline composition
│   │   ├── Body.swift                  # RequestBody / ResponseBody enums
│   │   ├── ResponseBodyWriter.swift    # Awaited transport writes for response producers
│   │   ├── ConfigurablePlug.swift      # Two-phase plug protocol
│   │   ├── NexusHTTPError.swift        # NexusHTTPError + rescueErrors wrapper
│   │   ├── JSONValue.swift             # Dynamic JSON access wrapper
│   │   ├── Cookie.swift                # Cookie value type (RFC 6265)
│   │   ├── SSEEvent.swift              # Server-Sent Events formatter
│   │   ├── MIMEType.swift              # File extension -> MIME type mapping
│   │   ├── URLEncodedParser.swift      # Shared URL-encoded string parser
│   │   ├── Connection+Respond.swift    # respond(status:body:) convenience
│   │   ├── Connection+JSON.swift       # decode(as:) and json(value:) helpers
│   │   ├── Connection+Params.swift     # Path parameter accessors
│   │   ├── Connection+QueryParams.swift # Query string parsing
│   │   ├── Connection+FormParams.swift # Form body parsing
│   │   ├── Connection+Cookies.swift    # Cookie read/write helpers
│   │   ├── Connection+Convenience.swift # Header helpers, status, host, scheme
│   │   ├── Connection+BeforeSend.swift # Lifecycle hook registration
│   │   ├── Connection+Chunked.swift    # Streaming response + ChunkWriter
│   │   ├── Connection+SendFile.swift   # File serving with chunked streaming
│   │   ├── Connection+RemoteIP.swift   # Remote IP accessor
│   │   ├── Connection+Session.swift   # Session helpers (get/put/delete/clear)
│   │   ├── AssignKey.swift             # AssignKey protocol for typed assigns
│   │   ├── AssignKeys.swift            # Built-in keys (RequestId, Session, RemoteIP)
│   │   ├── Connection+TypedAssigns.swift # Typed subscript + convenience accessors
│   │   ├── Base64URL.swift            # Base64url encoding utility
│   │   ├── MessageSigning.swift       # HMAC-SHA256 sign/verify (CryptoKit)
│   │   ├── WebSocket/                  # WebSocket core types
│   │   │   ├── WSMessage.swift         # Message enum (text, binary, ping, pong, close)
│   │   │   ├── WSConnection.swift      # WebSocket connection with assigns + send
│   │   │   └── WSHandler.swift         # WSHandler / WSConnectHandler typealiases
│   │   └── Plugs/                      # Built-in middleware
│   │       ├── Assign.swift            # Service injection plug factory
│   │       ├── RequestLogger.swift     # Request/response logging with timing
│   │       ├── RequestId.swift         # UUID-based X-Request-Id header
│   │       ├── CORS.swift              # CORS headers + OPTIONS preflight
│   │       ├── BasicAuth.swift         # HTTP Basic authentication
│   │       ├── SSLRedirect.swift       # HTTP -> HTTPS redirect
│   │       ├── Session.swift           # Signed cookie-based sessions
│   │       ├── CSRFProtection.swift    # Cross-site request forgery prevention
│   │       └── StaticFiles.swift       # Directory-based static file serving
│   ├── NexusRouter/                    # Router DSL target
│   │   ├── Router.swift                # Router struct with callAsFunction
│   │   ├── Route.swift                 # Route struct + PathPattern matching
│   │   ├── RouteBuilder.swift          # @resultBuilder for route DSL
│   │   ├── MethodHelpers.swift         # GET/POST/PUT/DELETE/PATCH/HEAD/OPTIONS/ANY
│   │   ├── Scope.swift                 # Scoped routes with prefix + middleware
│   │   ├── Forward.swift               # Sub-router delegation
│   │   └── WebSocketRoute.swift        # WSRoute + WS() builder function
│   ├── NexusHummingbird/               # Hummingbird adapter target
│   │   ├── HummingbirdAdapter.swift    # HTTPResponder implementation
│   │   ├── NexusRequestContext.swift   # Request context with remote IP
│   │   └── WebSocketAdapter.swift      # WebSocket upgrade bridge
│   └── NexusTest/                      # Test helper target
│       └── TestConnection.swift        # Connection builders for tests
├── Tests/
│   ├── NexusTests/                     # Core and property tests
│   ├── NexusRouterTests/               # Router tests
│   ├── NexusHummingbirdTests/          # Hummingbird integration tests
│   └── NexusStreamingTests/            # Live TCP tests for the Hummingbird adapter
├── Docs/
│   ├── ADR/                            # Architecture Decision Records
│   │   ├── ADR-001.md                  # swift-http-types over custom primitives
│   │   ├── ADR-002.md                  # Body as enum, not concrete type
│   │   ├── ADR-003.md                  # Plug as typealias, not protocol
│   │   ├── ADR-004.md                  # Throws vs halting error contract
│   │   ├── ADR-005.md                  # Three-target package layout
│   │   ├── ADR-006.md                  # Lifecycle hooks + ConfigurablePlug
│   │   ├── ADR-007.md                  # Connection parity and HTTP semantics
│   │   └── ADR-008.md                  # Demand-driven response producers
│   └── migration-journal.md            # Hummingbird-to-Nexus porting notes
├── .github/workflows/ci.yml           # GitHub Actions CI
├── Package.swift                       # Swift package manifest
├── CONTRIBUTING.md                     # Contribution guidelines
├── .swift-format                       # swift-format configuration
└── .swift-version                      # 6.1.2
```

### Core Concepts

#### Connection

The `Connection` is the single value that flows through every plug in a pipeline. It carries:

| Field | Type | Description |
|-------|------|-------------|
| `request` | `HTTPRequest` | The incoming HTTP request (method, path, headers, scheme, authority). |
| `requestBody` | `RequestBody` | The request body: `.empty`, `.buffered(Data)`, or `.stream(AsyncThrowingStream)`. |
| `response` | `HTTPResponse` | The response being assembled. Defaults to `200 OK`. |
| `responseBody` | `ResponseBody` | The response body: `.empty`, `.buffered(Data)`, `.stream(AsyncThrowingStream)`, or `.producer` with awaited writes. |
| `isHalted` | `Bool` | When `true`, downstream plugs in the pipeline are skipped. |
| `assigns` | `[String: any Sendable]` | Arbitrary key-value store for passing data between plugs. |
| `beforeSend` | `[@Sendable (Connection) -> Connection]` | Lifecycle callbacks invoked (LIFO) before the response is sent. |

#### Plug

A `Plug` is a function typealias:

```swift
public typealias Plug = @Sendable (Connection) async throws -> Connection
```

Any closure, function, or method with this signature is a plug. No protocol conformance needed:

```swift
let logger: Plug = { conn in
    print("\(conn.request.method) \(conn.request.path ?? "/")")
    return conn
}
```

#### RequestBody / ResponseBody

Both enums distinguish absent, buffered, and streaming bodies. Responses also support lazy producers
that write directly to the transport:

```swift
public enum RequestBody: Sendable {
    case empty
    case buffered(Data)
    case stream(AsyncThrowingStream<Data, any Error>)
}

public enum ResponseBody: Sendable {
    case empty
    case buffered(Data)
    case stream(AsyncThrowingStream<Data, any Error>)
    case producer(@Sendable (inout any ResponseBodyWriter) async throws -> Void)
}
```

### Request Lifecycle

```
Incoming HTTP Request
        │
        ▼
┌─────────────────┐
│  Server Adapter  │  NexusHummingbirdAdapter converts Hummingbird Request -> Connection
│  (Hummingbird)   │  Populates remote IP from NIO channel
└────────┬────────┘
         │
         ▼
┌─────────────────┐
│    Pipeline      │  pipeline([plug1, plug2, ..., router])
│                  │  Each plug transforms Connection, stops if halted
└────────┬────────┘
         │
         ▼
┌─────────────────┐
│     Router       │  Matches method + path, extracts params, calls handler
│                  │  Returns 404/405 if no match
└────────┬────────┘
         │
         ▼
┌─────────────────┐
│  runBeforeSend() │  LIFO lifecycle callbacks modify final response
└────────┬────────┘
         │
         ▼
┌─────────────────┐
│  Server Adapter  │  Converts Connection back to Hummingbird Response
│  (Hummingbird)   │  Sends to client
└─────────────────┘
```

### Error Signalling Contract

This is a core design decision (see [ADR-004](Docs/ADR/ADR-004.md)):

| Scenario | Mechanism | Example |
|----------|-----------|---------|
| HTTP rejection (4xx, intentional 5xx) | Set status + body, return `connection.halted()` | 401 Unauthorized, 404 Not Found |
| HTTP rejection where halting is awkward | `throw NexusHTTPError`, or an error of yours that conforms to `HTTPStatusError` | Invalid JSON body in a handler, a record that does not exist |
| Infrastructure failure | `throw` any other `Error` | Database unreachable, file I/O timeout |

```swift
// Correct: halt for HTTP errors
let authPlug: Plug = { conn in
    guard isAuthenticated(conn) else {
        return conn.respond(status: .unauthorized, body: .string("Unauthorized"))
    }
    return conn
}

// Correct: throw for infrastructure errors
let dbPlug: Plug = { conn in
    let user = try await database.findUser(id: 42) // throws on DB failure
    return conn.assign(key: "user", value: user)
}
```

Throwing `NexusHTTPError`, or any `HTTPStatusError`, is available where halting is awkward. The Hummingbird adapter answers it with the error's status and message; any other thrown error is logged on the request logger and answered with a bare 500. The response is built from the connection the failing plug received, so headers and before-send hooks set by earlier plugs (a session cookie, a request ID) are kept. If you catch errors around a pipeline yourself, they arrive wrapped in a `PipelineError`: call `PipelineError.unwrap(_:fallback:)` before matching on the error type.

## Usage Guide

### Defining Plugs

A plug is any function matching `@Sendable (Connection) async throws -> Connection`:

```swift
import Nexus

// Inline closure
let addHeader: Plug = { conn in
    conn.putRespHeader(.init("X-Powered-By")!, "Nexus")
}

// Free function
func authenticate(_ conn: Connection) async throws -> Connection {
    guard let token = conn.getReqHeader(.authorization) else {
        return conn.respond(status: .unauthorized, body: .string("Missing token"))
    }
    let user = try await validateToken(token)
    return conn.assign(key: "current_user", value: user)
}
```

### Composing Pipelines

Use `pipe(_:_:)` for two plugs, or `pipeline(_:)` for a list. Both short-circuit when a plug halts the connection:

```swift
// Two plugs
let combined = pipe(requestLogger(), authenticate)

// Multiple plugs
let app = pipeline([
    requestId(),
    requestLogger(),
    corsPlug(),
    authenticate,
    router.callAsFunction,
])
```

### Routing

The `Router` uses a result-builder DSL with `GET`, `POST`, `PUT`, `DELETE`, `PATCH`, `HEAD`, `OPTIONS`, and `ANY` helpers:

```swift
import NexusRouter

let router = Router {
    GET("/health") { conn in
        conn.respond(status: .ok, body: .string("OK"))
    }

    // Path parameters
    GET("/users/:id") { conn in
        let id = conn.params["id"]!  // extracted from the URL
        return try conn.json(value: ["id": id])
    }

    // Wildcard catch-all
    GET("/files/*path") { conn in
        let filePath = conn.params["path"] ?? ""
        return conn.respond(status: .ok, body: .string("File: \(filePath)"))
    }
}
```

#### Scoped Routes

Group routes under a shared prefix with optional middleware:

```swift
let router = Router {
    GET("/health") { conn in conn.respond(status: .ok) }

    scope("/api") {
        GET("/status") { conn in conn.respond(status: .ok) }

        // Nested scope with middleware
        scope("/admin", through: [basicAuth { u, p in u == "admin" && p == "secret" }]) {
            GET("/dashboard") { conn in
                try conn.json(value: ["admin": true])
            }
        }
    }
}
// Matches: /health, /api/status, /api/admin/dashboard (with auth)
```

#### Sub-Router Forwarding

Delegate a path prefix to another router:

```swift
let apiRouter = Router {
    GET("/users") { conn in try conn.json(value: ["users": []]) }
    GET("/users/:id") { conn in try conn.json(value: ["id": conn.params["id"]]) }
}

let app = Router {
    GET("/health") { conn in conn.respond(status: .ok) }
    forward("/api", to: apiRouter)
}
// GET /api/users -> dispatches to apiRouter's GET /users
```

#### Host Routes

Limit a group of routes to one host, like the `:host` option of `Plug.Router`. The host is a full name, or a prefix
ending with a dot that matches every host starting with it. Case and port are ignored.

```swift
let router = Router {
    host("api.") {                       // api.example.com, api.staging.example.com
        scope("/v1") {
            GET("/users") { conn in try conn.json(value: ["users": []]) }
        }
    }
    host("admin.example.com") {
        GET("/") { conn in conn.respond(status: .ok, body: .string("admin")) }
    }
    GET("/") { conn in conn.respond(status: .ok, body: .string("site")) }   // every other host
}
```

A request for another host does not see the group: it falls through to the routes that follow. Behind a proxy, run
`rewriteOn` first so the host is the one the client asked for. WebSocket routes take the same `host`, with an array
of `WS` routes in place of a route builder; see [Defining WebSocket Routes](#defining-websocket-routes).

### JSON Handling

#### Decoding Request Bodies

For typed decoding with `Codable`:

```swift
struct CreateUser: Codable, Sendable {
    let name: String
    let email: String
}

POST("/users") { conn in
    let user = try conn.decode(as: CreateUser.self)
    // user.name, user.email are typed
    return try conn.json(status: .created, value: user)
}
```

`decode(as:)` and `jsonBody()` read the body whatever its `Content-Type`. Another site can send JSON as `text/plain`
from a form or a `fetch`, without a CORS preflight. So a route that reads JSON and trusts a session cookie needs
`csrfProtection`, as a form route does. Otherwise read `conn.parsedJSON` after `bodyParser()`, which parses only
`application/json` and `+json` bodies.

For dynamic JSON access without a struct:

```swift
POST("/webhook") { conn in
    let json = try conn.jsonBody()
    let event = try json.string("event")     // throws if missing/wrong type
    let count = try json.int("count")
    let nested = try json.object("data")
    let items = try json.array("tags")
    return try conn.json(value: ["received": event])
}
```

#### Encoding Response Bodies

`conn.json(value:)` encodes any `Encodable` value, sets `Content-Type: application/json`, and halts:

```swift
GET("/users") { conn in
    let users = try await fetchUsers()
    return try conn.json(value: users)                    // 200 OK
}

POST("/users") { conn in
    let user = try await createUser(conn)
    return try conn.json(status: .created, value: user)   // 201 Created
}
```

### Query and Form Parameters

#### Query Parameters

Parsed from the URL on each access using form encoding: `+` becomes a space and the last value wins for duplicate
keys, matching Plug. Use `queryParameters` to preserve every value. `parameters` combines query, parsed body,
and path parameters, with path values taking precedence over body values, then query values.

```swift
// GET /search?q=swift&page=2
GET("/search") { conn in
    let query = conn.queryParams["q"] ?? ""     // "swift"
    let page = conn.queryParams["page"] ?? "1"  // "2"
    return try conn.json(value: ["query": query, "page": page])
}
```

#### Form Parameters

Parsed from `application/x-www-form-urlencoded` request bodies, where `+` is decoded as space, and from the text fields
of `multipart/form-data` bodies, so `methodOverride()` and `csrfProtection()` also read a form with a file input. Once
`bodyParser()` has run, a multipart body is not parsed again. A streamed body is not read: when the adapter streams
multipart bodies, put `bodyParser()` before those plugs.

```swift
POST("/login") { conn in
    let username = conn.formParams["username"] ?? ""
    let password = conn.formParams["password"] ?? ""
    // authenticate...
    return conn.respond(status: .ok)
}
```

#### Nested Parameters

`nestedParams` is every parameter of the request as one tree, the equivalent of `conn.params` in Plug. Bracket
notation in the query string and in form bodies is decoded as `Plug.Conn.Query` does: `user[name]=Ada` nests an
object, `ids[]=1` appends to a list. A JSON body contributes its top-level keys. The body wins over the query string,
and path parameters win over both.

```swift
// POST /users?notify=1   user[name]=Ada&user[roles][]=admin&user[roles][]=dev
POST("/users") { conn in
    let user = try conn.nestedParams.object("user")
    let name = try user.string("name")                             // "Ada"
    let roles = try user.array("roles").map { try $0.stringValue() }  // ["admin", "dev"]
    return try conn.json(value: ["name": name, "roles": roles.joined(separator: ",")])
}
```

The accessors throw a 400 `NexusHTTPError` for a missing key or a value of another shape, so reading the parameters a
handler needs also validates them. Multipart fields are included once `bodyParser()` has run.

#### Parsing the Body

`bodyParser()` parses JSON, URL-encoded and multipart bodies by `Content-Type` and stores the result in
`conn.parsedJSON`, `conn.bodyParams` and `conn.uploadedFiles`. By default it is lenient: a body it cannot read, or a
content type it does not know, passes through unparsed. `.strict()` is the behaviour of `Plug.Parsers`:

```swift
let app = pipeline([
    bodyParser(.strict(pass: ["text/*"])),
    router.callAsFunction,
])
// invalid JSON                         -> 400
// Content-Type: application/xml        -> 415 (not parsed, not listed in `pass`)
// Content-Type: text/plain             -> passes through
// a body over 8 MB                     -> 413
```

`pass` and `rejectMalformed` are also plain options of `BodyParserConfig`, to turn on one without the other.

#### Uploads on Disk

By default the adapter reads the whole body into memory, within `maxRequestBodySize`, before the pipeline runs. For
large uploads, let it stream multipart bodies instead: `bodyParser()` then writes each file to disk as it arrives, as
`Plug.Upload` does, and keeps only the text fields in memory.

```swift
let adapter = NexusHummingbirdAdapter(plug: app, streamMultipartUpTo: 100_000_000)   // 100 MB

POST("/avatar") { conn in
    guard let path = conn.uploadedFile("avatar")?.path else {   // the file on disk
        throw NexusHTTPError(.badRequest, message: "No avatar")
    }
    try FileManager.default.moveItem(atPath: path, toPath: avatarPath(for: conn))
    return conn.respond(status: .created)
}
```

- A body longer than `streamMultipartUpTo` gets 413, as does one over the `maxBodySize` of `bodyParser`, one of more
  than 1,000 parts, files included, and one whose text fields come to more than 1 MB together.
- The files of a request are deleted when it is over, whether it succeeded or not: move or copy one to keep it.
  Only the server's user can read them. `upload.data` maps the file into memory, and is empty once it is deleted.
  Do not send an upload back in the response, the file is gone before the body is written.
- `upload.filename` is chosen by the client; the file on disk has a random name.
- A streamed body can be read only once, so a multipart body that cannot be read gets 400 even from a lenient
  `bodyParser`. Other content types are still read into memory, within `maxBodySize`.
- Only `bodyParser()` reads a streamed body: `conn.multipartParams()` needs a buffered one.

### Cookies

#### Reading Request Cookies

```swift
GET("/dashboard") { conn in
    let sessionId = conn.reqCookies["session_id"]
    // ...
}
```

#### Setting Response Cookies

```swift
POST("/login") { conn in
    let cookie = Cookie(
        name: "session",
        value: "abc123",
        path: "/",
        maxAge: 86400,
        secure: true,
        httpOnly: true,
        sameSite: .lax
    )
    return conn
        .putRespCookie(cookie)
        .respond(status: .ok, body: .string("Logged in"))
}
```

#### Deleting Cookies

```swift
POST("/logout") { conn in
    return conn
        .deleteRespCookie("session")
        .respond(status: .ok, body: .string("Logged out"))
}
```

#### Signed and Encrypted Cookies

Pass a secret to sign a cookie's value, as `put_resp_cookie` does in Plug with `sign: true`, or to encrypt it, as with
`encrypt: true`. The client can read a signed value but not change it; it can neither read nor change an encrypted
one. The value is tied to the cookie's name, and with a `maxAge` it is refused once the cookie should have expired,
even if the client kept it:

```swift
let remember = Cookie(name: "remember", value: user.id, maxAge: 2_592_000, secure: true, httpOnly: true)
let conn = try conn.putRespCookie(remember, sign: secret)        // or encrypt: secret

// On a later request: nil when missing, altered or expired
let userID = conn.signedReqCookie("remember", secret: secret)    // or encryptedReqCookie
```

The secret must be at least 32 bytes. `previousSecrets:` accepts values made with a former secret while you rotate it.

### Response Headers

```swift
let conn = conn
    .putRespHeader(.init("X-Custom")!, "value")   // Set a header
    .putRespContentType("text/html")               // Set Content-Type
    .deleteRespHeader(.init("X-Old")!)             // Remove a header
    .putStatus(.created)                           // Set status without halting
```

Read request headers:

```swift
let auth = conn.getReqHeader(.authorization)  // String?
let host = conn.host                           // String? from authority
let scheme = conn.scheme                       // String? ("https", "http")
```

### Streaming Responses and SSE

#### Chunked Streaming

```swift
GET("/stream") { conn in
    conn.sendChunked { writer in
        for i in 1...5 {
            try await writer.write("chunk \(i)\n")
            try await Task.sleep(for: .seconds(1))
        }
    }
}
```

#### Server-Sent Events

Use `Connection.sseEvent` to configure the response and write typed events:

```swift
GET("/events") { conn in
    conn.sseEvent { writer in
        for i in 1...10 {
            try await writer.write(SSEEvent(data: "tick \(i)", event: "heartbeat", id: "\(i)"))
            try await Task.sleep(for: .seconds(1))
        }
    }
}
```

Both helpers return a halted connection with a lazy `ResponseBody.producer`. The adapter runs the
producer only while delivering a body; HEAD and bodyless statuses never start it. Await each write
before producing another chunk. Nexus adds no queue or background producer task. Returning completes
the response automatically; throwing aborts it. Keep resource cleanup in `defer`.

To send events as they happen, read a [`PubSub`](#pushing-from-the-server) subscription. It ends when the response
does:

```swift
let news = PubSub<String>()

GET("/events") { conn in
    conn.sseEvent { writer in
        for await headline in await news.subscribe("headlines") {
            try await writer.write(SSEEvent(data: headline))
        }
    }
}

// Anywhere else in the application
await news.broadcast("headlines", "Swift 7 announced")
```

Transport writes and task cancellation can stop a producer. Immediate disconnect notification while
the producer is idle is not guaranteed: send periodic SSE heartbeat comments with
`try await writer.write(": heartbeat\n\n")`, and let write failures propagate. The transport and OS
retain their own bounded buffers; awaiting a write does not mean the client has processed the bytes.

**Migration:** chunked writes now require `try await`. Remove `writer.finish()` and replace
`finish(throwing:)` with `throw`. SSE closures now receive a writer: replace continuation `yield(event)`
with `try await writer.write(event)` and remove surrounding `Task` creation. Exhaustive `ResponseBody`
switches must handle `.producer`. Existing `.stream(AsyncThrowingStream)` remains supported, with its
buffering and producer lifecycle still managed by the caller.

### File Serving

`sendFile` streams file contents in 64 KB chunks, automatically detecting the MIME type from the file extension:

```swift
GET("/download/:filename") { conn in
    let filename = conn.params["filename"] ?? ""
    return try conn.sendFile(path: "/var/www/files/\(filename)")
}
```

Files open when body delivery starts. Each read follows the previous awaited write, and the file closes
on completion or failure. A file that disappears or becomes unreadable after response preparation causes
a stream failure. `chunkSize` must be positive.

`offset` and `length` send one part of the file, as `Plug.Conn.send_file/5` does:

```swift
try conn.sendFile(path: videoPath, offset: 1_000_000, length: 500_000)
```

> **Warning:** `sendFile` does not validate against directory traversal attacks. Always sanitize user-provided paths before passing them to this method. For serving an entire directory safely, use `staticFiles` instead.

### Static File Serving

The `staticFiles` plug maps a URL prefix to a filesystem directory, with path traversal protection, MIME type inference, and extension filtering. This is the Nexus equivalent of Elixir's `Plug.Static`:

```swift
let app = pipeline([
    staticFiles(StaticFilesConfig(at: "/static", from: "./priv/static")),
    router.callAsFunction,
])
// GET /static/css/app.css  -> serves ./priv/static/css/app.css
// GET /static/js/main.js   -> serves ./priv/static/js/main.js
// GET /api/users            -> passes through to router
```

Only GET and HEAD requests are handled. When a file is not found, the plug sets 404 **without halting** -- downstream plugs can still handle the path.
Paths are percent-decoded, so `/static/hello%20world.txt` serves `hello world.txt`; a segment that decodes to `..`, a
slash, a backslash or a NUL byte is refused with 403.

To serve from the root of the site, list what may be served, like `only` and `only_matching` in `Plug.Static`. Any
other request passes through without a look at the disk. `onlyPaths` takes first path segments as they appear in the
URL; `onlyPathPrefixes` serves the first segments starting with one of its prefixes, for digested files at the root:

```swift
let assets = staticFiles(StaticFilesConfig(
    at: "/",
    from: "./public",
    onlyPaths: ["assets", "images", "robots.txt"],
    onlyPathPrefixes: ["favicon"]           // favicon.ico, favicon-3f2a1c.ico
))
```

Extension filtering with `only` and `except`:

```swift
let assets = staticFiles(StaticFilesConfig(
    at: "/assets",
    from: "./public",
    only: ["css", "js", "png", "jpg", "svg", "woff2"]
))
```

Responses are cacheable and seekable, as with `Plug.Static`:

- **Caching.** Each file carries an `ETag` (its size and modification date) and `Cache-Control: public`. A request
  whose `If-None-Match` still matches gets 304 with no body. A URL whose query string starts with `vsn=` names one
  version of a file: it gets `Cache-Control: public, max-age=31536000` and no `ETag`. Both values are configurable.
- **Byte ranges.** A single `Range: bytes=` header gets 206 with `Content-Range`, so browsers can seek in media and
  resume downloads. A range starting past the end gets 416. A range the plug cannot read is ignored.
- **Precompressed files.** With `gzip: true` or `brotli: true`, `app.js.gz` or `app.js.br` is served in place of
  `app.js` to a client that accepts the encoding. The plug does not compress: build the files with your assets.

```swift
let assets = staticFiles(StaticFilesConfig(at: "/assets", from: "./public", gzip: true, brotli: true))
```

`headers` adds response headers to every file served, for example `[.accessControlAllowOrigin: "*"]` for fonts
loaded from another origin.

### Sessions

Nexus provides signed, cookie-based sessions using HMAC-SHA256 via Apple's CryptoKit. Session data is stored in the cookie itself -- signed but not encrypted, unless you pass `encrypt: true`.

#### Setup

```swift
let secret = Data("my-32-byte-minimum-secret-key!!!".utf8)

let app = pipeline([
    sessionPlug(SessionConfig(secret: secret)),
    router.callAsFunction,
])
```

`SessionConfig` supports all standard cookie attributes (`path`, `domain`, `maxAge`, `secure`, `httpOnly`, `sameSite`).

A signed session cannot be altered by the client, but it can be read. `SessionConfig(secret: secret, encrypt: true)`
encrypts the cookie as well (AES-256-GCM), the equivalent of `encryption_salt` in `Plug.Session.COOKIE`. Changing the
option invalidates the sessions already handed out.

To change the secret without signing everyone out, keep the old one in `previousSecrets`, the equivalent of
`rotating_options`. Cookies made with it are still read; cookies are always written with `secret`, so a session moves
to the new secret the next time it changes. Remove the old secret once `maxAge` has passed.

```swift
sessionPlug(SessionConfig(secret: newSecret, previousSecrets: [oldSecret]))
```

#### Server-Side Sessions

Pass a `store` to keep sessions on the server, the equivalent of the `store` option of `Plug.Session`. The cookie then
holds only the session's id, signed with `secret`. The session can outgrow a cookie and the client never sees it.
`clearSession()` deletes it from the store, so a copy of the cookie taken earlier opens nothing, not even in a request
already running with it. `renewSession()` moves it to a new id: call it when a user signs in.

```swift
let sessions = sessionPlug(SessionConfig(secret: secret, store: RedisSessionStore(client: redis)))
```

A store implements three asynchronous methods; an error thrown by one fails the request with 500. `MemorySessionStore`
keeps sessions in the memory of the process, for development and tests.

```swift
struct RedisSessionStore: SessionStore {
    let client: RedisClient   // stands for your Redis client

    func load(id: String) async throws -> [String: String]? {
        try await client.get("session:\(id)").map { try JSONDecoder().decode([String: String].self, from: $0) }
    }
    func save(id: String, data: [String: String], maxAge: Int?) async throws {
        try await client.set("session:\(id)", to: JSONEncoder().encode(data), expiresIn: maxAge)
    }
    func delete(id: String) async throws {
        try await client.delete("session:\(id)")
    }
}
```

With a store, only `sessionPlug` loads the session: `fetchSession(_:)` cannot wait on the store and does nothing.

#### Reading and Writing

```swift
POST("/login") { conn in
    let user = try authenticate(conn)
    return conn
        .putSession(key: "user_id", value: user.id)
        .respond(status: .ok)
}

GET("/profile") { conn in
    guard let userId = conn.getSession("user_id") else {
        return conn.respond(status: .unauthorized)
    }
    let user = try await fetchUser(userId)
    return try conn.json(value: user)
}

POST("/logout") { conn in
    conn.clearSession()
        .respond(status: .ok)
}
```

| Method | Description |
|--------|-------------|
| `getSession(_:)` | Read a value. Returns `nil` if not present. |
| `getSession()` / `getSession(_:default:)` | Read all values or supply a fallback for a missing key. |
| `putSession(key:value:)` | Write a key-value pair. Returns a new connection. |
| `deleteSession(_:)` | Remove a single key. Returns a new connection. |
| `clearSession()` | Remove all data and mark the cookie for deletion. |
| `clearSession(drop: false)` | Remove all data while retaining an empty session cookie. |
| `renewSession()` | Reissue the cookie with the current data. |
| `configureSession(renew:drop:ignore:)` | Control persistence; when combined, renew takes precedence over drop, then ignore. |

Repeated session fetches and repeated use of the same session plug preserve in-request changes and register
one persistence hook. Cookie renewal reissues signed data; it does not invalidate previously issued cookies.

#### MessageSigning

The `MessageSigning` enum provides low-level HMAC-SHA256 sign/verify that can be used independently:

```swift
let token = MessageSigning.sign(payload: Data("user_id=42".utf8), secret: secret)
if let payload = MessageSigning.verify(token: token, secret: secret) {
    // payload is the original Data
}
```

#### Signed Tokens

`SignedToken` hands a client a value it must present later and cannot alter, the equivalent of `Phoenix.Token`. The
value is signed, not encrypted. `salt` names what the token is for: a token signed for one purpose does not verify for
another. `verify` refuses a token older than `maxAge` seconds (one day by default).

```swift
// When rendering the page: a token for the signed-in user
let token = try SignedToken.sign(user.id, secret: secret, salt: "socket")

// When the browser opens its WebSocket with ?token=…
let ws = WS("/ws", onUpgrade: { conn in
    let userID = try SignedToken.verify(
        conn.queryParams["token"] ?? "", as: Int.self, secret: secret, salt: "socket", maxAge: 3600)
    return WSConnection(assigns: ["user_id": userID], send: { _ in })
}, onMessage: { ws, message in
    // ws.assigns["user_id"] is the authenticated user
})
```

`verify` throws `SignedToken.Failure.invalid` or `.expired`. A throwing `onUpgrade` refuses the upgrade. In an HTTP
plug, turn the failure into a response yourself, for example `throw NexusHTTPError(.unauthorized)`.

When the client must not read the value either, `SignedToken.encrypt` and `SignedToken.decrypt` take the same
arguments and fail the same way. A cookie that only your server can read is one of these in a `Cookie`:

```swift
let value = try SignedToken.encrypt(cart, secret: secret, salt: "cart_cookie")
conn = conn.putRespCookie(Cookie(name: "cart", value: value, maxAge: 86_400))

// On a later request
let cart = try? SignedToken.decrypt(conn.reqCookies["cart"] ?? "", as: Cart.self, secret: secret, salt: "cart_cookie")
```

### CSRF Protection

Token-based cross-site request forgery prevention. Requires sessions.

```swift
let app = pipeline([
    sessionPlug(SessionConfig(secret: secret)),
    csrfProtection(),       // must come after sessionPlug
    router.callAsFunction,
])
```

- **GET, HEAD, OPTIONS** -- skip validation, ensure token exists in session
- **POST, PUT, PATCH, DELETE** -- validate token from `_csrf_token` form parameter or `x-csrf-token` header. Returns 403 on mismatch.

Embed the token in forms or JSON responses:

```swift
GET("/form") { conn in
    let (token, conn) = csrfToken(conn: conn)
    let html = """
    <form method="post">
        <input type="hidden" name="_csrf_token" value="\(token)">
        <button>Submit</button>
    </form>
    """
    return conn.respond(status: .ok, body: .string(html))
}
```

Call `conn.deleteCSRFToken()` when a user signs in, so a token handed out before sign-in stops working.

A form that posts to another host takes a token tied to that host, as `get_csrf_token_for` makes in Plug. If it
leaks to the other application, it is useless against this one. `allowHosts` lists the other hosts whose tokens this
application accepts. An entry starting with a dot allows every host that ends with it:

```swift
let (token, conn) = csrfToken(for: "https://uploads.example.com/new", conn: conn)

csrfProtection(CSRFConfig(allowHosts: [".example.com"]))   // on uploads.example.com's side, if it is another app
```

`CSRFConfig(onInvalidToken: .clearSession)` lets an invalid request through with an empty session, in place of
answering 403: the request runs as a signed-out visitor and nothing it does to the session is kept, not even a
`renewSession()` or a drop, so a forged login form cannot sign the user in to the attacker's account. Only the session
is emptied: put `csrfProtection` before any plug that reads the session, such as one that loads the current user. This
suits an API
where the session is one of several ways to authenticate. It is the `with: :clear_session` of `Plug.CSRFProtection`.

### Error Rescue

`NexusHTTPError` can be thrown for convenience when the halt pattern is too verbose. The Hummingbird adapter converts it for you; wrap a pipeline with `rescueErrors(_:)` when you run it without the adapter, in tests for example:

```swift
GET("/users/:id") { conn in
    guard let user = try await findUser(conn.params["id"]) else {
        throw NexusHTTPError(.notFound, message: "User not found")
    }
    return try conn.json(value: user)
}

// Wrap the pipeline
let app = rescueErrors(pipeline([logger, router.callAsFunction]))
```

`rescueErrors` catches `NexusHTTPError` and converts it to a halted response. Other errors propagate to the server adapter, which logs them and responds with a generic 500.

An error of your own can carry its status too, as an implementation of `Plug.Exception` does in Plug: conform it to `HTTPStatusError`, and `rescueErrors`, the adapter, `debugger` and `telemetry` answer with that status. The body is its `message`, empty unless you give one, so nothing the error carries reaches the client by accident:

```swift
struct RecordNotFound: HTTPStatusError {
    let table: String
    var status: HTTPResponse.Status { .notFound }
}

struct RateLimited: HTTPStatusError {
    var status: HTTPResponse.Status { .tooManyRequests }
    var message: String { "Slow down" }
}
```

### Lifecycle Hooks

Register callbacks that run just before the response is sent. Callbacks execute in LIFO order:

```swift
let addTimingHeader: Plug = { conn in
    let start = ContinuousClock.now
    return conn.registerBeforeSend { c in
        let elapsed = ContinuousClock.now - start
        return c.putRespHeader(.init("X-Response-Time")!, "\(elapsed)")
    }
}
```

A callback that waits on I/O is asynchronous: pass an `async` closure to the same `registerBeforeSend`. Asynchronous
callbacks run after the synchronous ones, the last registered first, and an error thrown by one fails the request with
500. Server-side sessions save themselves this way.

`registerBeforeChunk` runs a callback before each chunk of a streamed body, as `register_before_chunk` does in Plug. It
receives the connection as sent and the chunk. A buffered body is sent whole and calls none:

```swift
conn.registerBeforeChunk { conn, chunk in
    metrics.recordBytes(chunk.count, route: conn.requestPath)
}
```

The server adapter calls `connection.runAllBeforeSend()` before serializing the response. An adapter of your own must
call it too: `runBeforeSend()` runs only the synchronous callbacks, and does not set up the before-chunk ones.

### Service Injection

The `assign(_:value:)` plug factory injects any `Sendable` value into `conn.assigns`, making shared services (database repos, API clients, config) available throughout the pipeline without closure capture:

```swift
let spectro = try SpectroClient(...)
let app = pipeline([
    requestId(),
    assign("spectro", value: spectro),
    router.callAsFunction,
])
```

Route handlers read the injected value from assigns:

```swift
GET("/donuts") { conn in
    let spectro = conn.assigns["spectro"] as! SpectroClient
    let donuts = try await spectro.repository().all(Donut.self)
    return try conn.json(value: donuts)
}
```

A closure-based variant evaluates lazily per request:

```swift
assign("trace_id") { UUID().uuidString }
```

Combine with typed assigns (below) for compile-time-safe access.

### Typed Assigns

The `AssignKey` protocol provides type-safe access to connection assigns, replacing stringly-typed casts with compile-time-checked subscripts:

```swift
// Define a key
enum SpectroKey: AssignKey {
    typealias Value = SpectroClient
}

// Write -- typed
conn = conn.assign(SpectroKey.self, value: spectro)

// Read -- typed, no cast needed
let spectro = conn[SpectroKey.self]  // SpectroClient?
```

#### Built-in Keys

Nexus provides typed keys for values set by built-in plugs:

| Key | Value Type | Set by |
|-----|-----------|--------|
| `RequestIdKey` | `String` | `requestId()` plug |
| `SessionKey` | `[String: String]` | Session plug |
| `RemoteIPKey` | `String` | Server adapter |

Convenience accessors on `Connection`:

```swift
conn.requestId  // String? -- shorthand for conn[RequestIdKey.self]
conn.session    // [String: String]?
conn.remoteIP   // String?
conn.peerData   // PeerData? -- the socket's peer (address, port), which rewriteOn leaves alone
```

#### Backward Compatibility

Typed and string-based APIs share the same underlying `assigns` dictionary. Both read and write patterns coexist -- consumers migrate at their own pace:

```swift
// Typed write, string read
conn = conn.assign(RequestIdKey.self, value: "abc")
conn.assigns["RequestIdKey"] as? String  // "abc"

// String write, typed read
conn = conn.assign(key: "RequestIdKey", value: "xyz")
conn[RequestIdKey.self]  // "xyz"
```

### WebSocket

Nexus provides WebSocket support with functional handlers, consistent with the Plug philosophy. WebSocket types live in Nexus core; the upgrade mechanism lives in NexusHummingbird.

#### Core Types

| Type | Description |
|------|-------------|
| `WSMessage` | Enum: `.text(String)`, `.binary(Data)`, `.ping`, `.pong`, `.close(code:reason:)` |
| `WSConnection` | Carries an `id`, `assigns` from the HTTP upgrade and a `send` function |
| `WSHandler` | `@Sendable (WSConnection, WSMessage) async throws -> Void` |
| `WSConnectHandler` | `@Sendable (Connection) async throws -> WSConnection` |
| `WSOpenHandler` | `@Sendable (WSConnection) async throws -> Void` |
| `WSCloseHandler` | `@Sendable (WSConnection) async -> Void` |
| `WSPushHandler` | `@Sendable (WSConnection) async throws -> Void` |
| `PubSub<Message>` | Actor: `subscribe(_:as:)`, `broadcast(_:_:except:)`, `subscriberCount(_:)` |

#### Defining WebSocket Routes

Use the `WS()` builder to create WebSocket routes. The `onUpgrade` closure inspects the HTTP `Connection` (with all assigns from upstream plugs) and returns a `WSConnection`. Throw to reject the upgrade.

```swift
import NexusRouter

let echo = WS("/ws/echo", onUpgrade: { conn in
    // Authenticate, extract params, propagate assigns
    WSConnection(assigns: conn.assigns, send: { _ in })
}, onMessage: { ws, message in
    switch message {
    case .text(let text):
        try await ws.send(.text("Echo: \(text)"))
    case .binary(let data):
        try await ws.send(.binary(data))
    default:
        break
    }
})
```

`host` limits WebSocket routes to one host, or to every host starting with a prefix that ends with a dot, as it does
for HTTP routes. A request for another host tries the routes that follow:

```swift
let sockets = host("api.") { [echo] } + [WS("/ws/status", onUpgrade: upgrade, onMessage: status)]
let app = Application(responder: adapter, server: .nexusWebSocket(routes: sockets))
```

#### Pushing from the Server

`push` runs for as long as the connection is open, next to the message loop, and sends the messages the client did not
ask for. It is cancelled when the connection ends. When it returns, the server closes the connection; when it throws,
the server logs the error and closes it.

`PubSub` is where those messages come from: a hub inside the process, the local half of `Phoenix.PubSub`. Each
subscriber has its own buffer and `broadcast` only fills it, so a client that stops reading cannot hold back the
others.

```swift
let hub = PubSub<WSMessage>()

let chat = WS(
    "/ws/:room",
    onUpgrade: { conn in
        WSConnection(assigns: ["topic": "room:\(conn.params["room"] ?? "lobby")"], send: { _ in })
    },
    onMessage: { ws, message in
        // To everyone in the room but the sender
        await hub.broadcast(ws.assigns["topic"] as? String ?? "", message, except: ws.id)
    },
    push: { ws in
        for await message in await hub.subscribe(ws.assigns["topic"] as? String ?? "", as: ws.id) {
            try await ws.send(message)
        }
    }
)

// Anywhere else in the application
await hub.broadcast("room:lobby", .text("The server restarts in a minute"))
```

There is nothing to unsubscribe: a subscription ends with the task that reads it.

A subscriber that falls more than `buffer` messages behind (1024 by default, see `PubSub(buffer:)`) is cut off. Its
stream ends once it has read what was already waiting, `push` returns and the connection closes, so the client
reconnects instead of silently missing messages. This also applies to a burst: broadcasting more than `buffer` messages
faster than clients can receive them disconnects them, so raise the buffer or pace the burst.

`onOpen` and `onClose` bracket the connection, for what is not a message: presence, counters, cleanup. `onOpen` runs
once before the first message and throwing from it closes the connection. `onClose` runs once however the connection
ends.

> **Warning:** Do not keep connections in a collection and `await ws.send` on each of them in turn. One client that
> stops reading blocks the loop, and every client after it stops receiving.

A `PubSub` reaches the subscribers of its own process. An application that runs several instances has to relay
broadcasts between them.

#### Running with Hummingbird

Register WebSocket routes via `.nexusWebSocket()` server builder. Non-WebSocket requests fall through to the normal HTTP responder:

```swift
import NexusHummingbird
import Hummingbird

let wsRoutes = [echo]
let adapter = NexusHummingbirdAdapter(plug: myPipeline)

let app = Application(
    responder: adapter,
    server: .nexusWebSocket(routes: wsRoutes, plug: myPipeline)
)
try await server.runService()
```

The optional `plug:` parameter runs the HTTP pipeline on upgrade requests, so authentication, session, and request-ID plugs populate `Connection.assigns` before the `WSConnectHandler` runs.

Hummingbird accepts WebSocket frames of up to 16 KB by default and closes the connection on a larger one. Raise the
limit with `.nexusWebSocket(routes: wsRoutes, configuration: .init(maxFrameSize: 1 << 20))`.

### Configurable Plugs

For plugs that need a one-time configuration phase (option validation, expensive setup), implement `ConfigurablePlug`:

```swift
struct SecurityHeaders: ConfigurablePlug {
    let includeHSTS: Bool

    init(options: Bool) {
        self.includeHSTS = options
    }

    func call(_ connection: Connection) async throws -> Connection {
        var conn = connection
        conn.response.headerFields[.xContentTypeOptions] = "nosniff"
        if includeHSTS {
            conn.response.headerFields[.strictTransportSecurity] = "max-age=31536000"
        }
        return conn
    }
}

// Bridge to Plug with asPlug()
let securityPlug = try SecurityHeaders(options: true).asPlug()
let app = pipeline([securityPlug, router.callAsFunction])
```

### Running with Hummingbird

`NexusHummingbirdAdapter` implements Hummingbird's `HTTPResponder` protocol:

```swift
import Hummingbird
import Nexus
import NexusRouter
import NexusHummingbird

let router = Router {
    GET("/") { conn in
        conn.respond(status: .ok, body: .string("Hello from Nexus!"))
    }
}

let app = rescueErrors(pipeline([
    requestId(),
    requestLogger(),
    corsPlug(CORSConfig(allowedOrigin: "https://example.com")),
    router.callAsFunction,
]))

let adapter = NexusHummingbirdAdapter(
    plug: app,
    maxRequestBodySize: 4_194_304  // 4 MB (default)
)

let server = Application(responder: adapter)
try await server.runService()
```

The adapter:

1. Converts a Hummingbird `Request` into a Nexus `Connection` (buffering the body up to `maxRequestBodySize`)
2. Populates `connection.remoteIP` from the NIO channel
3. Runs the plug pipeline
4. Calls `runBeforeSend()` for lifecycle hooks
5. Converts the resulting `Connection` back to a Hummingbird `Response`
6. Answers a thrown `NexusHTTPError` with its status and message; logs any other thrown error and returns a generic 500

## Built-in Plugs

| Plug | Description | Usage |
|------|-------------|-------|
| `assign()` | Injects a `Sendable` value into assigns. Static and closure-based overloads. | `assign("db", value: repo)` or `assign("id") { UUID().uuidString }` |
| `requestLogger()` | Logs `METHOD /path -> STATUS (Xms)` via a configurable logger closure. Uses `beforeSend` to capture the final status. | `requestLogger()` or `requestLogger { msg in myLogger.info(msg) }` |
| `requestId()` | Keeps the request's `X-Request-Id` when it is 20 to 200 bytes long, otherwise generates a UUID. Sets the `X-Request-Id` response header, stores in `assigns["request_id"]` and `RequestIdKey`. | `requestId()` or `requestId(generator: { customId() })` |
| `corsPlug()` | Adds `Access-Control-*` headers. Handles OPTIONS preflight with 204 No Content. | `corsPlug()` or `corsPlug(CORSConfig(allowedOrigin: "https://example.com"))` |
| `basicAuth()` | Parses `Authorization: Basic` header. Validates with a closure, or against one fixed pair compared in constant time. Returns 401 with `WWW-Authenticate` on failure. Stores username in `assigns["basic_auth_username"]`. `conn.parseBasicAuth()`, `conn.requestBasicAuth()` and `encodeBasicAuth()` are the building blocks. | `basicAuth(username: "admin", password: secret)` or `basicAuth { user, pass in try await check(user, pass) }` |
| `sslRedirect()` | Redirects non-HTTPS requests to HTTPS (301 for GET and HEAD, 307 otherwise) and sends `Strict-Transport-Security` on HTTPS responses. `localhost` and `127.0.0.1` are left alone by default. | `sslRedirect()` or `sslRedirect(expires: 300, excludePaths: ["/health"])` |
| `sessionPlug()` | Signed cookie-based sessions with HMAC-SHA256 (CryptoKit), or sessions kept in a `SessionStore` with only their id in the cookie. Reads/writes session data via `beforeSend`. | `sessionPlug(SessionConfig(secret: mySecret))` |
| `csrfProtection()` | Token-based CSRF prevention. Validates on POST/PUT/PATCH/DELETE. Requires `sessionPlug`. | `csrfProtection()` or `csrfProtection(CSRFConfig(formParam: "authenticity_token"))` |
| `staticFiles()` | Serves a directory of static files from a URL prefix. Path traversal protection, extension filtering, `ETag` revalidation, byte ranges, precompressed `.gz` and `.br` files. | `staticFiles(StaticFilesConfig(at: "/static", from: "./public"))` |
| `rescueErrors()` | Catches `NexusHTTPError` and converts to halted responses. Non-Nexus errors propagate. | `rescueErrors(pipeline([...]))` |

## Testing

Nexus uses [Swift Testing](https://developer.apple.com/documentation/testing/) (`import Testing`), not XCTest.

### Running Tests

```bash
# Run all tests
swift test

# Run only core tests
swift test --filter NexusTests

# Run only router tests
swift test --filter NexusRouterTests

# Run Hummingbird adapter tests
swift test --filter NexusHummingbirdTests
```

### Using TestConnection

The `NexusTest` target provides `TestConnection` builders that eliminate `HTTPRequest` boilerplate:

```swift
import Testing
import Nexus
import NexusTest

@Suite("MyMiddleware")
struct MyMiddlewareTests {

    @Test("test_myPlug_validRequest_returns200")
    func test_myPlug_validRequest_returns200() async throws {
        let conn = TestConnection.build(method: .get, path: "/health")
        let result = try await myPlug(conn)
        #expect(result.response.status == .ok)
    }

    @Test("test_myPlug_withJsonBody_decodesCorrectly")
    func test_myPlug_withJsonBody_decodesCorrectly() async throws {
        let conn = TestConnection.buildJSON(
            method: .post,
            path: "/users",
            json: #"{"name":"Alice","email":"alice@example.com"}"#
        )
        let result = try await myPlug(conn)
        #expect(result.response.status == .created)
    }

    @Test("test_myPlug_withFormBody_parsesParams")
    func test_myPlug_withFormBody_parsesParams() async throws {
        let conn = TestConnection.buildForm(
            method: .post,
            path: "/login",
            form: "username=admin&password=secret"
        )
        #expect(conn.formParams["username"] == "admin")
    }
}
```

`NexusTest` also has the helpers of `Plug.Test`:

```swift
let conn = Connection.make(path: "/account")
    .initTestSession(["user_id": "42"])       // init_test_session: no cookie round trip
    .putReqCookie("theme", "dark")            // put_req_cookie; deleteReqCookie removes one
    .putPeerData(PeerData(address: "203.0.113.9", port: 50_000))   // put_peer_data

let result = try await app(conn).runAllBeforeSend()
let chunks = try await result.sentChunks()    // sent_chunks: each chunk of a streamed body
let body = try await result.sentBody()        // the chunks joined
```

A session plug keeps a session set by `initTestSession` in place of the one its cookie names. `sentChunks()` reads the
body as an adapter does; call `runAllBeforeSend()` first, so before-send and before-chunk callbacks run as they would.
Informational responses sent with `inform` are in `conn.informationalResponses`.

### Test Naming Convention

Tests follow the pattern `test_<subject>_<scenario>_<expectation>` and are grouped with `@Suite("TypeName")`.

### Testing Patterns for Sendable

When testing plugs that capture state in `@Sendable` closures, use actors instead of mutable variables to satisfy strict concurrency:

```swift
actor LogCapture {
    var lines: [String] = []
    func append(_ line: String) { lines.append(line) }
}

@Test("test_requestLogger_logsRequestDetails")
func test_requestLogger_logsRequestDetails() async throws {
    let capture = LogCapture()
    let logger = requestLogger { line in
        Task { await capture.append(line) }
    }
    // ...
}
```

## Available Commands

| Command | Description |
|---------|-------------|
| `swift build` | Build all library targets |
| `swift test` | Run all test suites |
| `swift test --filter NexusTests` | Run core tests only |
| `swift test --filter NexusRouterTests` | Run router tests only |
| `swift test --filter NexusHummingbirdTests` | Run adapter tests only |
| `swift package resolve` | Fetch/update dependencies |
| `swift package clean` | Remove build artifacts |

## CI

GitHub Actions runs on every push and pull request to `main`:

| Job | Platform | What it does |
|-----|----------|-------------|
| **Build (macOS)** | macOS 15 | `swift build` + `swift build --build-tests` |
| **Build (Linux)** | Ubuntu (swift:6.1) | `swift build` |
| **Test** | Ubuntu (swift:6.1) | `swift test` with NIO teardown crash resilience |

Configuration: [`.github/workflows/ci.yml`](.github/workflows/ci.yml)

## Architecture Decision Records

The `Docs/ADR/` directory contains Architecture Decision Records documenting key design choices:

| ADR | Title | Summary |
|-----|-------|---------|
| [ADR-001](Docs/ADR/ADR-001.md) | Use swift-http-types | Adopt Apple's HTTP primitives instead of rolling custom types. Zero-dep interop with Hummingbird and Swift OpenAPI. |
| [ADR-002](Docs/ADR/ADR-002.md) | Body is an enum | `RequestBody`/`ResponseBody` as enums with `.empty`, `.buffered`, `.stream` cases. Exhaustive switch prevents ignoring streaming. |
| [ADR-003](Docs/ADR/ADR-003.md) | Plug is a function typealias | `Plug` is `@Sendable (Connection) async throws -> Connection`, not a protocol. Zero boilerplate, trivially composable. |
| [ADR-004](Docs/ADR/ADR-004.md) | Throws vs halting | HTTP errors halt; infrastructure failures throw. Clear separation of intentional responses from unexpected failures. |
| [ADR-005](Docs/ADR/ADR-005.md) | Three-target layout | One repo, three library targets. Consumers only pull dependencies they use. |
| [ADR-006](Docs/ADR/ADR-006.md) | Lifecycle hooks + ConfigurablePlug | `beforeSend` callbacks for final-response modification. `ConfigurablePlug` protocol for two-phase init/call. |
| [ADR-007](Docs/ADR/ADR-007.md) | Connection parity and HTTP semantics | Parameter precedence, session persistence, zlib compression, and adapter behavior. |
| [ADR-008](Docs/ADR/ADR-008.md) | Response producers follow transport demand | Lazy producers, awaited writes, automatic completion, and explicit disconnect limits. |

Consult these before changing API shape or introducing new architectural patterns.

## Contributing

See [CONTRIBUTING.md](CONTRIBUTING.md) for the full guide. Key points:

- No force unwraps (`!`) anywhere in the codebase
- No new `@unchecked Sendable` in the `Nexus` core target (`JSONValue` is the one documented exception)
- All public symbols require `///` doc comments
- Tests follow `test_<subject>_<scenario>_<expectation>` naming
- Conventional commits: `feat:`, `fix:`, `refactor:`, `test:`, `docs:`, `ci:`, `chore:`
- 120-character line limit, 4-space indentation, trailing commas

### Pull Request Checklist

- [ ] `swift build` passes with zero warnings
- [ ] `swift test` passes
- [ ] New public symbols have doc comments
- [ ] No force unwraps introduced
- [ ] No `@unchecked Sendable` added to the `Nexus` target
- [ ] Tests follow the naming convention
- [ ] ADR included if the change affects architecture or API shape

## License

Nexus is released under the [MIT License](LICENSE).
