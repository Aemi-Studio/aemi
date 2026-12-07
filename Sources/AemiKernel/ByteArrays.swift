/// Byte arrays made in place.
enum ByteArrays {
    /// `[UInt8](unsafeUninitializedCapacity:initializingWith:)`, without its write to memory every empty array shares.
    ///
    /// Given a capacity of 0, the standard library hands `body` the storage all empty arrays share, then stores the count
    /// into it. The value does not change, but it is a write to memory other threads read without synchronization: the
    /// thread sanitizer reports it against any thread reading an empty array's count, as it did for an empty base64
    /// payload decoded while another test made a dictionary. Here `body` gets an empty buffer of its own, on the stack, and
    /// the result is an ordinary empty array. Any other capacity is the standard library's initializer.
    ///
    /// - Parameters:
    ///   - capacity: How many bytes `body` may initialize.
    ///   - body: Initializes the front of the buffer and sets the count it initialized.
    /// - Returns: The bytes `body` initialized.
    /// - Throws: What `body` throws.
    @unsafe
    static func uninitialized<E: Error>(
        capacity: Int,
        initializingWith body: (inout UnsafeMutableBufferPointer<UInt8>, inout Int) throws(E) -> Void
    ) throws(E) -> [UInt8] {
        guard capacity == 0 else {
            return try unsafe [UInt8](unsafeUninitializedCapacity: capacity, initializingWith: body)
        }
        var failure: E?
        withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 1) { scratch in
            var buffer = unsafe UnsafeMutableBufferPointer(rebasing: scratch[0 ..< 0])
            var initialized = 0
            do throws(E) {
                try unsafe body(&buffer, &initialized)
            } catch {
                failure = error
            }
            precondition(initialized == 0, "ByteArrays: initialized more bytes than the capacity of 0")
        }
        if let failure { throw failure }
        return []
    }
}
