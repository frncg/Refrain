import SwiftUI

/// The player's background, chosen in the menu bar player's menu and saved under `key`.
enum BackgroundStyle: String, CaseIterable, Identifiable {
    /// Gradient based off of Apple Music.
    case gradientMesh
    /// The PS3 XMB wave (`Waves.metal`).
    case waves
    /// Floating dots after iOS 7 (`FloatingDots.metal`).
    case dots
    /// Streams of light after Mac OS X's Flurry screensaver (`Flurry.metal`).
    case flurry

    static let key = "backgroundStyle"

    var id: Self { self }

    var title: String {
        switch self {
        case .gradientMesh: "Gradient Mesh"
        case .waves: "Waves"
        case .dots: "Floating Dots"
        case .flurry: "Flurry"
        }
    }
}

/// The waves, floating dots and flurry backgrounds, in the artwork's dominant colour. Redrawn at
/// 30fps, like `ArtworkSwirl`.
struct PatternBackground: View {
    let style: BackgroundStyle
    let palette: Artwork.Palette
    /// The beat (`SystemAudioLevels.pulse`), read on each frame rather than observed.
    var pulse: () -> Double = { 0 }
    /// How far through the song, 0–1, read on each frame.

    var body: some View {
        ShaderCanvas(pixelBudget: pixelBudget, inputs: ShaderInputs(function: function, dominant: palette.dominantColor, meshes: meshes) { [pulse] time in
            ShaderFrame(time: time, pulse: Float(pulse()))
        })
    }

    private var function: String {
        switch style {
        case .waves, .gradientMesh: "xmbBackgroundFragment"
        case .dots: "floatingDotsFragment"
        case .flurry: "flurryFragment"
        }
    }

    /// The XMB wave is a sheet, a 100×100 grid of two triangles per cell, with glowing edges and
    /// sparkles added over it (`Waves.metal`).
    private var meshes: [ShaderMesh] {
        guard style == .waves else { return [] }
        return [
            ShaderMesh(vertex: "xmbWaveVertex", fragment: "xmbWaveFragment", vertexCount: 99 * 99 * 6),
            ShaderMesh(vertex: "xmbGlowVertex", fragment: "xmbGlowFragment", vertexCount: 3 * 200 * 6, blend: .additive),
            ShaderMesh(vertex: "xmbSparkleVertex", fragment: "xmbSparkleFragment", vertexCount: 2000, primitive: .point, blend: .additive),
        ]
    }

    /// The waves have fine lines and are cheap to draw, so they render at full resolution rather
    /// than scaled up like the other patterns.
    private var pixelBudget: CGFloat {
        style == .waves ? .infinity : ShaderCanvas.defaultPixelBudget
    }
}

#if DEBUG
#Preview("Waves", traits: .fixedLayout(width: 900, height: 560)) {
    let music = MusicController.preview()
    if let palette = music.artworkPalette {
        PatternBackground(style: .waves, palette: palette)
    }
}

#Preview("Floating dots", traits: .fixedLayout(width: 900, height: 560)) {
    let music = MusicController.preview()
    if let palette = music.artworkPalette {
        PatternBackground(style: .dots, palette: palette)
    }
}

#Preview("Flurry", traits: .fixedLayout(width: 900, height: 560)) {
    let music = MusicController.preview()
    if let palette = music.artworkPalette {
        PatternBackground(style: .flurry, palette: palette)
    }
}
#endif
