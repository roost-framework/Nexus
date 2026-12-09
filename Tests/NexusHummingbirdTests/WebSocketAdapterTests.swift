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
    func test_webSocket_lifecycle_opensPushesAndCloses() async throws {
        let hub = Hub()
        let (closed, closedSignal) = AsyncStream<Void>.makeStream()
        let route = WS(
            "/ws/feed",
            onUpgrade: upgrade,
            onOpen: { ws in
                await hub.record("open")
                await hub.join(ws)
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
    func test_webSocket_onOpenThrows_stillCallsOnClose() async throws {
        struct Refused: Error {}
        let (closed, closedSignal) = AsyncStream<Void>.makeStream()
        let route = WS(
            "/ws/refused",
            onUpgrade: upgrade,
            onOpen: { _ in throw Refused() },
            onMessage: { _, _ in },
            onClose: { _ in closedSignal.yield() }
        )

        try await app(route).test(.live) { client in
            _ = try? await client.ws("/ws/refused") { inbound, _, _ in
                for try await _ in inbound.messages(maxSize: .max) {}
            }
            for await _ in closed { break }
        }
    }
}
