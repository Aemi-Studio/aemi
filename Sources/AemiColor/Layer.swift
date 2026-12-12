/// A colour with an opacity, laid over what is under it.
public struct Layer: Sendable, Hashable {
    public let color: RGB
    /// 0 (nothing of it) to 1 (opaque); clamped.
    public let opacity: Double

    public init(_ color: RGB, opacity: Double = 1) {
        self.color = color
        self.opacity = opacity.isNaN ? 0 : min(max(opacity, 0), 1)
    }

    /// This layer over `below`, mixed on the gamma-encoded components, as Core Animation and browsers composite by
    /// default (not in linear light).
    public func over(_ below: RGB) -> RGB {
        RGB(
            red: color.red * opacity + below.red * (1 - opacity),
            green: color.green * opacity + below.green * (1 - opacity),
            blue: color.blue * opacity + below.blue * (1 - opacity)
        )
    }

    /// This layer over `below`, mixed in physically linear sRGB light (Porter & Duff, SIGGRAPH 1984),
    /// avoiding the gamma-darkening error of naive sRGB compositing.
    public func overLinear(_ below: RGB) -> RGB {
        let fr = OKLab.sRGBToLinear(color.red)
        let fg = OKLab.sRGBToLinear(color.green)
        let fb = OKLab.sRGBToLinear(color.blue)
        let br = OKLab.sRGBToLinear(below.red)
        let bg = OKLab.sRGBToLinear(below.green)
        let bb = OKLab.sRGBToLinear(below.blue)
        let inv = 1.0 - opacity
        return RGB(
            red: OKLab.linearToSRGB(fr * opacity + br * inv),
            green: OKLab.linearToSRGB(fg * opacity + bg * inv),
            blue: OKLab.linearToSRGB(fb * opacity + bb * inv)
        )
    }

    /// What shows through `layers`, listed from the bottom up, laid on `base`.
    public static func composite(_ layers: [Self], over base: RGB) -> RGB {
        layers.reduce(base) { below, layer in layer.over(below) }
    }
}
