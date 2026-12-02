/// Björn Ottosson's OKLab perceptual color space (2020) and its polar form OKLCH.
///
/// Pure standard library + `Math.swift` (no Foundation), so `TerminalKit`, `Sunset`, and `Atelier` can share one
/// canonical perceptual color conversion without duplicating matrices or transfer functions.
public struct OKLab: Sendable, Hashable {
    /// Perceptual lightness `L` in `[0, 1]`.
    public let lightness: Double
    /// Green–red opponent axis `a`.
    public let a: Double
    /// Blue–yellow opponent axis `b`.
    public let b: Double

    public init(lightness: Double, a: Double, b: Double) {
        self.lightness = lightness
        self.a = a
        self.b = b
    }

    /// Converts an sRGB colour to OKLab (Ottosson 2020 exact forward matrix).
    public init(_ rgb: RGB) {
        let lr = Self.sRGBToLinear(rgb.red)
        let lg = Self.sRGBToLinear(rgb.green)
        let lb = Self.sRGBToLinear(rgb.blue)

        let l = 0.4122214708 * lr + 0.5363325363 * lg + 0.0514459929 * lb
        let m = 0.2119034982 * lr + 0.6806995451 * lg + 0.1073969566 * lb
        let s = 0.0883024619 * lr + 0.2817188376 * lg + 0.6299787005 * lb

        let lC = cubeRoot(l)
        let mC = cubeRoot(m)
        let sC = cubeRoot(s)

        self.lightness = 0.2104542553 * lC + 0.7936177850 * mC - 0.0040720468 * sC
        self.a = 1.9779984951 * lC - 2.4285922050 * mC + 0.4505937099 * sC
        self.b = 0.0259040371 * lC + 0.7827717662 * mC - 0.8086757660 * sC
    }

    /// Converts back to sRGB (clamped to `[0, 1]` per channel).
    public var rgb: RGB {
        let lC = lightness + 0.3963377774 * a + 0.2158037573 * b
        let mC = lightness - 0.1055613458 * a - 0.0638541728 * b
        let sC = lightness - 0.0894841775 * a - 1.2914855480 * b

        let l = lC * lC * lC
        let m = mC * mC * mC
        let s = sC * sC * sC

        let lr = +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let lg = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let lb = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s

        return RGB(
            red: Self.linearToSRGB(lr),
            green: Self.linearToSRGB(lg),
            blue: Self.linearToSRGB(lb)
        )
    }

    /// Polar form (OKLCH: lightness, chroma, hue in degrees `[0, 360)`).
    public var oklch: OKLCH {
        let chroma = squareRoot(a * a + b * b)
        let radians = arcTangent2(b, a)
        var degrees = radians * (180.0 / .pi)
        if degrees < 0 { degrees += 360.0 }
        return OKLCH(lightness: lightness, chroma: chroma, hueDegrees: degrees)
    }

    /// IEC 61966-2-1 sRGB transfer decode.
    static func sRGBToLinear(_ value: Double) -> Double {
        let clamped = min(max(value, 0), 1)
        return clamped <= 0.04045 ? clamped / 12.92 : power((clamped + 0.055) / 1.055, 2.4)
    }

    /// IEC 61966-2-1 sRGB transfer encode (clamped to `[0, 1]`).
    static func linearToSRGB(_ value: Double) -> Double {
        let clamped = min(max(value, 0), 1)
        return clamped <= 0.0031308 ? 12.92 * clamped : 1.055 * power(clamped, 1.0 / 2.4) - 0.055
    }
}

/// Polar form of Björn Ottosson's OKLab: perceptual lightness, chroma, and hue angle in degrees.
public struct OKLCH: Sendable, Hashable {
    /// Perceptual lightness `L` in `[0, 1]`.
    public let lightness: Double
    /// Chroma `C >= 0`.
    public let chroma: Double
    /// Hue angle in degrees `[0, 360)`.
    public let hueDegrees: Double

    public init(lightness: Double, chroma: Double, hueDegrees: Double) {
        self.lightness = lightness
        self.chroma = max(0, chroma)
        let wrapped = hueDegrees.truncatingRemainder(dividingBy: 360.0)
        self.hueDegrees = wrapped < 0 ? wrapped + 360.0 : wrapped
    }

    public init(_ rgb: RGB) {
        self = OKLab(rgb).oklch
    }

    public var oklab: OKLab {
        let radians = hueDegrees * (.pi / 180.0)
        return OKLab(lightness: lightness, a: chroma * cosine(radians), b: chroma * sine(radians))
    }

    public var rgb: RGB {
        oklab.rgb
    }

    /// Converts to sRGB with binary-search chroma reduction toward the sRGB gamut boundary (CSS Color 4),
    /// preserving perceptual lightness and hue without channel-clipping hue shifts.
    public var gamutMappedRGB: RGB {
        let direct = oklab
        if Self.inSRGBGamut(direct) { return direct.rgb }
        var lo = 0.0
        var hi = chroma
        for _ in 0 ..< 16 {
            let mid = 0.5 * (lo + hi)
            let cand = OKLCH(lightness: lightness, chroma: mid, hueDegrees: hueDegrees).oklab
            if Self.inSRGBGamut(cand) { lo = mid } else { hi = mid }
        }
        return OKLCH(lightness: lightness, chroma: lo, hueDegrees: hueDegrees).oklab.rgb
    }

    private static func inSRGBGamut(_ lab: OKLab) -> Bool {
        let lC = lab.lightness + 0.3963377774 * lab.a + 0.2158037573 * lab.b
        let mC = lab.lightness - 0.1055613458 * lab.a - 0.0638541728 * lab.b
        let sC = lab.lightness - 0.0894841775 * lab.a - 1.2914855480 * lab.b
        let l = lC * lC * lC
        let m = mC * mC * mC
        let s = sC * sC * sC
        let r = +4.0767416621 * l - 3.3077115913 * m + 0.2309699292 * s
        let g = -1.2684380046 * l + 2.6097574011 * m - 0.3413193965 * s
        let b = -0.0041960863 * l - 0.7034186147 * m + 1.7076147010 * s
        return r >= -1e-6 && r <= 1.0 + 1e-6 && g >= -1e-6 && g <= 1.0 + 1e-6 && b >= -1e-6 && b <= 1.0 + 1e-6
    }
}
