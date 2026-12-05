//
//  BoundedMailbox.swift
//  AemiRuntime
//
//  Typed, bounded multi-producer / single-consumer actor mailbox with explicit overflow policies
//  and sojourn-time telemetry.
//
//  Addresses Swift's unbounded actor-mailbox gap relative to Erlang/OTP while preserving compile-time
//  typed `Sendable` isolation: producers never grow heap memory unboundedly (CWE-400), and callers
//  choose explicitly between backpressure (`.suspend`), freshest-first (`.dropOldest`), tail-drop
//  (`.dropNewest`), or immediate rejection (`.reject`).
//

internal import Synchronization

/// Policy applied when a producer sends to a full ``BoundedMailbox``.
public enum MailboxOverflowPolicy: Sendable, Equatable, Hashable {
    /// Suspend the producer until a slot opens (FIFO waiter queue, cancellation-safe).
    case suspend
    /// Evict the oldest queued message to make room for the newest message.
    case dropOldest
    /// Drop the incoming message and keep existing queued messages intact.
    case dropNewest
    /// Reject the incoming message immediately (returning `.dropped`).
    case reject
}

/// Outcome of a non-suspending or suspending send to ``BoundedMailbox``.
public enum MailboxSendOutcome: Sendable, Equatable {
    /// Message was enqueued (or delivered directly to a waiting consumer).
    case enqueued
    /// Message was enqueued after evicting the oldest queued item (`.dropOldest`).
    case enqueuedAfterDrop
    /// Message was dropped (`.dropNewest`) or rejected (`.reject`).
    case dropped
    /// Mailbox was already closed or the caller was cancelled while suspended.
    case closed
}

/// Telemetry snapshot for a ``BoundedMailbox``.
public struct MailboxMetrics: Sendable, Equatable {
    /// Messages currently buffered in the queue.
    public let depth: Int
    /// Maximum configured buffer capacity.
    public let capacity: Int
    /// Cumulative messages enqueued.
    public let enqueuedTotal: UInt64
    /// Cumulative messages dropped or rejected due to overflow.
    public let droppedTotal: UInt64
    /// Sojourn duration (nanoseconds) of the most recently dequeued message.
    public let lastSojournNanos: MonotonicNanoseconds

    /// Creates a mailbox metrics snapshot.
    public init(
        depth: Int,
        capacity: Int,
        enqueuedTotal: UInt64,
        droppedTotal: UInt64,
        lastSojournNanos: MonotonicNanoseconds
    ) {
        self.depth = depth
        self.capacity = capacity
        self.enqueuedTotal = enqueuedTotal
        self.droppedTotal = droppedTotal
        self.lastSojournNanos = lastSojournNanos
    }
}

/// Bounded, typed MPSC mailbox with explicit overflow policies and sojourn telemetry.
public final class BoundedMailbox<Element: Sendable>: Sendable {
    private struct Entry {
        let value: Element
        let enqueuedAt: MonotonicNanoseconds
    }

    private struct ProducerWaiter {
        let id: UInt64
        let entry: Entry
        let continuation: CheckedContinuation<MailboxSendOutcome, Never>
    }

    private enum SendStep {
        case handoff(CheckedContinuation<Entry?, Never>)
        case done(MailboxSendOutcome)
        case park(UInt64)
    }

    private enum PopStep {
        case item(Entry, CheckedContinuation<MailboxSendOutcome, Never>?)
        case closed
        case park
    }

    private enum ProducerParkAction {
        case resume(MailboxSendOutcome)
        case handoff(CheckedContinuation<Entry?, Never>)
        case queued
    }

    private enum ConsumerParkAction {
        case immediate(Entry?, CheckedContinuation<MailboxSendOutcome, Never>?)
        case parked
    }

    private struct State {
        var ring: [Entry?]
        var head: Int = 0
        var count: Int = 0
        var closed: Bool = false
        var nextWaiterID: UInt64 = 1
        var consumerWaiter: CheckedContinuation<Entry?, Never>?
        var producerWaiters: [ProducerWaiter] = []
        var enqueuedTotal: UInt64 = 0
        var droppedTotal: UInt64 = 0
        var lastSojournNanos: MonotonicNanoseconds = 0
    }

    /// Maximum buffered message count.
    public let capacity: Int
    /// Overflow policy applied when full.
    public let overflow: MailboxOverflowPolicy
    private let now: MonotonicNanosecondsProvider
    private let state: Mutex<State>

    /// Creates a bounded mailbox holding at most `capacity` buffered elements.
    public init(
        capacity: Int,
        overflow: MailboxOverflowPolicy = .suspend,
        now: @escaping MonotonicNanosecondsProvider = LiveClock.monotonicNanoseconds
    ) {
        let cap = max(1, capacity)
        self.capacity = cap
        self.overflow = overflow
        self.now = now
        self.state = Mutex(State(ring: Array(repeating: nil, count: cap)))
    }

    deinit {
        close()
    }

    /// Current telemetry snapshot (lock-acquired once, O(1)).
    public var metrics: MailboxMetrics {
        state.withLock { s in
            MailboxMetrics(
                depth: s.count,
                capacity: capacity,
                enqueuedTotal: s.enqueuedTotal,
                droppedTotal: s.droppedTotal,
                lastSojournNanos: s.lastSojournNanos
            )
        }
    }

    /// Synchronous non-blocking send for non-suspending policies (or fast-path try-send).
    @discardableResult
    public func trySend(_ element: Element) -> MailboxSendOutcome {
        let entry = Entry(value: element, enqueuedAt: now())
        let step = state.withLock { s -> SendStep in
            guard !s.closed else {
                return .done(.closed)
            }
            if let consumer = s.consumerWaiter {
                s.consumerWaiter = nil
                s.enqueuedTotal &+= 1
                return .handoff(consumer)
            }
            if s.count < capacity {
                Self.pushBack(entry, into: &s, capacity: capacity)
                s.enqueuedTotal &+= 1
                return .done(.enqueued)
            }
            switch overflow {
                case .dropOldest:
                    _ = Self.popFront(from: &s, capacity: capacity)
                    Self.pushBack(entry, into: &s, capacity: capacity)
                    s.enqueuedTotal &+= 1
                    s.droppedTotal &+= 1
                    return .done(.enqueuedAfterDrop)
                case .dropNewest, .reject, .suspend:
                    s.droppedTotal &+= 1
                    return .done(.dropped)
            }
        }
        switch step {
            case .handoff(let consumer):
                consumer.resume(returning: entry)
                return .enqueued
            case .done(let outcome):
                return outcome
            case .park:
                return .dropped
        }
    }

    /// Sends `element`, suspending on backpressure if `overflow == .suspend` and the queue is full.
    ///
    /// Cancellation-safe: cancelling a suspended producer removes it from the waiter queue and
    /// returns `.closed`.
    @discardableResult
    public func send(_ element: Element) async -> MailboxSendOutcome {
        guard overflow == .suspend else {
            return trySend(element)
        }
        let entry = Entry(value: element, enqueuedAt: now())
        let fast = state.withLock { s -> SendStep in
            guard !s.closed else {
                return .done(.closed)
            }
            if let consumer = s.consumerWaiter {
                s.consumerWaiter = nil
                s.enqueuedTotal &+= 1
                return .handoff(consumer)
            }
            if s.count < capacity, s.producerWaiters.isEmpty {
                Self.pushBack(entry, into: &s, capacity: capacity)
                s.enqueuedTotal &+= 1
                return .done(.enqueued)
            }
            let id = s.nextWaiterID
            s.nextWaiterID &+= 1
            return .park(id)
        }
        switch fast {
            case .handoff(let consumer):
                consumer.resume(returning: entry)
                return .enqueued
            case .done(let outcome):
                return outcome
            case .park(let waiterID):
                return await parkProducer(id: waiterID, entry: entry)
        }
    }

    /// Receives the next message, suspending when empty until one arrives or `close()` is called.
    ///
    /// Returns `nil` once closed and fully drained, or if the consumer task is cancelled.
    public func receive() async -> Element? {
        let step = state.withLock { s -> PopStep in
            if let entry = Self.popFront(from: &s, capacity: capacity) {
                var wokenProducer: CheckedContinuation<MailboxSendOutcome, Never>?
                if !s.producerWaiters.isEmpty {
                    let waiter = s.producerWaiters.removeFirst()
                    Self.pushBack(waiter.entry, into: &s, capacity: capacity)
                    s.enqueuedTotal &+= 1
                    wokenProducer = waiter.continuation
                }
                s.lastSojournNanos = max(0, now() &- entry.enqueuedAt)
                return .item(entry, wokenProducer)
            }
            if s.closed {
                return .closed
            }
            return .park
        }
        switch step {
            case .item(let entry, let producer):
                producer?.resume(returning: .enqueued)
                return entry.value
            case .closed:
                return nil
            case .park:
                return await parkConsumer()
        }
    }

    /// Closes the mailbox: wakes any suspended producers (with `.closed`) and wakes a parked
    /// consumer once buffered items are drained.
    public func close() {
        let (consumer, producers) = state.withLock {
            s -> (
                CheckedContinuation<Entry?, Never>?,
                [CheckedContinuation<MailboxSendOutcome, Never>]
            ) in
            s.closed = true
            let c = s.count == 0 ? s.consumerWaiter : nil
            if c != nil {
                s.consumerWaiter = nil
            }
            let p = s.producerWaiters.map(\.continuation)
            s.producerWaiters.removeAll()
            return (c, p)
        }
        consumer?.resume(returning: nil)
        for p in producers {
            p.resume(returning: .closed)
        }
    }

    // MARK: - Internals

    private func parkProducer(id: UInt64, entry: Entry) async -> MailboxSendOutcome {
        await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let action = state.withLock { s -> ProducerParkAction in
                    if s.closed || Task.isCancelled {
                        return .resume(.closed)
                    }
                    if let consumer = s.consumerWaiter {
                        s.consumerWaiter = nil
                        s.enqueuedTotal &+= 1
                        return .handoff(consumer)
                    }
                    if s.count < capacity, s.producerWaiters.isEmpty {
                        Self.pushBack(entry, into: &s, capacity: capacity)
                        s.enqueuedTotal &+= 1
                        return .resume(.enqueued)
                    }
                    s.producerWaiters.append(
                        ProducerWaiter(id: id, entry: entry, continuation: continuation)
                    )
                    return .queued
                }
                switch action {
                    case .resume(let outcome):
                        continuation.resume(returning: outcome)
                    case .handoff(let consumer):
                        consumer.resume(returning: entry)
                        continuation.resume(returning: .enqueued)
                    case .queued:
                        break
                }
            }
        } onCancel: {
            let cancelled = state.withLock { s -> CheckedContinuation<MailboxSendOutcome, Never>? in
                guard let idx = s.producerWaiters.firstIndex(where: { $0.id == id }) else {
                    return nil
                }
                return s.producerWaiters.remove(at: idx).continuation
            }
            cancelled?.resume(returning: .closed)
        }
    }

    private func parkConsumer() async -> Element? {
        let entry: Entry? = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                let action = state.withLock { s -> ConsumerParkAction in
                    if let item = Self.popFront(from: &s, capacity: capacity) {
                        var woken: CheckedContinuation<MailboxSendOutcome, Never>?
                        if !s.producerWaiters.isEmpty {
                            let waiter = s.producerWaiters.removeFirst()
                            Self.pushBack(waiter.entry, into: &s, capacity: capacity)
                            s.enqueuedTotal &+= 1
                            woken = waiter.continuation
                        }
                        s.lastSojournNanos = max(0, now() &- item.enqueuedAt)
                        return .immediate(item, woken)
                    }
                    if s.closed || Task.isCancelled {
                        return .immediate(nil, nil)
                    }
                    s.consumerWaiter = continuation
                    return .parked
                }
                if case .immediate(let item, let woken) = action {
                    woken?.resume(returning: .enqueued)
                    continuation.resume(returning: item)
                }
            }
        } onCancel: {
            let cancelled = state.withLock { s -> CheckedContinuation<Entry?, Never>? in
                let pending = s.consumerWaiter
                s.consumerWaiter = nil
                return pending
            }
            cancelled?.resume(returning: nil)
        }
        guard let entry else {
            return nil
        }
        state.withLock { s in
            s.lastSojournNanos = max(0, now() &- entry.enqueuedAt)
        }
        return entry.value
    }

    private static func pushBack(_ entry: Entry, into s: inout State, capacity: Int) {
        let tail = (s.head &+ s.count) % capacity
        s.ring[tail] = entry
        s.count &+= 1
    }

    private static func popFront(from s: inout State, capacity: Int) -> Entry? {
        guard s.count > 0 else {
            return nil
        }
        let item = s.ring[s.head]
        s.ring[s.head] = nil
        s.head = (s.head &+ 1) % capacity
        s.count &-= 1
        return item
    }
}
