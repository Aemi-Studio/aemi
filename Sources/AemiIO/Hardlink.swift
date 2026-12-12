#if canImport(Darwin)
    internal import Darwin
#elseif canImport(Glibc)
    internal import Glibc
#elseif canImport(Musl)
    internal import Musl
#endif

/// Hardlinks a regular file via POSIX `link(2)` (O(1) zero-copy metadata link) with automatic
/// cross-device (`EXDEV`) / link-limit (`EMLINK`) / permission fallback to ``FileCopy/copy(from:to:)``.
public enum Hardlink {
    /// How the file was materialized at `destination`.
    public enum Method: Sendable, Equatable {
        /// A POSIX hardlink sharing the exact same inode (`link(2)`).
        case linked
        /// A copy-on-write clone (`clonefile(2)` on APFS).
        case cloned
        /// A byte-for-byte copy.
        case copied
    }

    /// Atomically replaces `destination` with a hardlink to `source`, falling back to copy-on-write
    /// clone or byte copy when `link(2)` is unsupported across filesystems.
    @discardableResult
    public static func replace(at destination: String, linking source: String) throws(IOError) -> Method {
        var info = stat()
        guard source.withCString({ unsafe lstat($0, &info) }) == 0 else {
            throw IOError.capturingErrno("lstat(\(source))")
        }
        let kind = info.st_mode & S_IFMT
        if kind == S_IFLNK { throw IOError(errno: ELOOP, op: "hardlink(\(source)): a link") }
        guard kind == S_IFREG else { throw IOError(errno: EINVAL, op: "hardlink(\(source)): not a regular file") }

        let temp = temporarySibling(for: destination)
        let rc = source.withCString { src in
            temp.withCString { dst in unsafe link(src, dst) }
        }
        if rc == 0 {
            let moved = temp.withCString { from in
                destination.withCString { to in unsafe rename(from, to) }
            }
            if moved == 0 { return .linked }
            let err = IOError.capturingErrno("rename(\(temp), \(destination))")
            _ = temp.withCString { unsafe unlink($0) }
            throw err
        }

        let linkErr = errno
        guard linkErr == EXDEV || linkErr == ENOTSUP || linkErr == EOPNOTSUPP || linkErr == EMLINK || linkErr == EPERM
        else {
            throw IOError(errno: linkErr, op: "link(\(source), \(temp))")
        }

        let copyMethod: FileCopy.Method
        do throws(IOError) {
            copyMethod = try FileCopy.copy(from: source, to: temp)
        } catch {
            _ = temp.withCString { unsafe unlink($0) }
            throw error
        }
        let moved = temp.withCString { from in
            destination.withCString { to in unsafe rename(from, to) }
        }
        if moved != 0 {
            let err = IOError.capturingErrno("rename(\(temp), \(destination))")
            _ = temp.withCString { unsafe unlink($0) }
            throw err
        }
        return copyMethod == .cloned ? .cloned : .copied
    }

    private static func temporarySibling(for destination: String) -> String {
        let pid = getpid()
        let tid = UInt64(truncatingIfNeeded: ObjectIdentifier(ThreadToken.self).hashValue)
        var counter = 0
        while true {
            let candidate = "\(destination).aemi-hl-\(pid)-\(tid)-\(counter).tmp"
            var st = stat()
            if candidate.withCString({ unsafe lstat($0, &st) }) != 0 {
                return candidate
            }
            counter += 1
        }
    }

    private final class ThreadToken {}
}
