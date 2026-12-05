/// XDG Base Directory resolution for CLI tools and apps (ignores empty or relative XDG env values per spec).
public enum XDGDirectories {
    /// `$XDG_CONFIG_HOME/<app>` when absolute, else `<home>/.config/<app>`.
    public static func configDirectory(app: String, environment: [String: String], home: String) -> String {
        resolve(variable: "XDG_CONFIG_HOME", fallbackSubpath: ".config", app: app, environment: environment, home: home)
    }

    /// `$XDG_STATE_HOME/<app>` when absolute, else `<home>/.local/state/<app>`.
    public static func stateDirectory(app: String, environment: [String: String], home: String) -> String {
        resolve(
            variable: "XDG_STATE_HOME",
            fallbackSubpath: ".local/state",
            app: app,
            environment: environment,
            home: home
        )
    }

    /// `$XDG_CACHE_HOME/<app>` when absolute, else `<home>/.cache/<app>`.
    public static func cacheDirectory(app: String, environment: [String: String], home: String) -> String {
        resolve(variable: "XDG_CACHE_HOME", fallbackSubpath: ".cache", app: app, environment: environment, home: home)
    }

    private static func resolve(
        variable: String,
        fallbackSubpath: String,
        app: String,
        environment: [String: String],
        home: String
    ) -> String {
        let base: String
        if let value = environment[variable], value.hasPrefix("/") {
            base = trimTrailingSlashes(value)
        } else {
            base = trimTrailingSlashes(home) + "/" + fallbackSubpath
        }
        return base + "/" + app
    }

    private static func trimTrailingSlashes(_ path: String) -> String {
        var result = path
        while result.count > 1, result.hasSuffix("/") { result.removeLast() }
        return result
    }
}
