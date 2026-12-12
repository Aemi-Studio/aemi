import AemiColor
import Testing

@Suite("ColorMix, APCA Unification & ColorQuantizer")
struct ColorScienceTests {
    @Test("Contrast.lightness matches APCA.contrast identically")
    func apcaUnified() {
        let fg = RGB(red: 0.1, green: 0.12, blue: 0.18)
        let bg = RGB(red: 0.96, green: 0.97, blue: 0.99)
        #expect(Contrast.lightness(text: fg, background: bg) == APCA.contrast(text: fg, background: bg))
        #expect(Contrast.lightness(text: bg, background: fg) == APCA.contrast(text: bg, background: fg))
    }

    @Test("ColorMix obeys CSS Color 5 p1+p2<100% alpha multiplier and OKLCH cylindrical hue")
    func colorMixSpecCompliance() {
        let red = Layer(RGB(red: 1, green: 0, blue: 0), opacity: 1)
        let blue = Layer(RGB(red: 0, green: 0, blue: 1), opacity: 1)

        // p1 + p2 = 60% => alphaMultiplier = 0.6, normalized weights 1/3 and 2/3.
        let mixed = ColorMix.mix(in: .srgb, first: red, firstPercent: 20, second: blue, secondPercent: 40)
        #expect(mixed != nil)
        if let mixed {
            #expect(abs(mixed.opacity - 0.6) < 1e-6)
            #expect(abs(mixed.color.red - (1.0 / 3.0)) < 1e-6)
            #expect(abs(mixed.color.blue - (2.0 / 3.0)) < 1e-6)
        }

        // Cylindrical OKLCH shorter vs longer hue path produce distinct hues (magenta vs green/yellow).
        let shortMix = ColorMix.mix(in: .oklch, hue: .shorter, first: red, second: blue)
        let longMix = ColorMix.mix(in: .oklch, hue: .longer, first: red, second: blue)
        #expect(shortMix != nil)
        #expect(longMix != nil)
        if let shortMix, let longMix {
            // Longer arc passes through green; shorter arc passes through purple/magenta.
            #expect(longMix.color.green > shortMix.color.green + 0.2)
        }

        // Powerless achromatic white carries forward red's hue rather than shifting to 0 deg.
        let white = Layer(RGB(red: 1, green: 1, blue: 1), opacity: 1)
        let tint = ColorMix.mix(in: .oklch, first: red, firstPercent: 50, second: white, secondPercent: 50)
        #expect(tint != nil)
        if let tint {
            let tintH = OKLCH(tint.color).hueDegrees
            let redH = OKLCH(red.color).hueDegrees
            let delta = abs(tintH - redH)
            #expect(min(delta, 360 - delta) < 5.0)
        }
    }

    @Test("Layer.overLinear avoids gamma darkening on 50% white over black")
    func linearCompositing() {
        let halfWhite = Layer(RGB(red: 1, green: 1, blue: 1), opacity: 0.5)
        let black = RGB(red: 0, green: 0, blue: 0)
        let gammaMix = halfWhite.over(black)
        let linearMix = halfWhite.overLinear(black)
        // Linear 0.5 luminance encodes to ~0.735 in sRGB, brighter than gamma 0.5.
        #expect(gammaMix.red == 0.5)
        #expect(linearMix.red > 0.72 && linearMix.red < 0.75)
    }

    @Test("ColorQuantizer extracts exact dominant clusters and spatial palette in OKLab")
    func quantizerOKLab() {
        // 4x4 grid: top-left 2x2 red, bottom-right 2x2 blue, rest white.
        var rgba = [UInt8](repeating: 255, count: 4 * 4 * 4)
        for y in 0 ..< 2 {
            for x in 0 ..< 2 {
                let off = (y * 4 + x) * 4
                rgba[off] = 240
                rgba[off + 1] = 20
                rgba[off + 2] = 20
            }
        }
        for y in 2 ..< 4 {
            for x in 2 ..< 4 {
                let off = (y * 4 + x) * 4
                rgba[off] = 20
                rgba[off + 1] = 40
                rgba[off + 2] = 240
            }
        }
        let dominant = ColorQuantizer.dominantColors(rgba: rgba, width: 4, height: 4, k: 3)
        #expect(dominant.count == 3)
        let spatial = ColorQuantizer.spatialPalette(rgba: rgba, width: 4, height: 4)
        #expect(spatial.primary.red > spatial.primary.blue)
        #expect(spatial.secondary.blue > spatial.secondary.red)
    }
}
