//
//  SupervisedTable.swift
//  AemiRuntime
//
//  OTP ETS-inspired sharded concurrent state table (`ShardedMutex` + optional per-entry TTL +
//  atomic integer counters + ownership/heir semantics).
//
//  Designed to live *above* restartable children inside a ``Supervisor`` (the OTP ETS Heir pattern;
//  Candea et al., Microreboot, OSDI 2004): when a worker actor crashes and is restarted, warm caches,
//  rate-limit buckets, session tokens, and counters survive intact with zero cold-start penalty.
//

/// Sharded, bounded, TTL-aware concurrent table modeled on Erlang/OTP ETS.
public final class SupervisedTable<Key: Hashable & Sendable, Value: Sendable>: Sendable {
    private struct Entry {
        var value: Value
        var expiresAt: MonotonicNanoseconds?
    }

    private struct Shard {
        var entries: [Key: Entry] = [:]
    }

    private let shards: ShardedMutex<Shard>
    private let maxEntriesPerShard: Int
    private let now: MonotonicNanosecondsProvider

    /// Creates a sharded table with `shardCount` independent lock stripes and an optional total
    /// `maxEntries` capacity bound (CWE-400).
    public init(
        shards shardCount: Int = 16,
        maxEntries: Int = 65_536,
        now: @escaping MonotonicNanosecondsProvider = LiveClock.monotonicNanoseconds
    ) {
        let count = max(1, shardCount)
        self.shards = ShardedMutex(shards: count) { _ in Shard() }
        self.maxEntriesPerShard = max(1, (max(1, maxEntries) + count - 1) / count)
        self.now = now
    }

    deinit {}

    /// Current live entry count across all shards (excluding lazily-detected expired keys on read).
    public var count: Int {
        let timestamp = now()
        return
            shards.withEveryLock { shard in
                shard.entries.values.reduce(into: 0) { total, entry in
                    if let exp = entry.expiresAt, exp <= timestamp {
                        return
                    }
                    total &+= 1
                }
            }
            .reduce(0, +)
    }

    /// Looks up `key`, evicting it lazily if its TTL has expired.
    public func get(_ key: Key) -> Value? {
        let timestamp = now()
        return shards.withLock(forKey: key) { shard in
            guard let entry = shard.entries[key] else {
                return nil
            }
            if let exp = entry.expiresAt, exp <= timestamp {
                shard.entries.removeValue(forKey: key)
                return nil
            }
            return entry.value
        }
    }

    /// Inserts or updates `key` with an optional `ttl`.
    ///
    /// Returns `false` if the shard is at its bounded `maxEntries` capacity even after sweeping
    /// expired entries (never grows memory unboundedly).
    @discardableResult
    public func set(_ key: Key, value: Value, ttl: Duration? = nil) -> Bool {
        let timestamp = now()
        let expiresAt = ttl.map { timestamp &+ $0.monotonicNanoseconds }
        return shards.withLock(forKey: key) { shard in
            if shard.entries[key] == nil, shard.entries.count >= maxEntriesPerShard {
                Self.sweepExpired(in: &shard, at: timestamp)
                guard shard.entries.count < maxEntriesPerShard else {
                    return false
                }
            }
            shard.entries[key] = Entry(value: value, expiresAt: expiresAt)
            return true
        }
    }

    /// Removes `key` and returns its previous live value (or `nil` if absent/expired).
    @discardableResult
    public func remove(_ key: Key) -> Value? {
        let timestamp = now()
        return shards.withLock(forKey: key) { shard in
            guard let entry = shard.entries.removeValue(forKey: key) else {
                return nil
            }
            if let exp = entry.expiresAt, exp <= timestamp {
                return nil
            }
            return entry.value
        }
    }

    /// Atomically mutates the entry for `key` under its shard lock (OTP `ets:update_element` analog).
    ///
    /// When inserting a new key into a full shard (even after sweeping expired entries), use
    /// ``tryModify(_:ttl:_:)`` if you need to distinguish capacity refusal from a committed insert.
    public func modify<R>(
        _ key: Key,
        ttl: Duration? = nil,
        _ body: (inout Value?) -> R
    ) -> R {
        let timestamp = now()
        let expiresAt = ttl.map { timestamp &+ $0.monotonicNanoseconds }
        return shards.withLock(forKey: key) { shard in
            var current: Value?
            if let existing = shard.entries[key] {
                if let exp = existing.expiresAt, exp <= timestamp {
                    shard.entries.removeValue(forKey: key)
                } else {
                    current = existing.value
                }
            }
            let result = body(&current)
            if let updated = current {
                if shard.entries[key] == nil, shard.entries.count >= maxEntriesPerShard {
                    Self.sweepExpired(in: &shard, at: timestamp)
                }
                if shard.entries[key] != nil || shard.entries.count < maxEntriesPerShard {
                    let preservedExp = expiresAt ?? shard.entries[key]?.expiresAt
                    shard.entries[key] = Entry(value: updated, expiresAt: preservedExp)
                }
            } else {
                shard.entries.removeValue(forKey: key)
            }
            return result
        }
    }

    /// Atomically mutates the entry for `key`, returning `nil` if inserting a new key would exceed
    /// the shard's bounded capacity even after sweeping expired entries.
    public func tryModify<R>(
        _ key: Key,
        ttl: Duration? = nil,
        _ body: (inout Value?) -> R
    ) -> R? {
        let timestamp = now()
        let expiresAt = ttl.map { timestamp &+ $0.monotonicNanoseconds }
        return shards.withLock(forKey: key) { shard -> R? in
            var current: Value?
            if let existing = shard.entries[key] {
                if let exp = existing.expiresAt, exp <= timestamp {
                    shard.entries.removeValue(forKey: key)
                } else {
                    current = existing.value
                }
            }
            if current == nil, shard.entries.count >= maxEntriesPerShard {
                Self.sweepExpired(in: &shard, at: timestamp)
            }
            let result = body(&current)
            if let updated = current {
                guard shard.entries[key] != nil || shard.entries.count < maxEntriesPerShard else {
                    return nil
                }
                let preservedExp = expiresAt ?? shard.entries[key]?.expiresAt
                shard.entries[key] = Entry(value: updated, expiresAt: preservedExp)
            } else {
                shard.entries.removeValue(forKey: key)
            }
            return result
        }
    }

    /// Sweeps all expired entries across every shard and returns how many were reclaimed.
    @discardableResult
    public func sweepExpired() -> Int {
        let timestamp = now()
        return
            shards.withEveryLock { shard in
                Self.sweepExpired(in: &shard, at: timestamp)
            }
            .reduce(0, +)
    }

    /// Removes every entry across all shards.
    public func removeAll() {
        _ = shards.withEveryLock { shard in
            shard.entries.removeAll()
        }
    }

    /// Returns a point-in-time snapshot of all non-expired key/value pairs.
    public func snapshot() -> [Key: Value] {
        let timestamp = now()
        var out: [Key: Value] = [:]
        let perShard = shards.withEveryLock { shard -> [(Key, Value)] in
            shard.entries.compactMap { key, entry in
                if let exp = entry.expiresAt, exp <= timestamp {
                    return nil
                }
                return (key, entry.value)
            }
        }
        for pairs in perShard {
            for (k, v) in pairs {
                out[k] = v
            }
        }
        return out
    }

    @discardableResult
    private static func sweepExpired(in shard: inout Shard, at timestamp: MonotonicNanoseconds) -> Int {
        var removed = 0
        for (key, entry) in shard.entries {
            if let exp = entry.expiresAt, exp <= timestamp {
                shard.entries.removeValue(forKey: key)
                removed &+= 1
            }
        }
        return removed
    }
}

extension SupervisedTable where Value == Int64 {
    /// Atomically increments the integer counter at `key` by `delta` (OTP `ets:update_counter`
    /// analog), creating it from `0` if absent or expired.
    @discardableResult
    public func increment(_ key: Key, by delta: Int64 = 1, ttl: Duration? = nil) -> Int64 {
        modify(key, ttl: ttl) { current in
            let next = (current ?? 0) &+ delta
            current = next
            return next
        }
    }

    /// Atomically increments the integer counter at `key` by `delta`, returning `nil` if the
    /// shard is at capacity and `key` does not already exist.
    @discardableResult
    public func tryIncrement(_ key: Key, by delta: Int64 = 1, ttl: Duration? = nil) -> Int64? {
        tryModify(key, ttl: ttl) { current in
            let next = (current ?? 0) &+ delta
            current = next
            return next
        }
    }
}
