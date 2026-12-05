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
                home: "/Users/a"
            ) == "/etc/xdg/demo"
        )
        #expect(
            XDGDirectories.configDirectory(
                app: "demo",
                environment: ["XDG_CONFIG_HOME": "relative"],
                home: "/Users/a"
            ) == "/Users/a/.config/demo"
        )
        #expect(
            XDGDirectories.configDirectory(
                app: "demo",
                environment: ["XDG_CONFIG_HOME": ""],
                home: "/Users/a/"
            ) == "/Users/a/.config/demo"
        )
        #expect(
            XDGDirectories.stateDirectory(
                app: "demo",
                environment: ["XDG_STATE_HOME": "/var/state"],
                home: "/Users/a"
            ) == "/var/state/demo"
        )
        #expect(
            XDGDirectories.stateDirectory(app: "demo", environment: [:], home: "/Users/a")
                == "/Users/a/.local/state/demo"
        )
        #expect(
            XDGDirectories.cacheDirectory(app: "demo", environment: [:], home: "/Users/a")
                == "/Users/a/.cache/demo"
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

    @Test func `RotatingLineLog creates 0600 files, strips newlines, truncates fields, and rotates`() throws {
        let dir = NSTemporaryDirectory() + "aemi-audit-\(getpid())-\(UInt64.random(in: 0 ..< .max))"
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let path = "\(dir)/sub/audit.jsonl"

        let log = RotatingLineLog(path: path, maximumFileBytes: 40)
        log.appendLine(Array("{\"a\":1}".utf8))
        var st = stat()
        #expect(stat(path, &st) == 0)
        #expect((st.st_mode & 0o777) == 0o600)

        var dirSt = stat()
        #expect(stat("\(dir)/sub", &dirSt) == 0)
        #expect((dirSt.st_mode & 0o777) == 0o700)

        #expect(log.readLines() == [Array("{\"a\":1}".utf8)])
        #expect(RotatingLineLog.sanitize("line1\nline2\r\nend", maximumLength: 10) == "line1 line")

        log.appendLine(Array(String(repeating: "x", count: 35).utf8))
        #expect(log.readLines().count == 1)
        #expect(FileManager.default.fileExists(atPath: log.rotatedPath))
    }
}
