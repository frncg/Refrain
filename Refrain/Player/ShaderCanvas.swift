import SwiftUI

/// Fills the view with a Metal `colorEffect` shader redrawn at 30fps, for the backgrounds. On big
/// views it renders at a lower resolution, within `pixelBudget`, and scales the result up: the
/// backgrounds are soft, and a full-screen player window is about 7 million pixels a frame.
struct ShaderCanvas: View {
    /// The shader for a frame, given the size it renders at and the seconds since the view
    /// appeared (so the shader's float time stays precise).
    let shader: (_ size: CGSize, _ time: Float) -> Shader

    @State private var start = Date.now
    @Environment(\.displayScale) private var displayScale

    static let pixelBudget: CGFloat = 2_000_000

    var body: some View {
        GeometryReader { geometry in
            let scale = Self.renderScale(for: geometry.size, displayScale: displayScale)
            let size = CGSize(width: geometry.size.width * scale, height: geometry.size.height * scale)
            TimelineView(.animation(minimumInterval: 1.0 / 30)) { context in
                Rectangle()
                    .colorEffect(shader(size, Float(context.date.timeIntervalSince(start))))
                    .frame(width: size.width, height: size.height)
                    // Rasterized at the small size, then scaled up as an image.
                    .drawingGroup()
                    .scaleEffect(1 / scale, anchor: .topLeading)
            }
            .frame(width: geometry.size.width, height: geometry.size.height, alignment: .topLeading)
        }
    }

    static func renderScale(for size: CGSize, displayScale: CGFloat) -> CGFloat {
        let pixels = size.width * size.height * displayScale * displayScale
        return pixels > pixelBudget ? (pixelBudget / pixels).squareRoot() : 1
    }
}
