/// Operating-system cryptographically secure random byte generator (macOS + Linux, zero unsafe).
enum MLKEMEntropy {
    static func randomBytes(count: Int) throws(MLKEMError) -> [UInt8] {
        guard count > 0 else { return [] }
        var generator = SystemRandomNumberGenerator()
        var bytes = [UInt8](repeating: 0, count: count)
        var index = 0
        while index < count {
            var word = generator.next()
            let take = min(8, count - index)
            for _ in 0 ..< take {
                bytes[index] = UInt8(truncatingIfNeeded: word)
                word >>= 8
                index += 1
            }
        }
        return bytes
    }
}
