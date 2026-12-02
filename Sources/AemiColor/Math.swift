#if canImport(Darwin)
    internal import Darwin
#elseif canImport(Glibc)
    internal import Glibc
#elseif canImport(Musl)
    internal import Musl
#endif

/// `x` to the power `y`, from the platform's C library (the module is otherwise the standard library only).
@inline(__always)
func power(_ x: Double, _ y: Double) -> Double {
    pow(x, y)
}

@inline(__always)
func cubeRoot(_ x: Double) -> Double {
    cbrt(x)
}

@inline(__always)
func squareRoot(_ x: Double) -> Double {
    sqrt(x)
}

@inline(__always)
func arcTangent2(_ y: Double, _ x: Double) -> Double {
    atan2(y, x)
}

@inline(__always)
func cosine(_ x: Double) -> Double {
    cos(x)
}

@inline(__always)
func sine(_ x: Double) -> Double {
    sin(x)
}
