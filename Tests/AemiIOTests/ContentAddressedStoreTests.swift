import AemiIO
import Foundation
import Testing

#if canImport(Darwin)
    import Darwin
#elseif canImport(Glibc)
    import Glibc
#elseif canImport(Musl)
    import Musl
#endif

@Suite("Hardlink & ContentAddressedStore")
struct ContentAddressedStoreTests {
    @Test("Hardlink shares inode and ContentAddressedStore materializes cached artifacts")
    func hardlinkAndCAS() throws {
        let base = FileManager.default.temporaryDirectory
            .appendingPathComponent("aemi-cas-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: base) }
        try FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)

        let cas = ContentAddressedStore(rootDirectory: base.appendingPathComponent("cas").path)
        let out1 = base.appendingPathComponent("out/a/page.html").path
        let out2 = base.appendingPathComponent("out/b/page.html").path
        let payload = Array("<!doctype html><title>hi</title>".utf8)

        #expect(!cas.contains(namespace: "html", digest: "abc123"))
        try cas.putAndMaterialize(namespace: "html", digest: "abc123", bytes: payload, to: out1)
        #expect(cas.contains(namespace: "html", digest: "abc123"))

        let hit = try cas.materialize(namespace: "html", digest: "abc123", to: out2)
        #expect(hit)

        let read1 = try Data(contentsOf: URL(fileURLWithPath: out1))
        let read2 = try Data(contentsOf: URL(fileURLWithPath: out2))
        #expect(Array(read1) == payload)
        #expect(Array(read2) == payload)

        // Both materialized files must share the exact same inode as the CAS object.
        var st1 = stat()
        var st2 = stat()
        #expect(out1.withCString { stat($0, &st1) } == 0)
        #expect(out2.withCString { stat($0, &st2) } == 0)
        #expect(st1.st_ino == st2.st_ino)
        #expect(st1.st_nlink >= 3)
    }
}
