import SwiftUI

/// The player's background, chosen in the menu bar player's menu and saved under `key`.
enum BackgroundStyle: String, CaseIterable, Identifiable {
    /// Gradient based off of Apple Music.
    case gradientMesh
    /// Waves after the PSP and PS3 menus (`Waves.metal`).
    case waves
    /// Floating dots after iOS 7 (`FloatingDots.metal`).
    case dots

    static let key = "backgroundStyle"

    var id: Self { self }

    var title: String {
        switch self {
        case .gradientMesh: "Gradient Mesh"
        case .waves: "Waves"
        case .dots: "Floating Dots"
        }
    }
}

/// The waves and floating dots backgrounds, in the artwork's dominant colour. Redrawn at 30fps, like
/// `ArtworkSwirl`.
struct PatternBackground: View {
    let style: BackgroundStyle
    let palette: Artwork.Palette
    /// The beat (`SystemAudioLevels.pulse`), read on each frame rather than observed.
    var pulse: () -> Double = { 0 }
    var progress: Double = 0

    var body: some View {
        ShaderCanvas { size, time in
            switch style {
            case .waves, .gradientMesh:
                ShaderLibrary.waves(
                    .float2(size), .float(time), .float(Float(pulse())), .float(Float(progress)),
                    .color(palette.dominantColor)
                )
            case .dots:
                ShaderLibrary.floatingDots(
                    .float2(size), .float(time), .float(Float(pulse())),
                    .color(palette.dominantColor)
                )
            }
        }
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
#endif
