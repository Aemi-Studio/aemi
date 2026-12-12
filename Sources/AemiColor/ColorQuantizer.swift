internal import AemiKernels

/// Perceptual color quantization in Björn Ottosson's OKLab space using deterministic k-means++
/// seeding (Arthur & Vassilvitskii, SODA 2007) and SIMD batch RGBA8→OKLab conversion
/// (`AemiKernels.rgba8ToOKLab`: 256-entry sRGB→linear LUT + NEON/AVX2 FMA + Halley cube root).
///
/// Pure standard library (`AemiColor` + `AemiKernels` only — zero Foundation dependency).
public enum ColorQuantizer {
    /// Three spatially anchored perceptual tones (`base`, `primary`, `secondary`) suited for
    /// lightweight 3-shape SVG LQIP backdrops and adaptive UI chrome.
    public struct SpatialPalette: Sendable, Hashable {
        public let base: RGB
        public let primary: RGB
        public let secondary: RGB

        public init(base: RGB, primary: RGB, secondary: RGB) {
            self.base = base
            self.primary = primary
            self.secondary = secondary
        }
    }

    private struct WeightedSample {
        let lab: OKLab
        let weight: Double
    }

    private struct OKLabImage {
        let rgba: [UInt8]
        let width: Int
        let height: Int
        let l: [Float]
        let a: [Float]
        let b: [Float]

        var pixelCount: Int { width * height }

        init(rgba: [UInt8], width: Int, height: Int) {
            let count = width * height
            var outL = [Float](repeating: 0, count: count)
            var outA = [Float](repeating: 0, count: count)
            var outB = [Float](repeating: 0, count: count)
            rgba.withUnsafeBufferPointer { src in
                outL.withUnsafeMutableBufferPointer { pL in
                    outA.withUnsafeMutableBufferPointer { pA in
                        outB.withUnsafeMutableBufferPointer { pB in
                            guard
                                let s = src.baseAddress,
                                let lp = pL.baseAddress,
                                let ap = pA.baseAddress,
                                let bp = pB.baseAddress
                            else { return }
                            unsafe AemiKernels.rgba8ToOKLab(
                                rgba: s,
                                pixelCount: count,
                                outL: lp,
                                outA: ap,
                                outB: bp
                            )
                        }
                    }
                }
            }
            self.rgba = rgba
            self.width = width
            self.height = height
            self.l = outL
            self.a = outA
            self.b = outB
        }
    }

    /// Extracts up to `k` representative sRGB colors from an RGBA8 pixel buffer via deterministic
    /// OKLab k-means++ clustering, ordered descending by total cluster weight.
    public static func dominantColors(
        rgba: [UInt8],
        width: Int,
        height: Int,
        k: Int = 3,
        maxIterations: Int = 12
    ) -> [RGB] {
        guard width > 0, height > 0, k > 0, rgba.count >= width * height * 4 else { return [] }
        let image = OKLabImage(rgba: rgba, width: width, height: height)
        return dominantColors(from: image, k: k, maxIterations: maxIterations)
    }

    private static func dominantColors(
        from image: OKLabImage,
        k: Int,
        maxIterations: Int
    ) -> [RGB] {
        var samples: [WeightedSample] = []
        samples.reserveCapacity(image.pixelCount)

        for i in 0 ..< image.pixelCount {
            let alpha = image.rgba[i * 4 + 3]
            guard alpha > 0 else { continue }
            let lab = OKLab(lightness: Double(image.l[i]), a: Double(image.a[i]), b: Double(image.b[i]))
            let chroma = squareRoot(lab.a * lab.a + lab.b * lab.b)
            let weight = (Double(alpha) / 255.0) * (1.0 + 1.5 * chroma)
            samples.append(WeightedSample(lab: lab, weight: weight))
        }
        guard !samples.isEmpty else { return [] }

        let targetK = min(k, samples.count)
        var centroids = seedDeterministicKMeansPP(samples: samples, k: targetK)
        var assignments = [Int](repeating: 0, count: samples.count)

        for _ in 0 ..< maxIterations {
            var changed = false
            for i in samples.indices {
                let s = samples[i].lab
                var bestIdx = 0
                var bestDist = Double.infinity
                for c in centroids.indices {
                    let d = distSquared(s, centroids[c])
                    if d < bestDist {
                        bestDist = d
                        bestIdx = c
                    }
                }
                if assignments[i] != bestIdx {
                    assignments[i] = bestIdx
                    changed = true
                }
            }

            var sumL = [Double](repeating: 0.0, count: targetK)
            var sumA = [Double](repeating: 0.0, count: targetK)
            var sumB = [Double](repeating: 0.0, count: targetK)
            var sumW = [Double](repeating: 0.0, count: targetK)

            for i in samples.indices {
                let c = assignments[i]
                let w = samples[i].weight
                sumL[c] += samples[i].lab.lightness * w
                sumA[c] += samples[i].lab.a * w
                sumB[c] += samples[i].lab.b * w
                sumW[c] += w
            }

            for c in 0 ..< targetK where sumW[c] > 0.0 {
                centroids[c] = OKLab(
                    lightness: sumL[c] / sumW[c],
                    a: sumA[c] / sumW[c],
                    b: sumB[c] / sumW[c]
                )
            }
            if !changed { break }
        }

        var weights = [Double](repeating: 0.0, count: targetK)
        for i in samples.indices { weights[assignments[i]] += samples[i].weight }
        let order = (0 ..< targetK)
            .sorted { a, b in
                if weights[a] != weights[b] { return weights[a] > weights[b] }
                return a < b
            }
        return order.map { centroids[$0].oklch.gamutMappedRGB }
    }

    /// Extracts a 3-tone spatially anchored palette in perceptual OKLab space (single SIMD conversion
    /// pass across the image, zero gamma darkening): `base` is the global OKLab mean; `primary` and
    /// `secondary` are the top-left and bottom-right chroma-weighted OKLab centroids (falling back to
    /// global k-means++ tones when regions collapse to near-identical colors).
    public static func spatialPalette(
        rgba: [UInt8],
        width: Int,
        height: Int
    ) -> SpatialPalette {
        guard width > 0, height > 0, rgba.count >= width * height * 4 else {
            let mid = RGB(red: 0.5, green: 0.5, blue: 0.5)
            return SpatialPalette(base: mid, primary: mid, secondary: mid)
        }
        let image = OKLabImage(rgba: rgba, width: width, height: height)

        let base = averageRegion(in: image, xRange: 0 ..< width, yRange: 0 ..< height, biasChroma: false)
        let primaryMaxX = max(1, (width * 65 + 99) / 100)
        let primaryMaxY = max(1, (height * 65 + 99) / 100)
        var primary = averageRegion(
            in: image,
            xRange: 0 ..< primaryMaxX,
            yRange: 0 ..< primaryMaxY,
            biasChroma: true
        )
        let secMinX = min(max(0, width - 1), (width * 35) / 100)
        let secMinY = min(max(0, height - 1), (height * 35) / 100)
        var secondary = averageRegion(
            in: image,
            xRange: secMinX ..< width,
            yRange: secMinY ..< height,
            biasChroma: true
        )

        if distSquared(primary, secondary) < 0.002 {
            let clusters = dominantColors(from: image, k: 3, maxIterations: 12)
            if clusters.count >= 2 { primary = OKLab(clusters[1]) }
            if clusters.count >= 3 { secondary = OKLab(clusters[2]) }
        }

        return SpatialPalette(
            base: base.oklch.gamutMappedRGB,
            primary: primary.oklch.gamutMappedRGB,
            secondary: secondary.oklch.gamutMappedRGB
        )
    }

    private static func averageRegion(
        in image: OKLabImage,
        xRange: Range<Int>,
        yRange: Range<Int>,
        biasChroma: Bool
    ) -> OKLab {
        var sumL = 0.0
        var sumA = 0.0
        var sumB = 0.0
        var sumW = 0.0
        for y in yRange where y >= 0 && y < image.height {
            let row = y * image.width
            for x in xRange where x >= 0 && x < image.width {
                let pIdx = row + x
                let alpha = image.rgba[pIdx * 4 + 3]
                guard alpha > 0 else { continue }
                let l = Double(image.l[pIdx])
                let a = Double(image.a[pIdx])
                let b = Double(image.b[pIdx])
                let alphaW = Double(alpha) / 255.0
                let chroma = squareRoot(a * a + b * b)
                let w = biasChroma ? alphaW * (1.0 + 2.5 * chroma) : alphaW
                sumL += l * w
                sumA += a * w
                sumB += b * w
                sumW += w
            }
        }
        guard sumW > 0.0 else { return OKLab(RGB(red: 0.5, green: 0.5, blue: 0.5)) }
        return OKLab(lightness: sumL / sumW, a: sumA / sumW, b: sumB / sumW)
    }

    private static func seedDeterministicKMeansPP(samples: [WeightedSample], k: Int) -> [OKLab] {
        var centroids: [OKLab] = []
        centroids.reserveCapacity(k)

        var firstIdx = 0
        var bestScore = -1.0
        for i in samples.indices where samples[i].weight > bestScore {
            bestScore = samples[i].weight
            firstIdx = i
        }
        centroids.append(samples[firstIdx].lab)

        var minDistSq = [Double](repeating: Double.infinity, count: samples.count)
        while centroids.count < k {
            let latest = centroids[centroids.count - 1]
            var bestIdx = 0
            var bestWeightedDist = -1.0
            for i in samples.indices {
                let d = distSquared(samples[i].lab, latest)
                if d < minDistSq[i] { minDistSq[i] = d }
                let score = minDistSq[i] * samples[i].weight
                if score > bestWeightedDist {
                    bestWeightedDist = score
                    bestIdx = i
                }
            }
            centroids.append(samples[bestIdx].lab)
        }
        return centroids
    }

    @inline(__always)
    private static func distSquared(_ a: OKLab, _ b: OKLab) -> Double {
        let dl = a.lightness - b.lightness
        let da = a.a - b.a
        let db = a.b - b.b
        return dl * dl + da * da + db * db
    }
}
