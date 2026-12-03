import AemiColor
import Testing

@Suite("OKLab and OKLCH perceptual color space")
struct OKLabTests {
    @Test func `sRGB primaries round-trip through OKLab and OKLCH within 1e-6`() {
        let samples: [RGB] = [
            .black, .white,
            RGB(red: 1, green: 0, blue: 0),
            RGB(red: 0, green: 1, blue: 0),
            RGB(red: 0, green: 0, blue: 1),
            RGB(red: 0.25, green: 0.55, blue: 0.85)
        ]
        for color in samples {
            let roundLab = OKLab(color).rgb
            #expect(abs(roundLab.red - color.red) < 1e-6)
            #expect(abs(roundLab.green - color.green) < 1e-6)
            #expect(abs(roundLab.blue - color.blue) < 1e-6)

            let roundLCH = OKLCH(color).rgb
            #expect(abs(roundLCH.red - color.red) < 1e-6)
            #expect(abs(roundLCH.green - color.green) < 1e-6)
            #expect(abs(roundLCH.blue - color.blue) < 1e-6)
        }
    }

    @Test func `out-of-gamut OKLCH chroma reduces cleanly into sRGB without hue collapse`() {
        let vivid = OKLCH(lightness: 0.7, chroma: 0.45, hueDegrees: 145)
        let mapped = vivid.gamutMappedRGB
        #expect(mapped.red >= 0 && mapped.red <= 1)
        #expect(mapped.green >= 0 && mapped.green <= 1)
        #expect(mapped.blue >= 0 && mapped.blue <= 1)
        let back = OKLCH(mapped)
        #expect(abs(back.lightness - 0.7) < 0.02)
        #expect(abs(back.hueDegrees - 145) < 2.0)
    }

    @Test func `APCA polarity-aware contrast distinguishes dark-on-light and light-on-dark`() {
        let bow = APCA.contrast(text: .black, background: .white)
        let wob = APCA.contrast(text: .white, background: .black)
        #expect(bow > 100.0 && bow < 110.0)
        #expect(wob < -100.0 && wob > -112.0)
        #expect(APCA.contrast(text: .white, background: .white) == 0)
    }

    @Test func `Machado CVD simulation preserves neutral greys and shifts primaries`() {
        let grey = RGB(red: 0.5, green: 0.5, blue: 0.5)
        for kind in CVD.Deficiency.allCases {
            let sim = CVD.simulate(grey, kind)
            #expect(abs(sim.red - 0.5) < 0.02)
            #expect(abs(sim.green - 0.5) < 0.02)
            #expect(abs(sim.blue - 0.5) < 0.02)
        }
        let pureRed = RGB(red: 1, green: 0, blue: 0)
        let protanRed = CVD.simulate(pureRed, .protanopia)
        #expect(protanRed.red < 0.6)
    }
}
