/// How well text reads on a background.
public enum Contrast {
    /// WCAG 2's contrast ratio, 1 to 21: (lighter + 0.05) / (darker + 0.05) of the two relative luminances. Text needs
    /// 4.5 (large text 3) for level AA, 7 for AAA.
    public static func ratio(_ first: RGB, _ second: RGB) -> Double {
        ratio(luminance: first.relativeLuminance, second.relativeLuminance)
    }

    /// The same from two relative luminances, 0 to 1 (clamped).
    public static func ratio(luminance first: Double, _ second: Double) -> Double {
        let (a, b) = (clamped(first), clamped(second))
        return (max(a, b) + 0.05) / (min(a, b) + 0.05)
    }

    /// APCA's lightness contrast, Lc (APCA-W3 0.0.98G-4g): about -108 to 106, positive for dark text on a light
    /// background, negative for light on dark, 0 when they are too close. Body text wants |Lc| of 75 or more, large text
    /// 60, other text 45. Its sign and its asymmetry are the point: it is not symmetric in text and background.
    ///
    /// Delegates to ``APCA/contrast(text:background:)`` so `AemiColor` maintains a single canonical APCA formula.
    public static func lightness(text: RGB, background: RGB) -> Double {
        APCA.contrast(text: text, background: background)
    }

    private static func clamped(_ value: Double) -> Double {
        value.isNaN ? 0 : min(max(value, 0), 1)
    }
}
