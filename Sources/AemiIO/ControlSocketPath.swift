/// Resolves a per-user Unix domain control socket path while respecting `sockaddr_un.sun_path` length limits.
public enum ControlSocketPath {
    /// `sockaddr_un.sun_path` holds 104 bytes on Darwin (108 on Linux), including the trailing NUL.
    public static let maximumPathBytes = 103

    /// Returns `<preferredDirectory>/<app>/<socketName>`, or falls back to `<fallbackDirectory>/<app>/<socketName>`
    /// when the preferred path exceeds `maximumPathBytes`.
    public static func resolve(
        app: String,
        socketName: String = "control.sock",
        preferredDirectory: String,
        fallbackDirectory: String
    ) -> String {
        let preferred = join(preferredDirectory, app, socketName)
        guard preferred.utf8.count > maximumPathBytes else { return preferred }
        return join(fallbackDirectory, app, socketName)
    }

    private static func join(_ base: String, _ app: String, _ file: String) -> String {
        var prefix = base
        while prefix.count > 1, prefix.hasSuffix("/") { prefix.removeLast() }
        return "\(prefix)/\(app)/\(file)"
    }
}
