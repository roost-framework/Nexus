import Foundation
import Hummingbird
import HummingbirdTesting
import HummingbirdWSTesting
import Nexus
import NexusHummingbird
import NexusRouter
import Testing

/// Records what the server-side handlers saw and keeps the open connections,
/// as an application's own registry would.
private actor Hub {
    private(set) var events: [String] = []
    private var connections: [WSConnection] = []

    func record(_ event: String) { events.append(event) }
    func join(_ ws: WSConnection) { connections.append(ws) }
    func broadcast(_ text: String) async throws {
        for ws in connections { try await ws.send(.text(text)) }
    }
}

/// Lets a server handler wait until the test client is listening.
///
/// The test client drops frames that reach it before its handler runs: about
/// twice in a thousand connections when the server speaks first. A plain TCP
/// client receives them every time, so the server is not at fault, but a test
/// whose server speaks first must not depend on that window.
private struct ClientListening: Sendable {
    private let stream: AsyncStream<Void>
    private let continuation: AsyncStream<Void>.Continuation

    init() {
        (stream, continuation) = AsyncStream<Void>.makeStream()
    }

    func signal() { continuation.yield() }
    func wait() async { for await _ in stream { break } }
}

@Suite("WebSocket adapter")
struct WebSocketAdapterTests {

    private let upgrade: WSConnectHandler = { conn in
        WSConnection(assigns: conn.assigns, send: { _ in })
    }

    private func app(_ route: WSRoute) -> some ApplicationProtocol {
        Application(
            responder: NexusHummingbirdAdapter(plug: { $0 }),
            server: .nexusWebSocket(routes: [route])
        )
    }

    @Test(.timeLimit(.minutes(1)))
    func test_webSocket_onMessage_echoes() async throws {
        let route = WS("/ws/echo", onUpgrade: upgrade, onMessage: { ws, message in
            if case .text(let text) = message { try await ws.send(.text("Echo: \(text)")) }
        })

        try await app(route).test(.live) { client in
            try await client.ws("/ws/echo") { inbound, outbound, _ in
                try await outbound.write(.text("hi"))
                var messages = inbound.messages(maxSize: .max).makeAsyncIterator()
                let reply = try await messages.next()
                #expect(reply == .text("Echo: hi"))
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func test_webSocket_hostRoutes_upgradeOnlyForTheirHost() async throws {
        func replying(_ text: String) -> WSRoute {
            WS("/ws/who", onUpgrade: upgrade, onMessage: { ws, _ in try await ws.send(.text(text)) })
        }
        // The test client connects to localhost.
        let routes = host("api.") { [replying("api")] } + host("localhost") { [replying("local")] }
        let app = Application(
            responder: NexusHummingbirdAdapter(plug: { $0 }),
            server: .nexusWebSocket(routes: routes)
        )

        try await app.test(.live) { client in
            try await client.ws("/ws/who") { inbound, outbound, _ in
                try await outbound.write(.text("?"))
                var messages = inbound.messages(maxSize: .max).makeAsyncIterator()
                #expect(try await messages.next() == .text("local"))
            }
        }

        let elsewhere = Application(
            responder: NexusHummingbirdAdapter(plug: { $0 }),
            server: .nexusWebSocket(routes: host("api.") { [replying("api")] })
        )
        try await elsewhere.test(.live) { client in
            await #expect(throws: (any Error).self) {
                try await client.ws("/ws/who") { _, _, _ in }
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func test_webSocket_lifecycle_opensPushesAndCloses() async throws {
        let hub = Hub()
        let listening = ClientListening()
        let (closed, closedSignal) = AsyncStream<Void>.makeStream()
        let route = WS(
            "/ws/feed",
            onUpgrade: upgrade,
            onOpen: { ws in
                await hub.record("open")
                await hub.join(ws)
                await listening.wait()
                try await ws.send(.text("ready"))
            },
            onMessage: { _, _ in },
            onClose: { _ in
                await hub.record("close")
                closedSignal.yield()
            }
        )

        try await app(route).test(.live) { client in
            try await client.ws("/ws/feed") { inbound, _, _ in
                listening.signal()
                var messages = inbound.messages(maxSize: .max).makeAsyncIterator()
                let ready = try await messages.next()
                #expect(ready == .text("ready"))

                // The server pushes although the client has sent nothing.
                try await hub.broadcast("news")
                let news = try await messages.next()
                #expect(news == .text("news"))
            }
            // The client has hung up: the server is told.
            for await _ in closed { break }
        }

        let events = await hub.events
        #expect(events == ["open", "close"])
    }

    @Test(.timeLimit(.minutes(1)))
    func test_webSocket_push_feedsARoomAndForgetsItsClients() async throws {
        let hub = PubSub<WSMessage>()
        let listening = ClientListening()
        let (heard, heardSignal) = AsyncStream<Void>.makeStream()
        let route = WS(
            "/ws/:room",
            onUpgrade: { conn in
                WSConnection(assigns: ["topic": "room:\(conn.params["room"] ?? "")"], send: { _ in })
            },
            onMessage: { ws, message in
                // Everyone in the room but the sender.
                await hub.broadcast(ws.assigns["topic"] as? String ?? "", message, except: ws.id)
            },
            push: { ws in
                for await message in await hub.subscribe(ws.assigns["topic"] as? String ?? "", as: ws.id) {
                    try await ws.send(message)
                }
            }
        )

        try await app(route).test(.live) { client in
            try await withThrowingTaskGroup(of: Void.self) { group in
                group.addTask {
                    try await client.ws("/ws/lobby") { inbound, _, _ in
                        listening.signal()
                        var messages = inbound.messages(maxSize: .max).makeAsyncIterator()
                        let first = try await messages.next()
                        heardSignal.yield()
                        let second = try await messages.next()
                        #expect(first == .text("hello"))
                        #expect(second == .text("bye"))
                    }
                }
                while await hub.subscriberCount("room:lobby") < 1 { try await Task.sleep(for: .milliseconds(5)) }
                await listening.wait()
                group.addTask {
                    try await client.ws("/ws/lobby") { inbound, outbound, _ in
                        try await outbound.write(.text("hello"))
                        var messages = inbound.messages(maxSize: .max).makeAsyncIterator()
                        // Its own "hello" does not come back.
                        let first = try await messages.next()
                        #expect(first == .text("bye"))
                    }
                }
                while await hub.subscriberCount("room:lobby") < 2 { try await Task.sleep(for: .milliseconds(5)) }
                for await _ in heard { break }
                await hub.broadcast("room:lobby", .text("bye"))
                try await group.waitForAll()
            }
            // Both clients hung up. Nothing unsubscribed them by hand.
            while await hub.subscriberCount("room:lobby") != 0 { try await Task.sleep(for: .milliseconds(5)) }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func test_webSocket_pushReturns_closesTheConnection() async throws {
        let listening = ClientListening()
        let route = WS("/ws/once", onUpgrade: upgrade, onMessage: { _, _ in }, push: { ws in
            await listening.wait()
            try await ws.send(.text("only"))
        })

        try await app(route).test(.live) { client in
            let close = try await client.ws("/ws/once") { inbound, _, _ in
                listening.signal()
                var messages = inbound.messages(maxSize: .max).makeAsyncIterator()
                let only = try await messages.next()
                let end = try await messages.next()
                #expect(only == .text("only"))
                #expect(end == nil)
            }
            #expect(close?.closeCode == .normalClosure)
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func test_webSocket_pushThrows_closesAndCallsOnClose() async throws {
        struct Broken: Error {}
        let listening = ClientListening()
        let (closed, closedSignal) = AsyncStream<Void>.makeStream()
        let route = WS(
            "/ws/broken",
            onUpgrade: upgrade,
            onMessage: { _, _ in },
            onClose: { _ in closedSignal.yield() },
            push: { _ in
                await listening.wait()
                throw Broken()
            }
        )

        try await app(route).test(.live) { client in
            let close = try await client.ws("/ws/broken") { inbound, _, _ in
                listening.signal()
                for try await _ in inbound.messages(maxSize: .max) {}
            }
            #expect(close?.closeCode == .unexpectedServerError)
            for await _ in closed { break }
        }
    }

    /// The Phoenix pattern: the page carries a token, the socket presents it in its URL.
    @Test(.timeLimit(.minutes(1)))
    func test_webSocket_signedToken_authorizesTheUpgrade() async throws {
        let secret = Data(repeating: 7, count: 32)
        let listening = ClientListening()
        let route = WS(
            "/ws/me",
            onUpgrade: { conn in
                let user = try SignedToken.verify(
                    conn.queryParams["token"] ?? "", as: Int.self, secret: secret, salt: "socket")
                return WSConnection(assigns: ["user": user], send: { _ in })
            },
            onOpen: { ws in
                await listening.wait()
                try await ws.send(.text("user \(ws.assigns["user"] as? Int ?? 0)"))
            },
            onMessage: { _, _ in }
        )
        let token = try SignedToken.sign(42, secret: secret, salt: "socket")

        try await app(route).test(.live) { client in
            try await client.ws("/ws/me?token=\(token)") { inbound, _, _ in
                listening.signal()
                var messages = inbound.messages(maxSize: .max).makeAsyncIterator()
                let hello = try await messages.next()
                #expect(hello == .text("user 42"))
            }
            await #expect(throws: (any Error).self) {
                try await client.ws("/ws/me") { _, _, _ in }
            }
            await #expect(throws: (any Error).self) {
                try await client.ws("/ws/me?token=forged") { _, _, _ in }
            }
        }
    }

    @Test(.timeLimit(.minutes(1)))
    func test_webSocket_onOpenThrows_stillCallsOnClose() async throws {
        struct Refused: Error {}
        let listening = ClientListening()
        let (closed, closedSignal) = AsyncStream<Void>.makeStream()
        let route = WS(
            "/ws/refused",
            onUpgrade: upgrade,
            onOpen: { _ in
                await listening.wait()
                throw Refused()
            },
            onMessage: { _, _ in },
            onClose: { _ in closedSignal.yield() }
        )

        try await app(route).test(.live) { client in
            _ = try? await client.ws("/ws/refused") { inbound, _, _ in
                listening.signal()
                for try await _ in inbound.messages(maxSize: .max) {}
            }
            for await _ in closed { break }
        }
    }
}
