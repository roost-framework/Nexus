# Static Files

Serve an entire directory of static assets from a URL prefix.

## Overview

The ``staticFiles(_:)`` plug maps a URL prefix to a filesystem directory and
serves matching files. This is the Nexus equivalent of Elixir's `Plug.Static`.

Unlike ``Connection/sendFile(path:contentType:offset:length:chunkSize:)`` which serves
individual files, `staticFiles` handles an entire directory tree with
automatic MIME type detection, path traversal protection, and extension
filtering.

## Basic Usage

```swift
let app = pipeline([
    staticFiles(StaticFilesConfig(at: "/static", from: "./priv/static")),
    router.callAsFunction,
])
```

With this configuration:
- `GET /static/css/app.css` serves `./priv/static/css/app.css`
- `GET /static/js/main.js` serves `./priv/static/js/main.js`
- `GET /static/images/logo.png` serves `./priv/static/images/logo.png`
- `GET /api/users` passes through to the router

## Configuration

```swift
let config = StaticFilesConfig(
    at: "/assets",              // URL prefix to match
    from: "./public",           // Filesystem root (resolved to absolute at init)
    only: ["css", "js", "png"], // Optional: only serve these extensions
    except: ["exe", "sh"],      // Optional: never serve these extensions
    chunkSize: 65_536           // Bytes per stream chunk (default)
)
```

### Extension Filtering

Use `only` to restrict which file types are served:

```swift
// Only serve web assets
let assets = staticFiles(StaticFilesConfig(
    at: "/static",
    from: "./public",
    only: ["css", "js", "png", "jpg", "svg", "woff2"]
))
```

Use `except` to block specific types:

```swift
// Serve everything except executables
let files = staticFiles(StaticFilesConfig(
    at: "/files",
    from: "./uploads",
    except: ["exe", "sh", "bat"]
))
```

### Serving from the Root

Served from `"/"`, the plug would look up every request on disk. List what may
be served instead, as `only` and `only_matching` do in `Plug.Static`:

```swift
let assets = staticFiles(StaticFilesConfig(
    at: "/",
    from: "./public",
    onlyPaths: ["assets", "images", "robots.txt"],
    onlyPathPrefixes: ["favicon"]   // favicon.ico, favicon-3f2a1c.ico
))
```

`onlyPaths` names first path segments, as they appear in the URL.
`onlyPathPrefixes` also serves the first segments that start with one of its
prefixes, for digested files at the root. Any other request passes through
untouched, without a look at the disk.

## Behavior

### Methods

Only **GET** and **HEAD** requests are handled. All other methods (POST, PUT,
DELETE, etc.) pass through to downstream plugs unchanged.

HEAD requests return the same headers as GET but with an empty body.

### Caching

Every file is sent with an `ETag` made of its size and modification date, and
`Cache-Control: public`. The browser keeps the file and asks again with
`If-None-Match`; when the file has not changed the plug answers **304 Not
Modified** with no body.

A request whose query string starts with `vsn=` names one version of a file,
as in `/static/app.js?vsn=3f2a`. It is sent without an `ETag` and with
`Cache-Control: public, max-age=31536000`, so the browser does not ask again.
Both headers are configurable through ``StaticFilesConfig``.

### Byte Ranges

Responses carry `Accept-Ranges: bytes`. A request with one `Range: bytes=`
header gets **206 Partial Content** and a `Content-Range`, which is what lets a
browser seek in audio and video or resume a download. A range that starts past
the end of the file gets **416**. A range the plug cannot read (several
ranges, another unit, a malformed one) is ignored and the whole file is sent.

### Precompressed Files

With `gzip: true` or `brotli: true`, the plug looks for `<file>.gz` or
`<file>.br` next to the requested file and serves it, with the matching
`Content-Encoding`, to a client whose `Accept-Encoding` allows it. Brotli is
preferred when both exist. The plug never compresses anything itself: produce
the compressed files when you build your assets.

```swift
let assets = staticFiles(StaticFilesConfig(
    at: "/assets",
    from: "./public",
    gzip: true,
    brotli: true
))
```

Range requests always address the uncompressed file.

### File Not Found

When a requested file does not exist, the plug sets the status to **404 but
does not halt**. This matches Elixir's `Plug.Static` behavior and allows
downstream plugs (like a router) to handle the path.

```swift
// Static files first, router as fallback
let app = pipeline([
    staticFiles(StaticFilesConfig(at: "/", from: "./public")),
    router.callAsFunction,  // handles paths not found as static files
])
```

### Security

The plug includes multiple layers of path traversal protection:

1. **Segment check** — each segment is percent-decoded, and one that is `..`
   or decodes to a slash, a backslash or a NUL byte is refused with 403
   Forbidden. A malformed percent sequence gets 400 Bad Request.
2. **Hidden paths** — a segment starting with a dot, such as `.env` or `.git`,
   is never served; `.well-known` is the exception.
3. **Normalized path validation** — the normalized path must still be under
   the configured root directory. Symbolic links inside the root are followed,
   as in `Plug.Static`: do not link to files that must stay private.

### MIME Types

Content types are inferred automatically from file extensions using the same
internal MIME type table used by
``Connection/sendFile(path:contentType:offset:length:chunkSize:)``.

## Topics

### API
- ``StaticFilesConfig``
- ``staticFiles(_:)``
