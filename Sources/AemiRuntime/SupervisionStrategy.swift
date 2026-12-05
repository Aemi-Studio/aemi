//
//  SupervisionStrategy.swift
//  AemiRuntime
//
//  OTP supervision restart strategies (Armstrong 2003 §4.5):
//  - `.oneForOne`: restart only the failed child.
//  - `.oneForAll`: terminate and restart every child in declaration order.
//  - `.restForOne`: terminate and restart the failed child and every child started after it.
//

/// Defines which sibling children a ``Supervisor`` restarts when one child fails.
public enum SupervisionStrategy: String, Sendable, Equatable, Hashable, Codable {
    /// Restart only the child that terminated abnormally.
    case oneForOne
    /// Terminate all siblings in reverse order and restart every child in declaration order.
    case oneForAll
    /// Terminate the failed child and all children declared after it (in reverse order), then
    /// restart that suffix in declaration order.
    case restForOne
}
