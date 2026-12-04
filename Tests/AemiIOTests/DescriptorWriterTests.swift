import AemiIO
import Testing

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#endif

struct DescriptorWriterTests {
    private func pipeEnds() throws -> (read: Int32, write: Int32) {
        var ends: [Int32] = [0, 0]
        try #require(pipe(&ends) == 0)
        return (ends[0], ends[1])
    }

    private static func readAll(_ descriptor: Int32) -> [UInt8] {
        var bytes: [UInt8] = []
        var chunk = [UInt8](repeating: 0, count: 4096)
        while true {
            let count = chunk.withUnsafeMutableBytes { read(descriptor, $0.baseAddress, $0.count) }
            if count <= 0 { return bytes }
            bytes += chunk[..<count]
        }
    }

    @Test func `writes every byte through a full non-blocking pipe, whole messages in order`() async throws {
        let ends = try pipeEnds()
        _ = fcntl(ends.write, F_SETFL, fcntl(ends.write, F_GETFL) | O_NONBLOCK)
        let writer = DescriptorWriter(fileDescriptor: ends.write)
        var line = [UInt8](repeating: 0x61, count: 300_000)
        line.append(0x0A)
        let message = line
        let reader = Task.detached { () -> [UInt8] in Self.readAll(ends.read) }
        await withTaskGroup(of: Void.self) { group in
            for _ in 0 ..< 4 { group.addTask { try? writer.write(message) } }
        }
        try writer.write("end\n")
        close(ends.write)
        let bytes: [UInt8] = await reader.value
        close(ends.read)
        let lengths: [Int] = bytes.split(separator: 0x0A).map { $0.count }
        #expect(lengths == [300_000, 300_000, 300_000, 300_000, 3])
    }

    @Test func `a reader that has gone is an error, not a signal`() throws {
        DescriptorWriter.ignoreBrokenPipeSignal()
        let ends = try pipeEnds()
        close(ends.read)
        let writer = DescriptorWriter(fileDescriptor: ends.write)
        #expect(throws: IOError.self) { try writer.write("lost") }
        do { try writer.write("lost") } catch { #expect(error.isBrokenPipe) }
        close(ends.write)
    }
}
