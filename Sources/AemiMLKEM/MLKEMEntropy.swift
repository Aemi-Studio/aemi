#if canImport(Darwin)
    internal import Darwin
#elseif canImport(Glibc)
    internal import Glibc
#endif

/// Operating-system cryptographically secure random byte generator (macOS + Linux, zero Apple-only frameworks).
enum MLKEMEntropy {
    static func randomBytes(count: Int) throws(MLKEMError) -> [UInt8] {
        var bytes = [UInt8](repeating: 0, count: count)
        guard count > 0 else { return bytes }
        #if canImport(Darwin)
            bytes.withUnsafeMutableBytes { buf in
                if let base = buf.baseAddress {
                    arc4random_buf(base, buf.count)
                }
            }
            return bytes
        #elseif canImport(Glibc)
            let ok = bytes.withUnsafeMutableBytes { buf -> Bool in
                guard let base = buf.baseAddress else { return false }
                var filled = 0
                while filled < buf.count {
                    let n = getrandom(base.advanced(by: filled), buf.count - filled, 0)
                    if n > 0 {
                        filled += n
                    } else if errno == EINTR {
                        continue
                    } else {
                        return false
                    }
                }
                return true
            }
            guard ok else { throw .entropyUnavailable }
            return bytes
        #else
            throw .entropyUnavailable
        #endif
    }
}
