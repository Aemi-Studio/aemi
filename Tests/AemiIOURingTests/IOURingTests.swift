#if canImport(Glibc) || canImport(Musl)
    import AemiIOURing
    import Testing

    #if canImport(Glibc)
        import Glibc
    #else
        import Musl
    #endif

    /// The io_uring primitive against a real kernel. Every test skips (passes trivially) where io_uring is unavailable: a container or
    /// sandbox may forbid it, and the transport falls back to epoll there.
    @Suite(.enabled(if: IOURing.isAvailable, "io_uring is not available on this kernel"))
    struct IOURingTests {
        private static let pollIn: UInt32 = 0x001
        private static let pollOut: UInt32 = 0x004

        private func makePipe() -> (read: Int32, write: Int32) {
            var fds: [Int32] = [0, 0]
            #expect(pipe(&fds) == 0)
            return (fds[0], fds[1])
        }

        @Test
        func `a no-op completes and carries its user data back`() throws {
            let ring = try IOURing(entries: 8)
            #expect(ring.nop(userData: 0xABCD))
            ring.wait(block: true)
            var seen: [IOURing.Completion] = []
            ring.drainCompletions { seen.append($0) }
            #expect(seen == [IOURing.Completion(userData: 0xABCD, result: 0, flags: 0)])
        }

        @Test
        func `a one-shot poll fires once the descriptor is readable and returns the ready mask`() throws {
            let ring = try IOURing(entries: 8)
            let (reader, writer) = makePipe()
            defer {
                close(reader)
                close(writer)
            }
            #expect(ring.pollAdd(fd: reader, events: Self.pollIn, userData: 7))
            ring.wait(block: false)  // submits; nothing is readable yet
            var early = 0
            ring.drainCompletions { _ in early += 1 }
            #expect(early == 0)
            #expect(write(writer, "x", 1) == 1)
            ring.wait(block: true)
            var seen: [IOURing.Completion] = []
            ring.drainCompletions { seen.append($0) }
            #expect(seen.count == 1 && seen[0].userData == 7 && seen[0].result > 0)
            #expect(UInt32(seen[0].result) & Self.pollIn != 0)
        }

        @Test
        func `several submissions made before a wait are handed to the kernel by that one wait`() throws {
            let ring = try IOURing(entries: 16)
            var pipes: [(read: Int32, write: Int32)] = []
            defer {
                for pair in pipes {
                    close(pair.read)
                    close(pair.write)
                }
            }
            for index in 0 ..< 5 {
                let pair = makePipe()
                pipes.append(pair)
                #expect(write(pair.write, "x", 1) == 1)
                #expect(ring.pollAdd(fd: pair.read, events: Self.pollIn, userData: UInt64(100 + index)))
            }
            ring.wait(block: true)  // one call: submit five polls, wait for the first completion
            var users = Set<UInt64>()
            var guardrail = 0
            while users.count < 5 && guardrail < 100 {
                ring.drainCompletions { users.insert($0.userData) }
                if users.count < 5 { ring.wait(block: true) }
                guardrail += 1
            }
            #expect(users == Set((100 ..< 105).map(UInt64.init)))
        }

        @Test
        func `a cancel completes the in-flight poll with ECANCELED and itself with zero`() throws {
            let ring = try IOURing(entries: 8)
            let (reader, writer) = makePipe()
            defer {
                close(reader)
                close(writer)
            }
            #expect(ring.pollAdd(fd: reader, events: Self.pollIn, userData: 41))
            ring.wait(block: false)
            #expect(ring.cancel(target: 41, userData: 42))
            ring.wait(block: true)
            var results: [UInt64: Int32] = [:]
            var guardrail = 0
            while results.count < 2 && guardrail < 50 {
                ring.drainCompletions { results[$0.userData] = $0.result }
                if results.count < 2 { ring.wait(block: true) }
                guardrail += 1
            }
            #expect(results[41] == -ECANCELED)
            #expect(results[42] == 0)
        }

        @Test
        func `a thread blocked in wait is woken by a submission from another thread`() async throws {
            let ring = try IOURing(entries: 8)
            let posted = Task.detached {
                try await Task.sleep(for: .milliseconds(100))
                ring.nop(userData: 9)
                ring.submitNow()
            }
            ring.wait(block: true)  // parks in the kernel until the other thread's no-op completes
            var seen: [UInt64] = []
            ring.drainCompletions { seen.append($0.userData) }
            #expect(seen == [9])
            try await posted.value
        }

        /// Regression (found in a real Linux 7.3 guest): the completion queue is smaller than the submissions in flight, the kernel holds
        /// the surplus until asked, and a loop that reaps and waits only when idle stalled at the queue size (8 of 40).
        @Test
        func `more completions than the queue holds are all delivered to a loop that waits only when idle`() throws {
            let ring = try IOURing(entries: 4)
            for index in 0 ..< 40 {
                #expect(ring.nop(userData: UInt64(index)))
            }
            ring.submitNow()
            var seen = Set<UInt64>()
            var turns = 0
            while seen.count < 40 && turns < 100 {
                ring.wait(block: seen.isEmpty)
                ring.drainCompletions { seen.insert($0.userData) }
                turns += 1
            }
            #expect(seen.count == 40)
        }

        @Test
        func `more submissions than the queue holds are flushed to the kernel instead of lost`() throws {
            let ring = try IOURing(entries: 4)
            for index in 0 ..< 40 {
                #expect(ring.nop(userData: UInt64(index)))
            }
            ring.submitNow()
            var seen = Set<UInt64>()
            var turns = 0
            while seen.count < 40 && turns < 200 {
                ring.drainCompletions { seen.insert($0.userData) }
                if seen.count < 40 { ring.wait(block: true) }
                turns += 1
            }
            #expect(seen.count == 40)
        }

        @Test
        func
            `hardenedLoop options (SINGLE_ISSUER + DEFER_TASKRUN + restrictions) and provided buffer ring multishot recv work end to end`()
            throws
        {
            let ring = try IOURing(entries: 16, options: .hardenedLoop)
            let pbuf = try ring.registerProvidedBufferRing(entries: 8, bufferSize: 256, groupID: 0)

            var pair: [Int32] = [0, 0]
            #expect(socketpair(AF_UNIX, SOCK_STREAM, 0, &pair) == 0)
            defer {
                close(pair[0])
                close(pair[1])
            }
            #expect(ring.recvProvided(fd: pair[0], groupID: 0, multishot: true, userData: 500))
            ring.wait(block: false)

            let payload = Array("hello-uring-pbuf".utf8)
            #expect(payload.withUnsafeBytes { write(pair[1], $0.baseAddress, $0.count) } == payload.count)
            ring.wait(block: true)

            var received: [UInt8] = []
            ring.drainCompletions { cqe in
                guard cqe.userData == 500, cqe.result > 0, let bid = cqe.bufferID else { return }
                pbuf.withReceivedBytes(bufferID: bid, length: Int(cqe.result)) { bytes in
                    received.append(contentsOf: bytes)
                }
            }
            #expect(received == payload)
            #expect(ring.telemetry.completed >= 1)
            #expect(ring.telemetry.enterCalls >= 2)
        }
    }
#endif
