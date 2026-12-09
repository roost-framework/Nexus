import Foundation
import HTTPTypes
import Testing

@testable import Nexus

private actor Sink {
    private(set) var chunks: [String] = []
    func append(_ data: Data) { chunks.append(String(decoding: data, as: UTF8.self)) }
}

private struct SinkWriter: ResponseBodyWriter {
    let sink: Sink
    mutating func write(_ data: Data) async throws { await sink.append(data) }
}

@Suite("PubSub")
struct PubSubTests {

    @Test(.timeLimit(.minutes(1)))
    func test_pubSub_broadcast_reachesTheTopicOnly() async {
        let hub = PubSub<String>()
        var first = await hub.subscribe("room:1").makeAsyncIterator()
        var second = await hub.subscribe("room:1").makeAsyncIterator()
        var other = await hub.subscribe("room:2").makeAsyncIterator()

        let delivered = await hub.broadcast("room:1", "hello")
        await hub.broadcast("room:2", "elsewhere")

        #expect(delivered == 2)
        let a = await first.next(), b = await second.next(), c = await other.next()
        #expect(a == "hello")
        #expect(b == "hello")
        #expect(c == "elsewhere")
    }

    @Test(.timeLimit(.minutes(1)))
    func test_pubSub_broadcastExcept_skipsThatSubscriber() async {
        let hub = PubSub<String>()
        let mine = await hub.subscribe("t", as: "me")
        var yours = await hub.subscribe("t", as: "you").makeAsyncIterator()
        var anonymous = await hub.subscribe("t").makeAsyncIterator()

        let delivered = await hub.broadcast("t", "hi", except: "me")

        #expect(delivered == 2)
        let b = await yours.next(), c = await anonymous.next()
        #expect(b == "hi")
        #expect(c == "hi")
        withExtendedLifetime(mine) {}
    }

    @Test(.timeLimit(.minutes(1)))
    func test_pubSub_cancelledSubscriber_isRemoved() async {
        let hub = PubSub<String>()
        let task = Task { for await _ in await hub.subscribe("t") {} }
        while await hub.subscriberCount("t") == 0 { await Task.yield() }

        task.cancel()

        // Only ends if the subscriber is removed without an explicit unsubscribe.
        while await hub.subscriberCount("t") != 0 { await Task.yield() }
    }

    @Test(.timeLimit(.minutes(1)))
    func test_pubSub_droppedStream_isRemoved() async {
        let hub = PubSub<String>()
        do { _ = await hub.subscribe("t") }
        while await hub.subscriberCount("t") != 0 { await Task.yield() }
    }

    @Test(.timeLimit(.minutes(1)))
    func test_pubSub_subscriberThatFallsBehind_isCutOff() async {
        let hub = PubSub<Int>(buffer: 3)
        var stream = await hub.subscribe("t").makeAsyncIterator()

        // Nobody reads. Broadcasting never waits for it.
        var delivered: [Int] = []
        for value in 0..<10 { delivered.append(await hub.broadcast("t", value)) }

        // It keeps what it was sent before it fell behind, then its stream ends.
        let a = await stream.next(), b = await stream.next(), c = await stream.next(), end = await stream.next()
        #expect([a, b, c] == [0, 1, 2])
        #expect(end == nil)
        #expect(delivered == [1, 1, 1, 0, 0, 0, 0, 0, 0, 0])
        #expect(await hub.subscriberCount("t") == 0)
    }

    @Test(.timeLimit(.minutes(1)))
    func test_pubSub_feedsServerSentEvents() async throws {
        let hub = PubSub<String>()
        let request = HTTPRequest(method: .get, scheme: "https", authority: "example.com", path: "/events")
        let conn = Connection(request: request).sseEvent { writer in
            for await text in await hub.subscribe("news") {
                try await writer.write(SSEEvent(data: text))
            }
        }
        guard case .producer(let produce) = conn.responseBody else {
            Issue.record("expected a producer body")
            return
        }

        let sink = Sink()
        let response = Task {
            var writer: any ResponseBodyWriter = SinkWriter(sink: sink)
            try await produce(&writer)
        }
        while await hub.subscriberCount("news") == 0 { await Task.yield() }
        await hub.broadcast("news", "one")
        while await sink.chunks.isEmpty { await Task.yield() }

        let chunks = await sink.chunks
        #expect(chunks == ["data: one\n\n"])

        // The client goes away: the subscription goes with the response.
        response.cancel()
        while await hub.subscriberCount("news") != 0 { await Task.yield() }
    }
}
