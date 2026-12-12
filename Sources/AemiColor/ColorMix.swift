/// W3C CSS Color 4/5 compliant color interpolation (`color-mix(in <space> [<hue-method>], c1 p1?, c2 p2?)`).
///
/// Implements:
/// - CSS Color 5 §2.2 percentage normalization (including `p1 + p2 < 100%` alpha multiplier and `p1 + p2 > 100%` scaling),
/// - CSS Color 4 §12.3 premultiplied alpha interpolation,
/// - CSS Color 4 §12.4 cylindrical OKLCH hue interpolation (`shorter`, `longer`, `increasing`, `decreasing`)
///   with powerless/achromatic hue carry-forward, and
/// - CSS Color 4 binary-search OKLCH chroma gamut mapping into sRGB (`OKLCH.gamutMappedRGB`).
public enum ColorMix {
    /// Interpolation color space.
    public enum Space: Sendable, Hashable {
        case srgb
        case srgbLinear
        case oklab
        case oklch
    }

    /// Cylindrical hue interpolation strategy (CSS Color 4 §12.4).
    public enum HueMethod: Sendable, Hashable {
        case shorter
        case longer
        case increasing
        case decreasing
    }

    private static let achromaticEpsilon = 1e-6

    /// Mixes `first` and `second` in `space` according to W3C CSS Color 5 `color-mix()` rules.
    ///
    /// Returns `nil` when both percentages normalize to `0%` (undefined mix per spec).
    public static func mix(
        in space: Space,
        hue: HueMethod = .shorter,
        first: Layer,
        firstPercent p1: Double? = nil,
        second: Layer,
        secondPercent p2: Double? = nil
    ) -> Layer? {
        guard let (w1, w2, alphaMultiplier) = normalizeWeights(p1: p1, p2: p2) else {
            return nil
        }

        let a1 = first.opacity
        let a2 = second.opacity
        let interpAlpha = a1 * w1 + a2 * w2
        let finalAlpha = min(max(interpAlpha * alphaMultiplier, 0.0), 1.0)

        guard interpAlpha > 1e-9 else {
            return Layer(RGB(red: 0, green: 0, blue: 0), opacity: 0.0)
        }

        let rgb: RGB
        switch space {
            case .srgb:
                let r = (first.color.red * a1 * w1 + second.color.red * a2 * w2) / interpAlpha
                let g = (first.color.green * a1 * w1 + second.color.green * a2 * w2) / interpAlpha
                let b = (first.color.blue * a1 * w1 + second.color.blue * a2 * w2) / interpAlpha
                rgb = RGB(red: clamp01(r), green: clamp01(g), blue: clamp01(b))

            case .srgbLinear:
                let r =
                    (OKLab.sRGBToLinear(first.color.red) * a1 * w1
                        + OKLab.sRGBToLinear(second.color.red) * a2 * w2) / interpAlpha
                let g =
                    (OKLab.sRGBToLinear(first.color.green) * a1 * w1
                        + OKLab.sRGBToLinear(second.color.green) * a2 * w2) / interpAlpha
                let b =
                    (OKLab.sRGBToLinear(first.color.blue) * a1 * w1
                        + OKLab.sRGBToLinear(second.color.blue) * a2 * w2) / interpAlpha
                rgb = RGB(
                    red: OKLab.linearToSRGB(r),
                    green: OKLab.linearToSRGB(g),
                    blue: OKLab.linearToSRGB(b)
                )

            case .oklab:
                let l1 = OKLab(first.color)
                let l2 = OKLab(second.color)
                let L = (l1.lightness * a1 * w1 + l2.lightness * a2 * w2) / interpAlpha
                let a = (l1.a * a1 * w1 + l2.a * a2 * w2) / interpAlpha
                let b = (l1.b * a1 * w1 + l2.b * a2 * w2) / interpAlpha
                rgb = OKLab(lightness: L, a: a, b: b).oklch.gamutMappedRGB

            case .oklch:
                let c1 = OKLCH(first.color)
                let c2 = OKLCH(second.color)
                let L = (c1.lightness * a1 * w1 + c2.lightness * a2 * w2) / interpAlpha
                let C = (c1.chroma * a1 * w1 + c2.chroma * a2 * w2) / interpAlpha
                let H = interpolateHue(
                    c1: c1,
                    c2: c2,
                    t: w2,
                    method: hue
                )
                rgb = OKLCH(lightness: L, chroma: max(0.0, C), hueDegrees: H).gamutMappedRGB
        }

        return Layer(rgb, opacity: finalAlpha)
    }

    /// CSS Color 5 §2.2 percentage normalization.
    static func normalizeWeights(p1: Double?, p2: Double?) -> (w1: Double, w2: Double, alphaMultiplier: Double)? {
        var x1: Double
        var x2: Double
        switch (p1, p2) {
            case (nil, nil):
                x1 = 50.0
                x2 = 50.0
            case (let a?, nil):
                x1 = clampPercent(a)
                x2 = 100.0 - x1
            case (nil, let b?):
                x2 = clampPercent(b)
                x1 = 100.0 - x2
            case (let a?, let b?):
                x1 = clampPercent(a)
                x2 = clampPercent(b)
        }
        let sum = x1 + x2
        guard sum > 1e-9 else { return nil }
        let alphaMultiplier = sum < 100.0 ? (sum / 100.0) : 1.0
        return (x1 / sum, x2 / sum, alphaMultiplier)
    }

    /// CSS Color 4 §12.4 cylindrical hue interpolation with achromatic powerless-hue carry-forward.
    private static func interpolateHue(
        c1: OKLCH,
        c2: OKLCH,
        t: Double,
        method: HueMethod
    ) -> Double {
        let p1Powerless = c1.chroma < achromaticEpsilon
        let p2Powerless = c2.chroma < achromaticEpsilon
        if p1Powerless && p2Powerless { return 0.0 }
        if p1Powerless { return c2.hueDegrees }
        if p2Powerless { return c1.hueDegrees }

        var h1 = c1.hueDegrees
        var h2 = c2.hueDegrees
        let diff = h2 - h1
        switch method {
            case .shorter:
                if diff > 180.0 {
                    h1 += 360.0
                } else if diff < -180.0 {
                    h2 += 360.0
                }
            case .longer:
                if diff > 0.0 && diff < 180.0 {
                    h1 += 360.0
                } else if diff > -180.0 && diff <= 0.0 {
                    h2 += 360.0
                }
            case .increasing:
                if h2 < h1 { h2 += 360.0 }
            case .decreasing:
                if h1 < h2 { h1 += 360.0 }
        }
        let mixed = h1 + (h2 - h1) * t
        let wrapped = mixed.truncatingRemainder(dividingBy: 360.0)
        return wrapped < 0.0 ? wrapped + 360.0 : wrapped
    }

    private static func clampPercent(_ value: Double) -> Double {
        value.isNaN ? 0.0 : min(max(value, 0.0), 100.0)
    }

    private static func clamp01(_ value: Double) -> Double {
        value.isNaN ? 0.0 : min(max(value, 0.0), 1.0)
    }
}
