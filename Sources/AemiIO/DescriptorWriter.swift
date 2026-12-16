import Synchronization

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

/// Writes whole messages to a file descriptor it does not own: standard output and standard error, a pipe to a child, a
/// socket. Each call writes all of its bytes before it returns, through short writes, `EINTR` and a descriptor left
/// non-blocking by the parent, and calls are serialized, so two writers never interleave their bytes and what is written
/// in an order arrives in it. The descriptor is never closed.
///
/// A reader that has gone makes a write fail with `EPIPE` (``IOError/isBrokenPipe``), where the system's default is a
/// `SIGPIPE` that ends the process. On Darwin the writer turns the signal off for its descriptor (`F_SETNOSIGPIPE`). Linux
/// has no such flag for pipes: a process that wants the error there calls ``ignoreBrokenPipeSignal()`` once, which is
/// process-wide and so is never done behind its back.
///
/// Promoted from the copies in AemiMCP, Ask, swift-search and VMRunner, and the stream writes of fcheck and swift-search.
public final class DescriptorWriter: Sendable {
    public let fileDescriptor: Int32
    private let lock = Mutex(())

    /// A writer to `fileDescriptor`.
    public init(fileDescriptor: Int32) {
        self.fileDescriptor = fileDescriptor
        #if canImport(Darwin)
            _ = fcntl(fileDescriptor, F_SETNOSIGPIPE, 1)
        #endif
    }

    /// Standard output.
    public static let standardOutput = DescriptorWriter(fileDescriptor: STDOUT_FILENO)

    /// Standard error.
    public static let standardError = DescriptorWriter(fileDescriptor: STDERR_FILENO)

    /// Writes all of `bytes`.
    public func write(_ bytes: some Collection<UInt8>) throws(IOError) {
        let failure: IOError? = lock.withLock { _ in
            let written = bytes.withContiguousStorageIfAvailable { buffer in
                unsafe Self.writeAll(fileDescriptor, UnsafeRawBufferPointer(buffer))
            }
            if let written { return written }
            let copy = Array(bytes)
            return copy.withUnsafeBytes { buffer in unsafe Self.writeAll(fileDescriptor, buffer) }
        }
        if let failure { throw failure }
    }

    /// Writes all of `bytes`: the form a protocol requirement over `[UInt8]` (such as AemiJSONRPC's `JSONRPCSink`) finds.
    public func write(_ bytes: [UInt8]) throws(IOError) {
        let failure: IOError? = lock.withLock { _ in
            bytes.withUnsafeBytes { buffer in unsafe Self.writeAll(fileDescriptor, buffer) }
        }
        if let failure { throw failure }
    }

    /// Writes `text` as UTF-8.
    public func write(_ text: String) throws(IOError) {
        var text = text
        let failure: IOError? = lock.withLock { _ in
            text.withUTF8 { buffer in unsafe Self.writeAll(fileDescriptor, UnsafeRawBufferPointer(buffer)) }
        }
        if let failure { throw failure }
    }

    /// Turns `SIGPIPE` off for the whole process, so a write to a reader that has gone fails with `EPIPE` instead of ending
    /// it: what a server whose client may leave first wants on Linux, where ``DescriptorWriter`` cannot do it per descriptor.
    public static func ignoreBrokenPipeSignal() {
        _ = signal(SIGPIPE, SIG_IGN)
    }

    private static func writeAll(_ descriptor: Int32, _ buffer: UnsafeRawBufferPointer) -> IOError? {
        guard let base = buffer.baseAddress else { return nil }
        var done = 0
        while done < buffer.count {
            let count = unsafe Glue.write(descriptor, base + done, buffer.count - done)
            if count > 0 {
                done += count
                continue
            }
            if count == 0 { return IOError(errno: 0, op: "write(no progress)") }
            let error = IOError.capturingErrno("write")
            switch error.errno {
                case EINTR: continue
                case EAGAIN:
                    // A descriptor the parent left non-blocking: wait until it takes more.
                    var poller = pollfd(fd: descriptor, events: Int16(POLLOUT), revents: 0)
                    _ = unsafe poll(&poller, 1, -1)
                default: return error
            }
        }
        return nil
    }
}

extension IOError {
    /// Whether the reader of a pipe or socket has gone (`EPIPE`).
    public var isBrokenPipe: Bool { errno == EPIPE }
}

/// The C `write`, which the method named `write` would shadow.
private enum Glue {
    static func write(_ descriptor: Int32, _ base: UnsafeRawPointer, _ count: Int) -> Int {
        #if canImport(Darwin)
            unsafe Darwin.write(descriptor, base, count)
        #elseif canImport(Glibc)
            unsafe Glibc.write(descriptor, base, count)
        #elseif canImport(Musl)
            unsafe Musl.write(descriptor, base, count)
        #endif
    }
}
