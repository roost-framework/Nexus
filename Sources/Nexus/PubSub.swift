import Foundation

/// Publish/subscribe inside one process: the local half of Elixir's
/// `Phoenix.PubSub`.
///
/// A subscriber is a buffered stream, the counterpart of a process mailbox.
/// ``broadcast(_:_:except:)`` only puts the message in each subscriber's
/// buffer and never waits for one of them, so a client that stops reading
/// cannot hold back the others. A subscriber is removed when it goes away:
/// when the task that reads its stream is cancelled, or when the stream is
/// no longer used. There is no unsubscribe to call.
///
/// Feed a WebSocket from the route's push handler:
///
/// ```swift
/// let hub = PubSub<WSMessage>()
///
/// let push: WSPushHandler = { ws in
///     for await message in await hub.subscribe("room:lobby", as: ws.id) {
///         try await ws.send(message)
///     }
/// }
/// ```
///
/// Or a server-sent events response:
///
/// ```swift
/// conn.sseEvent { writer in
///     for await text in await news.subscribe("headlines") {
///         try await writer.write(SSEEvent(data: text))
///     }
/// }
/// ```
///
/// > Important: A `PubSub` reaches the subscribers of its own process only.
/// > An application that runs several instances needs to relay broadcasts
/// > between them.
public actor PubSub<Message: Sendable> {

    private struct Subscriber {
        let id: String?
        let continuation: AsyncStream<Message>.Continuation
    }

    private var topics: [String: [UInt64: Subscriber]] = [:]
    private var nextKey: UInt64 = 0
    private let buffer: Int

    /// Creates a hub.
    ///
    /// - Parameter buffer: How many messages a subscriber may have waiting.
    ///   A subscriber that falls further behind is cut off: its stream ends
    ///   once it has read the messages already waiting. Defaults to 1024.
    public init(buffer: Int = 1024) {
        precondition(buffer > 0, "PubSub buffer must be positive")
        self.buffer = buffer
    }

    /// Returns the messages broadcast to `topic` from now on.
    ///
    /// The stream ends when the subscriber falls behind by more than the
    /// hub's buffer. Treat that as the end of the connection it feeds, so
    /// the client reconnects, as a WebSocket push handler does by returning.
    ///
    /// - Parameters:
    ///   - topic: The topic to listen to.
    ///   - id: Identifies the subscriber, so that a broadcast can skip it.
    ///     Use ``WSConnection/id`` for a WebSocket. Defaults to `nil`.
    /// - Returns: A stream of the messages broadcast to the topic.
    public func subscribe(_ topic: String, as id: String? = nil) -> AsyncStream<Message> {
        nextKey += 1
        let key = nextKey
        let (stream, continuation) = AsyncStream<Message>.makeStream(bufferingPolicy: .bufferingOldest(buffer))
        continuation.onTermination = { [weak self] _ in
            Task { await self?.remove(key, from: topic) }
        }
        topics[topic, default: [:]][key] = Subscriber(id: id, continuation: continuation)
        return stream
    }

    /// Sends `message` to the subscribers of `topic`.
    ///
    /// - Parameters:
    ///   - topic: The topic to broadcast to.
    ///   - message: The message.
    ///   - id: A subscriber to skip, usually the one the message comes from
    ///     (the equivalent of `broadcast_from`). Defaults to `nil`.
    /// - Returns: The number of subscribers the message was queued for.
    @discardableResult
    public func broadcast(_ topic: String, _ message: Message, except id: String? = nil) -> Int {
        var delivered = 0
        for (key, subscriber) in topics[topic, default: [:]] where id == nil || subscriber.id != id {
            switch subscriber.continuation.yield(message) {
            case .enqueued:
                delivered += 1
            case .dropped:
                // A full buffer: it would silently miss messages from here on.
                subscriber.continuation.finish()
                remove(key, from: topic)
            default:
                remove(key, from: topic)
            }
        }
        return delivered
    }

    /// The number of subscribers of `topic`.
    public func subscriberCount(_ topic: String) -> Int {
        topics[topic]?.count ?? 0
    }

    private func remove(_ key: UInt64, from topic: String) {
        topics[topic]?[key] = nil
        if topics[topic]?.isEmpty == true { topics[topic] = nil }
    }
}
