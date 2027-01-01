public import SwiftSyntax

/// Helpers for inspecting declaration modifiers and attributes in macro compiler plugins.
public enum SyntaxModifiers {
    /// Returns the access-level keyword synthesized members should adopt to mirror `modifiers`.
    ///
    /// Maps `private` to `"fileprivate"` so synthesized members stay reachable wherever the enclosing
    /// type is reachable. Returns `nil` when no explicit access modifier is present.
    public static func accessLevelKeyword(for modifiers: DeclModifierListSyntax) -> String? {
        for modifier in modifiers {
            switch modifier.name.tokenKind {
                case .keyword(.public): return "public"
                case .keyword(.package): return "package"
                case .keyword(.internal): return "internal"
                case .keyword(.fileprivate), .keyword(.private): return "fileprivate"
                default: continue
            }
        }
        return nil
    }

    /// Returns `true` if `attributes` contains an attribute whose simple or module-qualified name
    /// ends with `name` (e.g. `"Observable"` matches `@Observable` and `@Observation.Observable`).
    public static func hasAttribute(_ name: String, in attributes: AttributeListSyntax) -> Bool {
        for element in attributes {
            guard case .attribute(let attr) = element else { continue }
            let trimmed = attr.attributeName.trimmedDescription
            if trimmed == name || trimmed.hasSuffix(".\(name)") {
                return true
            }
        }
        return false
    }
}
