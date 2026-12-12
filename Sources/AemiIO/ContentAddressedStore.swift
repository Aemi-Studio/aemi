#if canImport(Darwin)
    internal import Darwin
#elseif canImport(Glibc)
    internal import Glibc
#elseif canImport(Musl)
    internal import Musl
#endif

/// Content-addressed artifact store backed by atomic writes and POSIX `link(2)` hardlinks.
///
/// Enables Salsa / *Build Systems à la Carte* incremental artifact reuse across static site and
/// documentation builds: unchanged derived files (HTML, CSS, precompressed `.gz`/`.zst`/`.br`,
/// optimized SVGs) are materialized into fresh output directories in O(1) via ``Hardlink/replace(at:linking:)``
/// without re-writing or re-compressing payload bytes.
public struct ContentAddressedStore: Sendable {
    public let rootDirectory: String

    public init(rootDirectory: String) {
        self.rootDirectory = rootDirectory
    }

    /// Returns the canonical path in the store for `(namespace, digest)`.
    public func objectPath(namespace: String, digest: String) -> String {
        let safeNS = sanitizeSegment(namespace)
        let safeDigest = sanitizeSegment(digest)
        let shard = safeDigest.count >= 2 ? String(safeDigest.prefix(2)) : "00"
        return "\(rootDirectory)/\(safeNS)/\(shard)/\(safeDigest)"
    }

    /// True iff an immutable artifact for `(namespace, digest)` already exists in the store.
    public func contains(namespace: String, digest: String) -> Bool {
        let path = objectPath(namespace: namespace, digest: digest)
        var info = stat()
        return path.withCString { unsafe stat($0, &info) } == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    /// Stores `bytes` immutably under `(namespace, digest)` if absent, returning the object path.
    @discardableResult
    public func put(namespace: String, digest: String, bytes: [UInt8]) throws(IOError) -> String {
        let path = objectPath(namespace: namespace, digest: digest)
        if contains(namespace: namespace, digest: digest) {
            return path
        }
        try ensureParentDirectories(for: path)
        try AtomicFile.replace(at: path, with: bytes)
        return path
    }

    /// Materializes the cached artifact for `(namespace, digest)` at `destination` via O(1) hardlink
    /// (with cross-device fallback). Returns `true` on cache hit, `false` on cache miss.
    public func materialize(
        namespace: String,
        digest: String,
        to destination: String
    ) throws(IOError) -> Bool {
        let source = objectPath(namespace: namespace, digest: digest)
        guard contains(namespace: namespace, digest: digest) else { return false }
        try ensureParentDirectories(for: destination)
        _ = try Hardlink.replace(at: destination, linking: source)
        return true
    }

    /// Stores `bytes` under `(namespace, digest)` and immediately hardlinks it to `destination`.
    public func putAndMaterialize(
        namespace: String,
        digest: String,
        bytes: [UInt8],
        to destination: String
    ) throws(IOError) {
        let source = try put(namespace: namespace, digest: digest, bytes: bytes)
        try ensureParentDirectories(for: destination)
        _ = try Hardlink.replace(at: destination, linking: source)
    }

    private func ensureParentDirectories(for filePath: String) throws(IOError) {
        guard let slash = filePath.lastIndex(of: "/"), slash != filePath.startIndex else { return }
        let dir = String(filePath[..<slash])
        try makeDirectories(dir)
    }

    private func makeDirectories(_ path: String) throws(IOError) {
        var info = stat()
        if path.withCString({ unsafe stat($0, &info) }) == 0 {
            if (info.st_mode & S_IFMT) == S_IFDIR { return }
            throw IOError(errno: ENOTDIR, op: "mkdir(\(path))")
        }
        let isAbsolute = path.hasPrefix("/")
        let parts = path.split(separator: "/")
        var current = isAbsolute ? "" : "."
        for part in parts {
            current += "/\(part)"
            if current.withCString({ unsafe stat($0, &info) }) == 0 {
                continue
            }
            if current.withCString({ unsafe mkdir($0, 0o755) }) != 0 && errno != EEXIST {
                throw IOError.capturingErrno("mkdir(\(current))")
            }
        }
    }

    private func sanitizeSegment(_ raw: String) -> String {
        let filtered = raw.map { ch -> Character in
            (ch.isASCII && (ch.isLetter || ch.isNumber || ch == "-" || ch == "_")) ? ch : "_"
        }
        return filtered.isEmpty ? "default" : String(filtered)
    }
}
