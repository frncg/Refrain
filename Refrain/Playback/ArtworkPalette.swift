import CoreGraphics
import simd
import SwiftUI

extension Artwork {
    /// The artwork's colours: `primary` are the ones covering most of it, `accent` the most vivid
    /// ones that clearly differ from those. Found by k-means in OKLab, where distance follows how
    /// different colours look, over a 32×32 downscale. Colours are linear sRGB.
    struct Palette: Equatable {
        var primary: [SIMD3<Float>]
        var accent: [SIMD3<Float>]
        /// The one colour the background is mostly made of (`dominantCluster`).
        var dominant: SIMD3<Float>

        static let black = Palette(primary: [.zero], accent: [.zero])

        /// `dominant` for the background, with at least `minimumChroma`, so a pale or muted backdrop
        /// still shows its hue once the scrim darkens it. Greys stay grey.
        var dominantColor: Color { Self.color(vividDominant) }
        /// `dominant` raised to `minimumChroma` (`vivid(_:hue:)`), toward the border's more colourful
        /// pixels of a similar hue.
        var vividDominant: SIMD3<Float>
        /// The hue (OKLab a, b) of the border's pixels near `dominant`'s hue and more colourful.
        static let hueHintRange: Float = .pi / 4
        static let hintChroma: Float = 0.03

        static let minimumChroma: Float = 0.06
        static let greyChroma: Float = 0.012

        /// Raises a muted colour to `minimumChroma`. Its own hue is unreliable when it's that muted
        /// (Say Now's cream paper is faintly peach, which darkens to brown), so it turns toward `hue`
        /// (an OKLab a, b direction) when given, more so the more muted it is.
        static func vivid(_ rgb: SIMD3<Float>, hue: SIMD2<Float>? = nil) -> SIMD3<Float> {
            var lab = OKLab(rgb)
            let chroma = lab.chroma
            guard chroma >= greyChroma, chroma < minimumChroma else { return rgb }
            var direction = SIMD2(lab.a, lab.b) / chroma
            if let hue, simd_length(hue) > 0 {
                // Below half the minimum, its own hue is noise and the hint replaces it.
                let own = max(chroma / minimumChroma * 2 - 1, 0)
                direction = simd_normalize(direction * own + simd_normalize(hue) * (1 - own))
            }
            lab.a = direction.x * minimumChroma
            lab.b = direction.y * minimumChroma
            return simd_clamp(lab.linearRGB, .zero, .one)
        }
        var primaryColors: [Color] { primary.map(Self.color) }
        var accentColors: [Color] { accent.map(Self.color) }

        private static func color(_ rgb: SIMD3<Float>) -> Color {
            Color(.sRGBLinear, red: Double(rgb.x), green: Double(rgb.y), blue: Double(rgb.z))
        }

        static let clusters = 6
        /// A colour covering at least this share of the artwork can be a primary one.
        static let primaryShare: Float = 0.08
        /// …and an accent at least this share, so a few stray pixels don't count.
        static let accentShare: Float = 0.015
        /// OKLab distances: primaries closer than `merge` are one colour; an accent must be at least
        /// `distinct` from every primary, with at least `vivid` chroma.
        static let merge: Float = 0.08
        static let distinct: Float = 0.12
        static let vivid: Float = 0.05

        /// A dominant colour must be at least this light (OKLab L), as long as one is.
        static let dominantLightness: Float = 0.3
        /// The outer ring of the 32×32 downscale, this many pixels deep, counts as the artwork's border.
        static let borderDepth = 3
        /// How close (OKLab) border pixels must be to count as one backdrop colour.
        static let backdropRadius: Float = 0.05
        /// A frame around the artwork (a cover's white or cream border) is at most this many pixels
        /// deep at 32×32, and differs by this much (OKLab) from what's inside it.
        static let frameDepth = 3
        static let frameContrast: Float = 0.08
        /// How much more a colourful backdrop candidate counts, per unit of OKLab chroma.
        static let backdropVividness: Float = 8

        init(primary: [SIMD3<Float>], accent: [SIMD3<Float>], dominant: SIMD3<Float>? = nil) {
            self.primary = primary
            self.accent = accent
            self.dominant = dominant ?? Self.dominant(of: primary)
            vividDominant = Self.vivid(self.dominant)
        }

        init(_ image: CGImage) {
            guard let pixels = Self.pixels(of: image), !pixels.isEmpty else {
                self = .black
                return
            }
            self.init(pixels: pixels)
        }

        init(pixels: [SIMD3<Float>]) {
            let labs = pixels.map { OKLab($0) }
            let clusters = Self.kMeans(labs, pixels: pixels, k: Self.clusters)
                .sorted { $0.share > $1.share }

            var primary: [Cluster] = []
            for cluster in clusters where primary.count < 3 {
                guard cluster.share >= Self.primaryShare || primary.isEmpty else { continue }
                if primary.contains(where: { $0.lab.distance(to: cluster.lab) < Self.merge }) { continue }
                primary.append(cluster)
            }

            let candidates = clusters.filter { cluster in
                cluster.share >= Self.accentShare
                    && !primary.contains { $0.rgb == cluster.rgb }
                    && primary.allSatisfy { $0.lab.distance(to: cluster.lab) >= Self.distinct }
            }
            // Vivid first, weighed a little by how much of the artwork it covers.
            func score(_ cluster: Cluster) -> Float { cluster.lab.chroma * cluster.share.squareRoot() }
            var accent: [SIMD3<Float>] = candidates
                .filter { $0.lab.chroma >= Self.vivid }
                .sorted { score($0) > score($1) }
                .prefix(2)
                .map(\.rgb)
            if accent.isEmpty, let different = candidates.first {
                accent = [different.rgb]
            }
            if accent.isEmpty, let main = primary.first {
                // Nothing else in the artwork: a lighter, more vivid version of its main colour.
                var lab = main.lab
                lab.l = min(lab.l + 0.18, 0.95)
                lab.a *= 1.3
                lab.b *= 1.3
                accent = [lab.linearRGB]
            }

            self.primary = primary.map(\.rgb)
            self.accent = accent
            let backdrop = Self.backdrop(labs: labs, pixels: pixels)
            dominant = backdrop?.rgb
                ?? Self.dominantCluster(clusters).map { $0.borderRGB ?? $0.rgb }
                ?? self.primary[0]
            let hint = backdrop.flatMap { Self.hueHint(near: OKLab($0.rgb), in: $0.border.map { labs[$0] }) }
            vividDominant = Self.vivid(dominant, hue: hint)
        }

        /// The hue of border pixels more colourful than `dominant`, weighted by chroma squared, within
        /// `hueHintRange` of its hue: the pink roses on cream paper, not the skin beside a blue sky.
        private static func hueHint(near dominant: OKLab, in border: [OKLab]) -> SIMD2<Float>? {
            guard dominant.chroma >= greyChroma else { return nil }
            let hue = atan2(dominant.b, dominant.a)
            var sum = SIMD2<Float>.zero
            // Clearly more colourful: the paper's own faint peach shouldn't outvote its roses.
            let threshold = max(dominant.chroma * 2, hintChroma)
            for lab in border where lab.chroma > threshold {
                var difference = abs(atan2(lab.b, lab.a) - hue)
                if difference > .pi { difference = 2 * .pi - difference }
                guard difference <= hueHintRange else { continue }
                sum += SIMD2(lab.a, lab.b) * lab.chroma * lab.chroma
            }
            return simd_length(sum) > 0 ? sum : nil
        }

        /// A backdrop's colour fills most of an artwork's border, so it's the border's most common
        /// colour: the border pixel with the most others within `backdropRadius`, averaged with them.
        /// Only if they're a fifth of the border or more, and not near black.
        private static func backdrop(labs: [OKLab], pixels: [SIMD3<Float>]) -> (rgb: SIMD3<Float>, border: [Int])? {
            let side = Int(Double(labs.count).squareRoot())
            guard side * side == labs.count, side > (borderDepth + frameDepth) * 2 else { return nil }
            func depth(_ index: Int) -> Int {
                let (row, column) = (index / side, index % side)
                return min(row, column, side - 1 - row, side - 1 - column)
            }
            func ring(_ level: Int) -> [Int] { labs.indices.filter { depth($0) == level } }
            func mean(_ indices: [Int]) -> OKLab {
                OKLab(indices.reduce(SIMD3<Float>.zero) { $0 + pixels[$1] } / Float(max(indices.count, 1)))
            }
            // Skip a frame: an outer ring of one colour that the artwork inside it doesn't continue.
            var inset = 0
            while inset < frameDepth {
                let outer = ring(inset)
                let color = mean(outer)
                let uniform = outer.filter { labs[$0].distance(to: color) < backdropRadius }.count
                guard Float(uniform) >= Float(outer.count) * 0.85,
                      mean(ring(inset + 2)).distance(to: color) > frameContrast
                else { break }
                inset += 1
            }
            let border = labs.indices.filter { (inset..<inset + borderDepth).contains(depth($0)) }
            // Colourful candidates count for more: a red backdrop varies more than a white strip
            // of text across the bottom, so it gathers fewer pixels within the radius.
            var best: [Int] = []
            var bestScore: Float = 0
            for center in border where labs[center].l >= dominantLightness {
                let near = border.filter { labs[$0].distance(to: labs[center]) < backdropRadius }
                let score = Float(near.count) * (1 + backdropVividness * labs[center].chroma)
                if score > bestScore { (best, bestScore) = (near, score) }
            }
            guard Float(best.count) >= Float(border.count) / 5 else { return nil }
            return (best.reduce(SIMD3<Float>.zero) { $0 + pixels[$1] } / Float(best.count), border)
        }

        /// What an artwork's background usually is: the cluster covering the most of the artwork and
        /// of its border together, skipping near black when there's anything else. Its colour is taken
        /// from its border pixels when it has enough there, since the cluster as a whole also takes in
        /// nearby colours (a blue backdrop came out grey with the rhinestones it was clustered with).
        private static func dominantCluster(_ clusters: [Cluster]) -> Cluster? {
            let light = clusters.filter { $0.lab.l >= dominantLightness }
            return (light.isEmpty ? clusters : light).max { $0.share + $0.border < $1.share + $1.border }
        }

        private static func dominant(of primary: [SIMD3<Float>]) -> SIMD3<Float> {
            primary.first { OKLab($0).l >= dominantLightness } ?? primary.first ?? .zero
        }

        private struct Cluster {
            var lab: OKLab
            var rgb: SIMD3<Float>
            var share: Float
            /// The share of the artwork's border pixels in this cluster, and their average colour.
            var border: Float = 0
            var borderRGB: SIMD3<Float>? = nil
        }

        /// Starts from colours spread as far apart as possible, so the result doesn't depend on chance.
        private static func kMeans(_ labs: [OKLab], pixels: [SIMD3<Float>], k: Int) -> [Cluster] {
            var centers = [labs[labs.count / 2]]
            var nearest = labs.map { $0.distance(to: centers[0]) }
            while centers.count < min(k, labs.count) {
                guard let far = nearest.indices.max(by: { nearest[$0] < nearest[$1] }), nearest[far] > 0 else { break }
                centers.append(labs[far])
                for index in labs.indices {
                    nearest[index] = min(nearest[index], labs[index].distance(to: labs[far]))
                }
            }

            var assignment = [Int](repeating: 0, count: labs.count)
            for _ in 0..<10 {
                for (index, lab) in labs.enumerated() {
                    assignment[index] = centers.indices.min { lab.distance(to: centers[$0]) < lab.distance(to: centers[$1]) }!
                }
                var sums = [SIMD3<Float>](repeating: .zero, count: centers.count)
                var counts = [Float](repeating: 0, count: centers.count)
                for (index, cluster) in assignment.enumerated() {
                    sums[cluster] += labs[index].vector
                    counts[cluster] += 1
                }
                for index in centers.indices where counts[index] > 0 {
                    centers[index] = OKLab(vector: sums[index] / counts[index])
                }
            }

            // Each cluster's colour is its pixels' average in linear light, as the eye would blend them.
            var rgbSums = [SIMD3<Float>](repeating: .zero, count: centers.count)
            var counts = [Float](repeating: 0, count: centers.count)
            var borderSums = [SIMD3<Float>](repeating: .zero, count: centers.count)
            var borderCounts = [Float](repeating: 0, count: centers.count)
            let side = Int(Double(labs.count).squareRoot())
            let isSquare = side * side == labs.count
            for (index, cluster) in assignment.enumerated() {
                rgbSums[cluster] += pixels[index]
                counts[cluster] += 1
                let (row, column) = (index / max(side, 1), index % max(side, 1))
                if isSquare, min(row, column, side - 1 - row, side - 1 - column) < borderDepth {
                    borderSums[cluster] += pixels[index]
                    borderCounts[cluster] += 1
                }
            }
            let borderTotal = max(borderCounts.reduce(0, +), 1)
            return centers.indices.compactMap { index in
                guard counts[index] > 0 else { return nil }
                let rgb = rgbSums[index] / counts[index]
                let border = borderCounts[index] / borderTotal
                return Cluster(
                    lab: OKLab(rgb), rgb: rgb, share: counts[index] / Float(labs.count),
                    border: border,
                    borderRGB: border >= 0.1 ? borderSums[index] / borderCounts[index] : nil
                )
            }
        }

        private static func pixels(of image: CGImage) -> [SIMD3<Float>]? {
            let side = 32
            guard let space = CGColorSpace(name: CGColorSpace.extendedLinearSRGB),
                  let context = CGContext(
                      data: nil, width: side, height: side, bitsPerComponent: 32, bytesPerRow: side * 16, space: space,
                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.floatComponents.rawValue
                          | CGBitmapInfo.byteOrder32Little.rawValue
                  )
            else { return nil }
            context.interpolationQuality = .high
            context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
            guard let data = context.data else { return nil }
            let floats = UnsafeBufferPointer(start: data.assumingMemoryBound(to: Float.self), count: side * side * 4)
            return stride(from: 0, to: floats.count, by: 4).map { index -> SIMD3<Float> in
                let rgb = SIMD3<Float>(floats[index], floats[index + 1], floats[index + 2])
                return simd_clamp(rgb, SIMD3<Float>.zero, SIMD3<Float>.one)
            }
        }
    }
}

/// Björn Ottosson's perceptual colour space, from linear sRGB.
struct OKLab: Equatable {
    var l: Float
    var a: Float
    var b: Float

    var vector: SIMD3<Float> { SIMD3(l, a, b) }
    var chroma: Float { (a * a + b * b).squareRoot() }

    init(vector: SIMD3<Float>) {
        (l, a, b) = (vector.x, vector.y, vector.z)
    }

    init(_ rgb: SIMD3<Float>) {
        let lms = SIMD3<Float>(
            0.4122214708 * rgb.x + 0.5363325363 * rgb.y + 0.0514459929 * rgb.z,
            0.2119034982 * rgb.x + 0.6806995451 * rgb.y + 0.1073969566 * rgb.z,
            0.0883024619 * rgb.x + 0.2817188376 * rgb.y + 0.6299787005 * rgb.z
        )
        let root = SIMD3<Float>(cbrt(lms.x), cbrt(lms.y), cbrt(lms.z))
        l = 0.2104542553 * root.x + 0.7936177850 * root.y - 0.0040720468 * root.z
        a = 1.9779984951 * root.x - 2.4285922050 * root.y + 0.4505937099 * root.z
        b = 0.0259040371 * root.x + 0.7827717662 * root.y - 0.8086757660 * root.z
    }

    var linearRGB: SIMD3<Float> {
        let root = SIMD3<Float>(
            l + 0.3963377774 * a + 0.2158037573 * b,
            l - 0.1055613458 * a - 0.0638541728 * b,
            l - 0.0894841775 * a - 1.2914855480 * b
        )
        let lms = root * root * root
        let rgb = SIMD3<Float>(
            4.0767416621 * lms.x - 3.3077115913 * lms.y + 0.2309699292 * lms.z,
            -1.2684380046 * lms.x + 2.6097574011 * lms.y - 0.3413193965 * lms.z,
            -0.0041960863 * lms.x - 0.7034186147 * lms.y + 1.7076147010 * lms.z
        )
        return simd_clamp(rgb, SIMD3<Float>.zero, SIMD3<Float>.one)
    }

    func distance(to other: OKLab) -> Float {
        simd_distance(vector, other.vector)
    }
}
