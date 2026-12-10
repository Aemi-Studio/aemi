/// Fail-closed rotating key set holding one active key and an ordered list of retired verification
/// keys (newest first).
///
/// Used across session cookie signing, stateless TLS session tickets, and symmetric token vaults so
/// key rotation never invalidates live artifacts while keeping retired keys bounded.
public struct RotatingKeyRing<Key: Sendable>: Sendable {
    /// The key used to seal/sign new artifacts.
    public let active: Key
    /// Retired keys still accepted for opening/verifying existing artifacts, newest first.
    public let retired: [Key]

    /// All keys in verification order (`active` followed by `retired`).
    public var allKeys: [Key] { [active] + retired }

    /// Creates a ring with one active key and optional retired keys.
    public init(active: Key, retired: [Key] = []) {
        self.active = active
        self.retired = retired
    }

    /// Creates a ring from a non-empty list where the first element is `active`; returns `nil` if empty.
    public init?(keys: [Key]) {
        guard let first = keys.first else { return nil }
        self.active = first
        self.retired = Array(keys.dropFirst())
    }

    /// Returns a new ring activating `newKey` and demoting the previous `active` key into `retired`,
    /// trimming `retired` to at most `maxRetired` entries.
    public func rotated(activating newKey: Key, maxRetired: Int = 4) -> Self {
        let cap = max(0, maxRetired)
        let nextRetired = Array(([active] + retired).prefix(cap))
        return Self(active: newKey, retired: nextRetired)
    }

    /// Applies `attempt` to `active` then each key in `retired`, returning the first non-nil result.
    public func openFirst<Result>(_ attempt: (Key) -> Result?) -> Result? {
        if let value = attempt(active) { return value }
        for key in retired {
            if let value = attempt(key) { return value }
        }
        return nil
    }

    /// Returns `true` iff `predicate` accepts `active` or any key in `retired`.
    public func matchesAny(_ predicate: (Key) -> Bool) -> Bool {
        if predicate(active) { return true }
        return retired.contains(where: predicate)
    }
}
