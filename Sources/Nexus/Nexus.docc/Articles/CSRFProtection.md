# CSRF Protection

Prevent cross-site request forgery attacks with token-based validation.

## Overview

The CSRF protection plug generates a random token, stores it in the session,
and validates it on state-changing requests (POST, PUT, PATCH, DELETE). This
is the Nexus equivalent of Elixir's `Plug.CSRFProtection`.

CSRF protection **requires sessions** — the ``sessionPlug(_:)`` must appear
earlier in the pipeline.

## Setup

```swift
let app = pipeline([
    sessionPlug(SessionConfig(secret: mySecret)),
    csrfProtection(),       // must come after sessionPlug
    router.callAsFunction,
])
```

## How It Works

### Safe Methods (GET, HEAD, OPTIONS)

These methods skip validation. The plug ensures a CSRF token exists in the
session (generating one if needed) and passes through.

### State-Changing Methods (POST, PUT, PATCH, DELETE)

The plug looks for the submitted token in two places:

1. **Form parameter** — `_csrf_token` in the request body (for HTML forms),
   URL-encoded or `multipart/form-data`, read from ``Connection/formParams``
2. **HTTP header** — `x-csrf-token` (for JavaScript/API clients)

If the submitted token matches the session token, the request passes through.
If it does not match (or no token was submitted), the plug returns
**403 Forbidden** and halts.

## Embedding the Token

Use ``csrfToken(conn:config:)`` to get the current token for embedding in
forms or JSON responses:

```swift
GET("/form") { conn in
    let (token, conn) = csrfToken(conn: conn)
    let html = """
    <form method="post" action="/submit">
        <input type="hidden" name="_csrf_token" value="\(token)">
        <button type="submit">Submit</button>
    </form>
    """
    return conn.respond(status: .ok, body: .string(html))
}
```

For JSON APIs, return the token in the response body:

```swift
GET("/api/csrf-token") { conn in
    let (token, conn) = csrfToken(conn: conn)
    return try conn.json(value: ["csrf_token": token])
}
```

The token returned by `csrfToken` is masked: the session token XORed with a
fresh random pad, as `Plug.CSRFProtection` does. Every call returns a
different string, so a compressed page that embeds it does not leak the
session token (BREACH). Every masked token stays valid for the session.

The client then includes the token in subsequent requests via the
`x-csrf-token` header:

```javascript
fetch('/api/data', {
    method: 'POST',
    headers: { 'x-csrf-token': csrfToken },
    body: JSON.stringify(data)
})
```

## Configuration

``CSRFConfig`` lets you customize the session key, form parameter name,
and header name:

```swift
let csrf = csrfProtection(CSRFConfig(
    sessionKey: "_my_csrf",         // Default: "_csrf_token"
    formParam: "authenticity_token", // Default: "_csrf_token"
    headerName: "x-csrf-token"      // Default: "x-csrf-token"
))
```

### Invalid Requests

By default a request whose token is missing or wrong is answered 403. With
`onInvalidToken: .clearSession` it goes through with an empty session
instead: it runs as a signed-out visitor, and nothing it does to the session
is kept, not even a renewal or a drop, so a forged form cannot sign the
user in to another account or out of their own. Only the session is
emptied: put `csrfProtection` before any plug that reads the session, such
as one that loads the current user, or that plug will have acted on the
real session already. Use it when the session is one of several ways to authenticate,
such as an API that also accepts tokens.

```swift
let csrf = csrfProtection(CSRFConfig(onInvalidToken: .clearSession))
```

### Forms That Post to Another Host

A form whose action is on another host, `https://uploads.example.com/new`
say, takes a token from ``csrfToken(for:conn:config:)``. The token names
that host, and ``csrfProtection(_:)`` accepts it only on that host, or on
one listed in ``CSRFConfig/allowHosts``. A token that leaks to the other
host is then useless against this one. For a path, the function returns
the usual token.

```swift
let (token, conn) = csrfToken(for: "https://uploads.example.com/new", conn: conn)
```

An entry of `allowHosts` that starts with a dot allows every host ending
with it: `".example.com"` allows `api.example.com`, not `example.com`.

### Signing In

Call ``Connection/deleteCSRFToken(_:)`` when a user signs in. A token handed
out before sign-in may be known to someone else; the next call to
``csrfToken(conn:config:)`` makes a new one.

## Topics

### API
- ``CSRFConfig``
- ``csrfProtection(_:)``
- ``csrfToken(conn:config:)``
- ``csrfToken(for:conn:config:)``
- ``Connection/deleteCSRFToken(_:)``
