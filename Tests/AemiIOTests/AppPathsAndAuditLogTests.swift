import AemiIO
import Foundation
import Testing

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

@Suite
struct AppPathsAndAuditLogTests {
    @Test func `XDGDirectories honors absolute env vars and ignores relative or empty ones`() {
        #expect(
            XDGDirectories.configDirectory(
                app: "demo",
                environment: ["XDG_CONFIG_HOME": "/etc/xdg/"],
                home: "/tmp/aemi-home"
            ) == "/etc/xdg/demo"
        )
        #expect(
            XDGDirectories.configDirectory(
                app: "demo",
                environment: ["XDG_CONFIG_HOME": "relative"],
                home: "/tmp/aemi-home"
            ) == "/tmp/aemi-home/.config/demo"
        )
        #expect(
            XDGDirectories.configDirectory(
                app: "demo",
                environment: ["XDG_CONFIG_HOME": ""],
                home: "/tmp/aemi-home/"
            ) == "/tmp/aemi-home/.config/demo"
        )
        #expect(
            XDGDirectories.stateDirectory(
                app: "demo",
                environment: ["XDG_STATE_HOME": "/var/state"],
                home: "/tmp/aemi-home"
            ) == "/var/state/demo"
        )
        #expect(
            XDGDirectories.stateDirectory(app: "demo", environment: [:], home: "/tmp/aemi-home")
                == "/tmp/aemi-home/.local/state/demo"
        )
        #expect(
            XDGDirectories.cacheDirectory(app: "demo", environment: [:], home: "/tmp/aemi-home")
                == "/tmp/aemi-home/.cache/demo"
        )
    }

    @Test func `ControlSocketPath falls back to temporary directory when preferred path exceeds sun_path`() {
        let short = ControlSocketPath.resolve(app: "Demo", preferredDirectory: "/tmp/app", fallbackDirectory: "/tmp")
        #expect(short == "/tmp/app/Demo/control.sock")

        let longDir = "/" + String(repeating: "a", count: 100)
        let fallback = ControlSocketPath.resolve(app: "Demo", preferredDirectory: longDir, fallbackDirectory: "/tmp")
        #expect(fallback == "/tmp/Demo/control.sock")
        #expect(fallback.utf8.count <= ControlSocketPath.maximumPathBytes)
    }

    @Test func `RotatingLineLog creates a 0600 file in a 0700 directory and reads its lines back`() throws {
        let dir = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = "\(dir)/sub/audit.jsonl"
        let line: [UInt8] = Array("{\"a\":1}".utf8)

        let log = RotatingLineLog(path: path, maximumFileBytes: 40)
        log.appendLine(line)
        let fileMode: mode_t? = Self.permissions(path)
        let directoryMode: mode_t? = Self.permissions("\(dir)/sub")
        #expect(fileMode == 0o600)
        #expect(directoryMode == 0o700)
        let lines: [[UInt8]] = log.readLines()
        #expect(lines == [line])
    }

    @Test func `RotatingLineLog strips newlines, truncates fields, and rotates`() throws {
        let dir = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let sanitized: String = RotatingLineLog.sanitize("line1\nline2\r\nend", maximumLength: 10)
        #expect(sanitized == "line1 line")

        let log = RotatingLineLog(path: "\(dir)/sub/audit.jsonl", maximumFileBytes: 40)
        log.appendLine(Array("{\"a\":1}".utf8))
        log.appendLine(Array(String(repeating: "x", count: 35).utf8))
        let count: Int = log.readLines().count
        #expect(count == 1)
        #expect(FileManager.default.fileExists(atPath: log.rotatedPath))
    }

    private static func temporaryDirectory() -> String {
        NSTemporaryDirectory() + "aemi-audit-\(getpid())-\(UInt64.random(in: 0 ..< .max))"
    }

    /// The permission bits of `path`, or nil when it cannot be read.
    private static func permissions(_ path: String) -> mode_t? {
        var status = stat()
        guard stat(path, &status) == 0 else { return nil }
        return status.st_mode & 0o777
    }
}
