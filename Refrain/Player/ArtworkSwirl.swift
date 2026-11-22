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
    /// Saturation on top of the shader's own, which the scrim raises.
    var saturation: Double = 1

    static let speed: Float = 0.5
    /// Nothing in the swirl is finer than the backdrop's texels, so it renders at a fraction of the
    /// patterns' resolution and is scaled up.
    static let pixelBudget: CGFloat = 250_000

    var body: some View {
        ShaderCanvas(pixelBudget: Self.pixelBudget, inputs: ShaderInputs(
            function: "artworkSwirlFragment",
            dominant: palette.dominantColor,
            accents: palette.accentColors,
            images: [backdrop, accentReference]
        ) { [pulse, saturation] time in
            // Half speed: the spins, the twist's wander and the drift.
            let time = time * Self.speed
            return ShaderFrame(time: time, pulse: Float(pulse()), drift: time / 8, saturation: Float(saturation))
        })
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
