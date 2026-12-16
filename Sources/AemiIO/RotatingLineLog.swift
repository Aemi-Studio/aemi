import Synchronization

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// Bounded, `0600`-permissioned, single-file-rotating line log (e.g. JSONL security audit logs) over POSIX I/O.
///
/// Parent directories are created with `0700`; files are opened with `O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC` at
/// mode `0600` (explicitly `fchmod`-clamped against permissive umasks). Rotation moves `path` to `rotatedPath` before
/// appending when adding a line would exceed `maximumFileBytes`.
public final class RotatingLineLog: Sendable {
    public static let defaultMaximumFileBytes = 1 << 20
    public static let defaultMaximumFieldLength = 160

    public let path: String
    public let rotatedPath: String
    public let maximumFileBytes: Int
    private let lock = Mutex(())

    public init(
        path: String,
        rotatedPath: String? = nil,
        maximumFileBytes: Int = defaultMaximumFileBytes
    ) {
        self.path = path
        self.rotatedPath = rotatedPath ?? Self.defaultRotatedPath(for: path)
        self.maximumFileBytes = maximumFileBytes
    }

    /// Replaces CR/LF with spaces and bounds the result to `maximumLength` characters for single-line log records.
    public static func sanitize(_ value: String, maximumLength: Int = defaultMaximumFieldLength) -> String {
        var result = ""
        result.reserveCapacity(min(value.count, maximumLength))
        var count = 0
        for character in value {
            guard count < maximumLength else { break }
            if character == "\n" || character == "\r" || character == "\r\n" {
                result.append(" ")
            } else {
                result.append(character)
            }
            count += 1
        }
        return result
    }

    /// Appends `bytes` as one LF-terminated line (adding a trailing `\n` if absent), rotating first if needed.
    /// Logging is best-effort and never throws into callers.
    public func appendLine(_ bytes: [UInt8]) {
        var line = bytes
        if line.last != 0x0A { line.append(0x0A) }
        lock.withLock { _ in
            Self.ensureParentDirectories(of: path)
            var st = stat()
            let existingSize: Int? = path.withCString { pointer in
                unsafe lstat(pointer, &st) == 0 ? Int(st.st_size) : nil
            }
            if let existingSize, existingSize + line.count > maximumFileBytes {
                _ = rotatedPath.withCString { unsafe unlink($0) }
                _ = path.withCString { from in rotatedPath.withCString { to in unsafe rename(from, to) } }
            }
            let flags = O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW | O_CLOEXEC
            let fd: Int32 = path.withCString { unsafe open($0, flags, mode_t(0o600)) }
            guard fd >= 0 else { return }
            defer { _ = close(fd) }
            _ = fchmod(fd, mode_t(0o600))
            var written = 0
            line.withUnsafeBytes { buffer in
                guard let base = buffer.baseAddress else { return }
                while written < buffer.count {
                    #if canImport(Darwin)
                        let n = unsafe Darwin.write(fd, base + written, buffer.count - written)
                    #elseif canImport(Glibc)
                        let n = unsafe Glibc.write(fd, base + written, buffer.count - written)
                    #elseif canImport(Musl)
                        let n = unsafe Musl.write(fd, base + written, buffer.count - written)
                    #endif
                    if n < 0 {
                        if errno == EINTR { continue }
                        return
                    }
                    if n == 0 { return }
                    written += n
                }
            }
        }
    }

    /// Reads all non-empty lines currently stored at `path` (bounded by `maximumFileBytes`).
    public func readLines() -> [[UInt8]] {
        lock.withLock { _ in
            let fd: Int32 = path.withCString { unsafe open($0, O_RDONLY | O_NOFOLLOW | O_CLOEXEC) }
            guard fd >= 0 else { return [] }
            defer { _ = close(fd) }
            var st = stat()
            guard unsafe fstat(fd, &st) == 0, st.st_size > 0 else { return [] }
            let length = min(Int(st.st_size), maximumFileBytes * 2)
            var bytes = [UInt8](repeating: 0, count: length)
            var total = 0
            bytes.withUnsafeMutableBytes { buffer in
                guard let base = buffer.baseAddress else { return }
                while total < length {
                    #if canImport(Darwin)
                        let n = unsafe Darwin.read(fd, base + total, length - total)
                    #elseif canImport(Glibc)
                        let n = unsafe Glibc.read(fd, base + total, length - total)
                    #elseif canImport(Musl)
                        let n = unsafe Musl.read(fd, base + total, length - total)
                    #endif
                    if n < 0 {
                        if errno == EINTR { continue }
                        break
                    }
                    if n == 0 { break }
                    total += n
                }
            }
            return bytes.prefix(total).split(separator: 0x0A).map(Array.init)
        }
    }

    private static func defaultRotatedPath(for path: String) -> String {
        if let dot = path.lastIndex(of: "."),
            let slash = path.lastIndex(of: "/"),
            dot > slash
        {
            return String(path[..<dot]) + ".1" + String(path[dot...])
        }
        return path + ".1"
    }

    private static func ensureParentDirectories(of path: String) {
        guard let lastSlash = path.lastIndex(of: "/"), lastSlash > path.startIndex else { return }
        let directory = String(path[..<lastSlash])
        var current = directory.hasPrefix("/") ? "" : "."
        for component in directory.split(separator: "/") {
            current += "/\(component)"
            _ = current.withCString { unsafe mkdir($0, mode_t(0o700)) }
        }
    }
}
