/// Accessible Perceptual Contrast Algorithm (APCA W3 / WCAG 3.0 draft, Andrew Somers) and
/// physiological Color-Vision-Deficiency simulation (Machado, Oliveira & Fernandes, IEEE TVCG 2009).
///
/// Unlike WCAG 2.x symmetric ratios (which systematically misrank light-on-dark UI pairs), APCA
/// computes signed perceptual lightness contrast `Lc` in approximately `[-108, +106]`:
/// - Positive `Lc`: dark text on light background (`Lc >= 60` fluent body text, `Lc >= 75` preferred).
/// - Negative `Lc`: light text on dark background (`Lc <= -60` fluent body text, `Lc <= -75` preferred).
public enum APCA {
    private static let sRco = 0.2126729
    private static let sGco = 0.7151522
    private static let sBco = 0.0721750
    private static let blkThrs = 0.022
    private static let blkClmp = 1.414
    private static let normBG = 0.56
    private static let normTXT = 0.57
    private static let revBG = 0.65
    private static let revTXT = 0.62
    private static let scaleBoW = 1.14
    private static let scaleWoB = 1.14
    private static let loBoWOffset = 0.027
    private static let loWoBOffset = 0.027
    private static let loClip = 0.1
    private static let deltaYMin = 0.0005

    /// APCA screen luminance `Y` for an sRGB colour (`2.4` piecewise-free power curve + soft black clamp).
    public static func screenLuminance(_ color: RGB) -> Double {
        let r = power(min(max(color.red, 0), 1), 2.4)
        let g = power(min(max(color.green, 0), 1), 2.4)
        let b = power(min(max(color.blue, 0), 1), 2.4)
        let y = sRco * r + sGco * g + sBco * b
        return y >= blkThrs ? y : y + power(blkThrs - y, blkClmp)
    }

    /// Signed APCA `Lc` contrast for `text` rendered on `background` (`+` for dark-on-light, `-` for light-on-dark).
    public static func contrast(text: RGB, background: RGB) -> Double {
        let txtY = screenLuminance(text)
        let bgY = screenLuminance(background)
        guard abs(bgY - txtY) >= deltaYMin else { return 0 }

        guard bgY > txtY else {
            let sapc = (power(bgY, revBG) - power(txtY, revTXT)) * scaleWoB
            return sapc > -loClip ? 0 : (sapc + loWoBOffset) * 100.0
        }
        let sapc = (power(bgY, normBG) - power(txtY, normTXT)) * scaleBoW
        return sapc < loClip ? 0 : (sapc - loBoWOffset) * 100.0
    }
}

/// Physiological Color-Vision-Deficiency (CVD) dichromat simulation in linear sRGB
/// (Machado, Oliveira & Fernandes, IEEE TVCG 2009: *A Physiologically-based Model for Simulation of
/// Color Vision Deficiency*, severity = 1.0 matrices).
public enum CVD {
    public enum Deficiency: Sendable, CaseIterable {
        case protanopia
        case deuteranopia
        case tritanopia
    }

    /// Simulates how `color` appears under full dichromatic vision `deficiency`.
    public static func simulate(_ color: RGB, _ deficiency: Deficiency) -> RGB {
        let r = OKLab.sRGBToLinear(color.red)
        let g = OKLab.sRGBToLinear(color.green)
        let b = OKLab.sRGBToLinear(color.blue)

        let (nr, ng, nb): (Double, Double, Double)
        switch deficiency {
            case .protanopia:
                nr = 0.152286 * r + 1.052583 * g - 0.204868 * b
                ng = 0.114503 * r + 0.786281 * g + 0.099216 * b
                nb = -0.003882 * r - 0.048116 * g + 1.051998 * b
            case .deuteranopia:
                nr = 0.367322 * r + 0.860646 * g - 0.227968 * b
                ng = 0.280085 * r + 0.672501 * g + 0.047413 * b
                nb = -0.011820 * r + 0.042940 * g + 0.968881 * b
            case .tritanopia:
                nr = 1.255528 * r - 0.076749 * g - 0.178779 * b
                ng = -0.078411 * r + 0.930809 * g + 0.147602 * b
                nb = 0.004733 * r + 0.691367 * g + 0.303900 * b
        }
        return RGB(
            red: OKLab.linearToSRGB(nr),
            green: OKLab.linearToSRGB(ng),
            blue: OKLab.linearToSRGB(nb)
        )
    }
}
