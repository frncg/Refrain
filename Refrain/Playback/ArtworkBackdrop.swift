import CoreGraphics
import simd

extension Artwork {
    /// The artwork shrunk to `side`×`side` and blurred, for the background shader to sample: smooth
    /// filtering over so few pixels reads as a heavy blur, without blurring the full-screen result.
    static let backdropSide = 32

    static func backdrop(_ image: CGImage) -> CGImage? {
        let side = backdropSide
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4, space: space,
                  bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.interpolationQuality = .high
        context.draw(image, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let data = context.data else { return nil }

        let bytes = data.assumingMemoryBound(to: UInt8.self)
        var pixels = (0..<side * side * 4).map { Float(bytes[$0]) }
        // Four passes of a 5×5 box blur, about a Gaussian; edges clamp, so the borders don't darken.
        for _ in 0..<4 {
            pixels = boxBlur(pixels, side: side, horizontal: true)
            pixels = boxBlur(pixels, side: side, horizontal: false)
        }
        for index in pixels.indices {
            bytes[index] = UInt8(min(max(pixels[index].rounded(), 0), 255))
        }
        return context.makeImage()
    }

    /// The reference is picked from this share of the artwork's pixels, closest to an accent first.
    /// The swirl shows the middle of the artwork more and the shader's soft band adds a fringe, so
    /// this was tuned on screen together with the shader's accent strength.
    static let accentShare = 0.12

    /// A 2×1 image: first the `backdrop` pixel that's closer to an accent colour than all but
    /// `accentShare` of them. The shader turns whatever is closer into accent colour; measuring
    /// against a pixel it samples itself keeps the threshold in the shader's own colour space.
    /// (Distance from the dominant colour picked large dark areas instead of the artwork's accents.)
    /// Second, the pixel of median brightness, which the shader shades around.
    static func accentReference(_ backdrop: CGImage, accents: [SIMD3<Float>]) -> CGImage? {
        guard !accents.isEmpty else { return nil }
        let side = backdrop.width
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(
                  data: nil, width: side, height: backdrop.height, bitsPerComponent: 8, bytesPerRow: side * 4,
                  space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
              )
        else { return nil }
        context.draw(backdrop, in: CGRect(x: 0, y: 0, width: side, height: backdrop.height))
        guard let data = context.data else { return nil }
        let bytes = data.assumingMemoryBound(to: UInt8.self)
        let count = side * backdrop.height

        // The backdrop is sRGB; the accent colours are linear.
        func encode(_ value: Float) -> Float {
            value <= 0.0031308 ? value * 12.92 : 1.055 * pow(value, 1 / 2.4) - 0.055
        }
        let targets = accents.map { SIMD3(encode($0.x), encode($0.y), encode($0.z)) }
        let pixels = (0..<count).map { index in
            SIMD3(Float(bytes[index * 4]), Float(bytes[index * 4 + 1]), Float(bytes[index * 4 + 2])) / 255
        }
        let distances = pixels.map { pixel in targets.map { simd_distance(pixel, $0) }.min()! }
        let ranked = pixels.indices.sorted { distances[$0] < distances[$1] }
        let pick = ranked[min(Int(Double(count) * accentShare), count - 1)]

        // The second pixel is the one of median brightness, which the shader shades around.
        let luma = { (pixel: SIMD3<Float>) in simd_dot(pixel, SIMD3(0.2126, 0.7152, 0.0722)) }
        let median = pixels.sorted { luma($0) < luma($1) }[count / 2]

        guard let reference = CGContext(
            data: nil, width: 2, height: 1, bitsPerComponent: 8, bytesPerRow: 8, space: space,
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        for (x, pixel) in [pixels[pick], median].enumerated() {
            reference.setFillColor(CGColor(srgbRed: CGFloat(pixel.x), green: CGFloat(pixel.y), blue: CGFloat(pixel.z), alpha: 1))
            reference.fill(CGRect(x: x, y: 0, width: 1, height: 1))
        }
        return reference.makeImage()
    }

    private static func boxBlur(_ pixels: [Float], side: Int, horizontal: Bool) -> [Float] {
        let radius = 2
        var result = pixels
        for row in 0..<side {
            for column in 0..<side {
                for channel in 0..<4 {
                    var sum: Float = 0
                    for offset in -radius...radius {
                        let x = horizontal ? min(max(column + offset, 0), side - 1) : column
                        let y = horizontal ? row : min(max(row + offset, 0), side - 1)
                        sum += pixels[(y * side + x) * 4 + channel]
                    }
                    result[(row * side + column) * 4 + channel] = sum / Float(radius * 2 + 1)
                }
            }
        }
        return result
    }
}
