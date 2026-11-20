import simd
import Testing
@testable import Refrain

struct ArtworkPaletteTests {

    private func pixels(_ parts: [(SIMD3<Float>, Int)]) -> [SIMD3<Float>] {
        parts.flatMap { Array(repeating: $0.0, count: $0.1) }
    }

    private func near(_ a: SIMD3<Float>, _ b: SIMD3<Float>) -> Bool {
        OKLab(a).distance(to: OKLab(b)) < 0.03
    }

    @Test func mainColoursArePrimaryAndAVividMinorityIsTheAccent() {
        let blue = SIMD3<Float>(0.02, 0.05, 0.5)
        let navy = SIMD3<Float>(0.005, 0.01, 0.06)
        let orange = SIMD3<Float>(1, 0.3, 0.02)
        let palette = Artwork.Palette(pixels: pixels([(blue, 700), (navy, 250), (orange, 74)]))

        #expect(palette.primary.contains { near($0, blue) })
        #expect(palette.primary.contains { near($0, navy) })
        #expect(!palette.primary.contains { near($0, orange) })
        #expect(palette.accent.contains { near($0, orange) })
    }

    @Test func strayPixelsAreNotAccents() {
        let grey = SIMD3<Float>(0.2, 0.2, 0.2)
        let red = SIMD3<Float>(1, 0, 0)
        let palette = Artwork.Palette(pixels: pixels([(grey, 1020), (red, 4)]))
        #expect(!palette.accent.contains { near($0, red) })
    }

    @Test func greyscaleArtworkStillGetsAnAccent() {
        let palette = Artwork.Palette(pixels: pixels([(SIMD3(0.1, 0.1, 0.1), 600), (SIMD3(0.12, 0.12, 0.12), 424)]))
        #expect(palette.primary.count >= 1)
        #expect(palette.accent.count >= 1)
    }

    @Test func okLabRoundTrips() {
        let colour = SIMD3<Float>(0.3, 0.6, 0.1)
        #expect(simd_distance(OKLab(colour).linearRGB, colour) < 0.001)
    }
}

struct ArtworkPaletteDominantTests {

    @Test func dominantSkipsNearBlackForTheMainColour() {
        let black = SIMD3<Float>(0.01, 0.01, 0.01)
        let violet = SIMD3<Float>(0.35, 0.1, 0.95)
        let palette = Artwork.Palette(pixels: Array(repeating: black, count: 600) + Array(repeating: violet, count: 424))
        #expect(OKLab(palette.dominant).distance(to: OKLab(violet)) < 0.03)
    }

    @Test func greyArtworkKeepsItsMainColour() {
        let grey = SIMD3<Float>(0.2, 0.2, 0.2)
        let palette = Artwork.Palette(pixels: Array(repeating: grey, count: 1024))
        #expect(OKLab(palette.dominant).distance(to: OKLab(grey)) < 0.03)
    }
}

struct ArtworkPaletteBackdropTests {

    @Test func dominantIsTheBackdropEvenWhenTheSubjectCoversMore() {
        // A steel-blue backdrop around a skin-toned subject that covers most of the artwork.
        let blue = SIMD3<Float>(0.32, 0.4, 0.5)
        let skin = SIMD3<Float>(0.3, 0.18, 0.13)
        let pixels = (0..<1024).map { index -> SIMD3<Float> in
            let (row, column) = (index / 32, index % 32)
            return min(row, column, 31 - row, 31 - column) < 5 ? blue : skin
        }
        let palette = Artwork.Palette(pixels: pixels)
        #expect(OKLab(palette.dominant).distance(to: OKLab(blue)) < 0.02)
    }
}

struct ArtworkPaletteFrameTests {

    @Test func looksInsideAFrame() {
        // A cream frame one pixel deep around a red backdrop.
        let cream = SIMD3<Float>(0.85, 0.78, 0.62)
        let red = SIMD3<Float>(0.5, 0.03, 0.05)
        let skin = SIMD3<Float>(0.3, 0.18, 0.13)
        let pixels = (0..<1024).map { index -> SIMD3<Float> in
            let (row, column) = (index / 32, index % 32)
            let depth = min(row, column, 31 - row, 31 - column)
            return depth < 1 ? cream : depth < 8 ? red : skin
        }
        let palette = Artwork.Palette(pixels: pixels)
        #expect(OKLab(palette.dominant).distance(to: OKLab(red)) < 0.02)
    }

    @Test func aFlatBackdropToTheEdgeIsNotAFrame() {
        let blue = SIMD3<Float>(0.32, 0.4, 0.5)
        let skin = SIMD3<Float>(0.3, 0.18, 0.13)
        let pixels = (0..<1024).map { index -> SIMD3<Float> in
            let (row, column) = (index / 32, index % 32)
            return min(row, column, 31 - row, 31 - column) < 6 ? blue : skin
        }
        #expect(OKLab(Artwork.Palette(pixels: pixels).dominant).distance(to: OKLab(blue)) < 0.02)
    }
}

struct ArtworkPaletteVividTests {

    @Test func mutedColoursGetAMinimumChromaAndGreysStayGrey() {
        let muted = SIMD3<Float>(0.6, 0.5, 0.5)
        #expect(abs(OKLab(Artwork.Palette.vivid(muted)).chroma - Artwork.Palette.minimumChroma) < 0.005)
        let grey = SIMD3<Float>(0.4, 0.4, 0.4)
        #expect(Artwork.Palette.vivid(grey) == grey)
        let vivid = SIMD3<Float>(0.5, 0.03, 0.05)
        #expect(Artwork.Palette.vivid(vivid) == vivid)
    }
}

struct ArtworkPaletteHueHintTests {

    private func hue(_ rgb: SIMD3<Float>) -> Float {
        let lab = OKLab(rgb)
        return atan2(lab.b, lab.a)
    }

    @Test func aMutedBackdropTakesTheHueOfItsColourfulNeighbours() {
        // Faintly peach paper with pink roses printed on it, around a grey middle.
        let paper = SIMD3<Float>(0.8, 0.69, 0.66)
        let rose = SIMD3<Float>(0.6, 0.38, 0.4)
        let grey = SIMD3<Float>(0.3, 0.3, 0.3)
        let pixels = (0..<1024).map { index -> SIMD3<Float> in
            let (row, column) = (index / 32, index % 32)
            guard min(row, column, 31 - row, 31 - column) < 4 else { return grey }
            return (row + column) % 4 == 0 ? rose : paper
        }
        let palette = Artwork.Palette(pixels: pixels)
        let toRose = abs(hue(palette.vividDominant) - hue(rose))
        let toPaper = abs(hue(palette.vividDominant) - hue(paper))
        #expect(toRose < toPaper)
    }
}
