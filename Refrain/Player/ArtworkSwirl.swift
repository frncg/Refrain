import SwiftUI

/// The background behind the player: the artwork swirled after Apple Music and recoloured as one
/// layer, mostly its dominant colour with soft accents (`ArtworkSwirl.metal`). Redrawn at 30fps; Apple's web player uses 15.
struct ArtworkSwirl: View {
    /// The artwork's tiny blurred copy (`Artwork.backdrop`).
    let backdrop: CGImage
    /// `Artwork.accentReference`.
    let accentReference: CGImage
    let palette: Artwork.Palette
    /// The beat (`SystemAudioLevels.pulse`), read on each frame rather than observed.
    var pulse: () -> Double = { 0 }
    /// How far through the song, 0–1: the swirl shifts over the song.
    var progress: Double = 0
    /// Saturation on top of the shader's own, which the scrim raises.
    var saturation: Double = 1

    static let speed: Float = 0.5

    var body: some View {
        ShaderCanvas { size, time in
            // Half speed: the spins, the twist's wander and the drift.
            let time = time * Self.speed
            return ShaderLibrary.artworkSwirl(
                .float2(size),
                .float(time),
                .float(Float(pulse())),
                .float(time / 8),
                .float(Float(saturation)),
                .image(Image(decorative: backdrop, scale: 1)),
                .image(Image(decorative: accentReference, scale: 1)),
                .color(palette.dominantColor),
                .colorArray(palette.accentColors)
            )
        }
    }
}

#if DEBUG
#Preview("Swirl", traits: .fixedLayout(width: 900, height: 560)) {
    let music = MusicController.preview()
    if let backdrop = music.artworkBackdrop, let reference = music.artworkAccentReference,
       let palette = music.artworkPalette {
        ArtworkSwirl(backdrop: backdrop, accentReference: reference, palette: palette)
    }
}
#endif
