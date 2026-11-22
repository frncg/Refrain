import SwiftUI

/// Tags each word's text, so the renderer can find its glyphs.
struct LyricWordIndex: TextAttribute {
    let index: Int
}

/// How a word-timed line is sung, worked out once per line. Timings and constants follow
/// am-lyrics (github.com/binimum/am-lyrics), which measured them from Apple Music's player.
struct KaraokePlan: Equatable {
    /// The syllables between two spaces, which fill and move as one word.
    struct Word: Equatable {
        enum Motion: Equatable {
            /// The whole word rises as it's sung.
            case word
            /// A held word: its letters rise one after another, swell, spread and glow.
            case emphasis
            /// Chinese or Japanese: each character rises on its own, quickly staggered.
            case characterRise
        }

        /// Indices into the line's `LyricWord`s.
        let syllables: Range<Int>
        /// Each syllable's timing, ends clamped to the next word's start.
        let segments: [ClosedRange<TimeInterval>]
        let start: TimeInterval
        let end: TimeInterval
        /// When the fill starts entering: before `start` when the previous word hands off to it.
        let wipeStart: TimeInterval
        let letters: Int
        let isCJK: Bool
        let motion: Motion

        var duration: TimeInterval { max(end - start, 0.001) }
    }

    let words: [Word]

    /// A word whose previous word ends at most this long before it starts gets an early fill.
    static let handoffGap: TimeInterval = 0.18
    /// The early fill starts no earlier than this before the previous word ends.
    static let handoffLead: TimeInterval = 0.1

    init(_ syllables: [LyricWord]) {
        var groups: [Range<Int>] = []
        var first = 0
        for index in syllables.indices.dropFirst() where syllables[index - 1].text.last?.isWhitespace ?? true {
            groups.append(first..<index)
            first = index
        }
        if !syllables.isEmpty { groups.append(first..<syllables.count) }

        let starts = groups.map { group in group.map { syllables[$0].start }.min()! }
        var words: [Word] = []
        for (index, group) in groups.enumerated() {
            let start = starts[index]
            var end = group.map { syllables[$0].end }.max()!
            // Some sources overlap adjacent words; the earlier one finishes as the next starts.
            if index + 1 < starts.count, starts[index + 1] > start {
                end = min(end, starts[index + 1])
            }
            end = max(end, start)
            let segments = group.map { syllables[$0].start...max(syllables[$0].start, min(syllables[$0].end, end)) }
            let text = group.map { syllables[$0].text }.joined()
            let letters = text.filter { !$0.isWhitespace }.count
            let isCJK = text.unicodeScalars.contains(where: Self.isCJK)

            var wipeStart = start
            if let previous = words.last, previous.start < start {
                let previousEnd = min(previous.end, start)
                if previousEnd > previous.start, start - previousEnd <= Self.handoffGap {
                    wipeStart = max(start - Self.preWipe(letters: letters), previousEnd - Self.handoffLead)
                }
            }

            let duration = end - start
            let motion: Word.Motion = if isCJK {
                letters > 1 ? .characterRise : .word
            } else if text.unicodeScalars.contains(where: Self.isRTL) {
                .word
            } else {
                duration >= 1 && letters <= 7 && letters > 0 ? .emphasis : .word
            }
            words.append(Word(
                syllables: group, segments: segments, start: start, end: end,
                wipeStart: wipeStart, letters: letters, isCJK: isCJK, motion: motion
            ))
        }
        self.words = words
    }

    /// Playback time for the line's words. If the line would still be singing when the next one takes
    /// over, its end runs faster so its last word finishes then: words stay on time until twice the
    /// overrun before the handover, then play at 1.5× (faster if the line is too short for that).
    func wordTime(_ time: TimeInterval, until: TimeInterval?) -> TimeInterval {
        guard let until, let first = words.first?.wipeStart, let end = words.map(\.end).max(),
              end > until, until > first
        else { return time }
        let overrun = end - until
        let from = max(first, until - 2 * overrun)
        guard time > from else { return time }
        if time >= until { return time + overrun }
        return from + (time - from) * (end - from) / (until - from)
    }

    /// How early a handed-off word starts filling: longer for longer words.
    static func preWipe(letters: Int) -> TimeInterval {
        min(max(0.064 + 0.009 * Double(letters), 0.08), 0.24)
    }

    /// Chinese and Japanese, which have no spaces between words. Hangul isn't included.
    private static func isCJK(_ scalar: Unicode.Scalar) -> Bool {
        (0x3400...0x4DBF).contains(scalar.value) || (0x4E00...0x9FFF).contains(scalar.value)
            || (0x3040...0x30FF).contains(scalar.value)
    }

    private static func isRTL(_ scalar: Unicode.Scalar) -> Bool {
        (0x0590...0x08FF).contains(scalar.value)
    }
}

/// Draws a word-timed lyric line as it's sung. Each word fills with the line's colour from left to
/// right behind a soft edge, starting a moment early when the previous word hands off to it, and
/// rises a few points, settling as the word ends. Held words instead rise letter by letter, swelling, spreading
/// and glowing as each letter is reached, then settle.
struct KaraokeTextRenderer: TextRenderer {
    var plan: KaraokePlan
    var time: TimeInterval
    var fontSize: CGFloat
    var glowColor: Color
    /// 1 while the line is active, 0 otherwise, eased between by the caller in step with the line's
    /// colour. Everything blends by it, so the line settles smoothly into and out of its sung state.
    var activation: Double

    static let unsungOpacity = 0.55
    /// How far unsung words sit below their place, in ems.
    static let lift = 3.0 / 34
    /// The fill's soft edge, in ems: wider for longer words, narrower for Chinese and Japanese.
    static let feather = 0.75
    static let longWordFeather = 0.45
    static let cjkFeather = 0.3
    /// At full emphasis: how much a letter grows, rises further (in ems) and spreads (ems per letter).
    static let emphasisScale = 0.1
    static let emphasisLift = 2.25 / 34
    static let emphasisSpread = 0.05
    static let glowOpacity = 0.45
    /// How far drawing can reach past the text's frame, in ems: the glow's blur, plus a swelled,
    /// spread and lifted letter. The renderer clips to its frame without `displayPadding`.
    static let overflow: CGFloat = 0.5

    var displayPadding: EdgeInsets {
        let padding = fontSize * Self.overflow
        return EdgeInsets(top: padding, leading: padding, bottom: padding, trailing: padding)
    }
    /// How long a word or syllable takes to rise, whatever its length: tied to each word's duration,
    /// short words popped up one after another, like stairs.
    static let wordRise: TimeInterval = 0.8
    /// A character's rise takes as long as its word, but at least this long.
    static let minimumRise: TimeInterval = 0.3

    private struct Glyph {
        let slice: Text.Layout.RunSlice
        let rect: CGRect
        /// Where the glyph sits on the baseline, the point text rendering snaps to the pixel grid.
        let origin: CGPoint
    }

    func draw(layout: Text.Layout, in context: inout GraphicsContext) {
        guard activation > 0.001 else {
            for line in layout { context.draw(line) }
            return
        }
        var syllableGlyphs: [Int: [Glyph]] = [:]
        for line in layout {
            for run in line {
                guard let index = run[LyricWordIndex.self]?.index else {
                    context.draw(run)
                    continue
                }
                for slice in run {
                    syllableGlyphs[index, default: []].append(Glyph(slice: slice, rect: slice.typographicBounds.rect, origin: slice.typographicBounds.origin))
                }
            }
        }
        for word in plan.words {
            let glyphs = word.syllables.map { syllableGlyphs[$0] ?? [] }
            draw(word, glyphs: glyphs, in: context)
        }
    }

    private func draw(_ word: KaraokePlan.Word, glyphs syllables: [[Glyph]], in context: GraphicsContext) {
        let glyphs = syllables.flatMap { $0 }
        guard !glyphs.isEmpty else { return }
        let widths = syllables.map { $0.reduce(0) { $0 + $1.rect.width } }
        let feather = fontSize * (word.isCJK
            ? Self.cjkFeather
            : Self.feather + min(max(Double(word.letters - 6) / 10, 0), 1) * Self.longWordFeather)
        let edge = fillEdge(of: word, widths: widths, feather: feather)
        let count = glyphs.count
        let pixel = 1 / max(context.environment.displayScale, 1)

        if word.motion == .word, Self.isContiguous(glyphs) {
            // The glyphs move as one, so they share one pixel snap and one fill mask.
            let motion = motion(of: word, glyph: 0, count: count, pixel: pixel)
            let lift = motion.y * activation
            Self.draw(displacedBy: CGSize(width: 0, height: lift), in: context) { shifted in
                var wordContext = shifted
                wordContext.translateBy(x: 0, y: lift)
                fill(glyphs, litUntil: glyphs[0].rect.minX + edge, feather: feather, in: wordContext)
            }
            return
        }

        var advance: CGFloat = 0
        for (index, glyph) in glyphs.enumerated() {
            var motion = motion(of: word, glyph: index, count: count, pixel: pixel)
            motion.x *= activation
            motion.y *= activation
            motion.scale = 1 + (motion.scale - 1) * activation

            let litUntil = glyph.rect.minX + edge - advance
            let center = CGPoint(x: glyph.rect.midX, y: glyph.rect.midY)
            // How far the glyph's origin moves: the lift and spread, plus the shift from scaling
            // it about its centre.
            let displacement = CGSize(
                width: motion.x + (motion.scale - 1) * (glyph.origin.x - center.x),
                height: motion.y + (motion.scale - 1) * (glyph.origin.y - center.y)
            )
            Self.draw(displacedBy: displacement, in: context) { shifted in
                var glyphContext = shifted
                glyphContext.translateBy(x: center.x + motion.x, y: center.y + motion.y)
                glyphContext.scaleBy(x: motion.scale, y: motion.scale)
                glyphContext.translateBy(x: -center.x, y: -center.y)

                if motion.glow > 0.001 {
                    var glow = glyphContext
                    glow.opacity *= motion.glow * activation
                    glow.addFilter(.shadow(color: glowColor, radius: fontSize * 0.15, options: .shadowOnly))
                    glow.draw(glyph.slice)
                }
                fill([glyph], litUntil: litUntil, feather: feather, in: glyphContext)
            }
            advance += glyph.rect.width
        }
    }

    /// Glyphs side by side on one line, as a word's are unless it wraps.
    private static func isContiguous(_ glyphs: [Glyph]) -> Bool {
        zip(glyphs, glyphs.dropFirst()).allSatisfy { previous, next in
            abs(next.rect.minX - previous.rect.maxX) < 0.5 && abs(next.origin.y - previous.origin.y) < 0.5
        }
    }

    /// Draws a glyph whose `draw` moves its origin by `displacement`, at sub-pixel precision. Text
    /// lands its origin on whole device pixels, horizontally and vertically, with any transform,
    /// filter or layer, so lifts and spreads moved in visible steps and swelling letters shimmered.
    /// This snaps the displacement to the pixel corners around it and draws at each, blended
    /// additively by how close it is (bilinearly), which is what resampling a moved image would give.
    /// Lighter copies are left out: a settling spring stays a fraction of a pixel short for a while,
    /// and the extra copy needs an offscreen layer.
    private static let minimumCopyWeight: CGFloat = 0.05

    private static func draw(displacedBy displacement: CGSize, in context: GraphicsContext, _ draw: (GraphicsContext) -> Void) {
        let scale = max(context.environment.displayScale, 1)
        let x = displacement.width * scale, y = displacement.height * scale
        let fx = x - x.rounded(.down), fy = y - y.rounded(.down)
        // Each copy is moved so the glyph's origin lands on a whole pixel.
        let copies: [(dx: CGFloat, dy: CGFloat, weight: CGFloat)] = [
            (-fx, -fy, (1 - fx) * (1 - fy)),
            (1 - fx, -fy, fx * (1 - fy)),
            (-fx, 1 - fy, (1 - fx) * fy),
            (1 - fx, 1 - fy, fx * fy),
        ].filter { $0.weight > minimumCopyWeight }
        let total = copies.reduce(0) { $0 + $1.weight }

        if copies.count == 1, let copy = copies.first {
            var shifted = context
            shifted.translateBy(x: copy.dx / scale, y: copy.dy / scale)
            draw(shifted)
            return
        }
        context.drawLayer { layer in
            layer.blendMode = .plusLighter
            for copy in copies {
                var shifted = layer
                shifted.translateBy(x: copy.dx / scale, y: copy.dy / scale)
                shifted.opacity = copy.weight / total
                draw(shifted)
            }
        }
    }

    /// Where the lit side of the fill's soft edge is, measured along the word's glyphs laid end to end.
    /// It moves through each syllable over its own time and holds between syllables.
    private func fillEdge(of word: KaraokePlan.Word, widths: [CGFloat], feather: CGFloat) -> CGFloat {
        if time >= word.end { return .infinity }
        if time < word.wipeStart { return -.infinity }
        let total = widths.reduce(0, +)

        var progress: CGFloat = 0
        for (segment, width) in zip(word.segments, widths) {
            if time >= segment.upperBound {
                progress += width
            } else if time > segment.lowerBound {
                let length = segment.upperBound - segment.lowerBound
                progress += width * CGFloat(length > 0 ? (time - segment.lowerBound) / length : 1)
                break
            } else {
                break
            }
        }

        if word.wipeStart < word.start {
            // Handed off: the feather enters before the word starts.
            if time < word.start {
                return -feather + feather * CGFloat((time - word.wipeStart) / (word.start - word.wipeStart))
            }
            return progress
        }
        // The feather enters over the word itself.
        return total > 0 ? -feather + progress / total * (total + feather) : .infinity
    }

    private struct Motion {
        var x: CGFloat = 0
        var y: CGFloat = 0
        var scale: CGFloat = 1
        var glow: Double = 0
    }

    /// `pixel` is a device pixel in points: unsung words sit a whole number of them low, so they
    /// need only one copy in `draw(displacedBy:)`.
    private func motion(of word: KaraokePlan.Word, glyph index: Int, count: Int, pixel: CGFloat) -> Motion {
        let lift = (fontSize * Self.lift / pixel).rounded() * pixel
        let duration = word.duration
        let riseResponse = max(duration, Self.minimumRise)
        switch word.motion {
        case .word:
            return Motion(y: lift * (1 - Self.spring(time - word.start, response: Self.wordRise)))

        case .characterRise:
            let stagger = min(duration / Double(count) * 0.4, 0.05, 0.2 / Double(count))
            let elapsed = time - word.start - Double(index + 1) * stagger
            return Motion(y: lift * (1 - Self.spring(elapsed, response: max(riseResponse - Double(count) * stagger, Self.minimumRise))))

        case .emphasis:
            let stagger = min(duration / Double(count) * 0.35, 0.35)
            let elapsed = time - word.start - Double(index + 1) * stagger
            let response = min(3, duration)
            let hold = 2 * duration / Double(count)
            let emphasis = min(max(duration - 1, 0), 1)
            let rise = Self.spring(elapsed, response: response)
            let envelope = rise * (1 - Self.spring(elapsed - hold, response: response))
            let center = Double(index) - Double(count - 1) / 2

            let span = max(hold + 2 * response, 0.001)
            let glowMax = Self.glowOpacity * min(max((duration - 1) / 0.5, 0), 1)
            return Motion(
                x: fontSize * center * Self.emphasisSpread * emphasis * envelope,
                y: lift * (1 - rise) - fontSize * Self.emphasisLift * emphasis * envelope,
                scale: 1 + Self.emphasisScale * emphasis * envelope,
                glow: glowMax * Self.glowCurve(elapsed / span)
            )
        }
    }

    /// Lit left of `litUntil`, dim right of `litUntil + feather`, blended between. The two parts are
    /// masked by complementary gradients, so each glyph is drawn once over, never twice where they meet.
    /// Dimming fades with `activation`.
    private func fill(_ glyphs: [Glyph], litUntil: CGFloat, feather: CGFloat, in context: GraphicsContext) {
        let dimFrom = litUntil + feather
        let dimOpacity = 1 - activation * (1 - Self.unsungOpacity)

        var dim = context
        dim.opacity *= dimOpacity
        var edge: [Glyph] = []
        for glyph in glyphs {
            if litUntil >= glyph.rect.maxX - 0.01 || dimOpacity > 0.999 {
                context.draw(glyph.slice)
            } else if dimFrom <= glyph.rect.minX + 0.01 {
                dim.draw(glyph.slice)
            } else {
                edge.append(glyph)
            }
        }
        guard let first = edge.first else { return }

        let bounds = edge.dropFirst().reduce(first.rect) { $0.union($1.rect) }
        // Generous, since ink can overhang the typographic bounds.
        let area = Path(bounds.insetBy(dx: -bounds.height, dy: -bounds.height))
        let start = CGPoint(x: litUntil, y: bounds.midY)
        let end = CGPoint(x: dimFrom, y: bounds.midY)
        context.drawLayer { layer in
            for glyph in edge { layer.draw(glyph.slice) }
            layer.blendMode = .destinationIn
            layer.fill(area, with: .linearGradient(Gradient(colors: [.black, .clear]), startPoint: start, endPoint: end))
        }
        dim.drawLayer { layer in
            for glyph in edge { layer.draw(glyph.slice) }
            layer.blendMode = .destinationIn
            layer.fill(area, with: .linearGradient(Gradient(colors: [.clear, .black]), startPoint: start, endPoint: end))
        }
    }

    /// A critically damped spring from 0 to 1, about 99% there after `response` seconds, with no overshoot.
    static func spring(_ elapsed: TimeInterval, response: TimeInterval) -> Double {
        guard elapsed > 0 else { return 0 }
        let x = 2 * Double.pi * elapsed / max(response, 0.001)
        return 1 - (1 + x) * exp(-x)
    }

    /// The glow's opacity over a letter's motion, as a share of its peak: in fast, then fading.
    static func glowCurve(_ progress: Double) -> Double {
        let keys: [(Double, Double)] = [(0, 0), (0.15, 0.8), (0.3, 1), (0.6, 0.3), (1, 0)]
        guard progress > 0, progress < 1 else { return 0 }
        for (a, b) in zip(keys, keys.dropFirst()) where progress <= b.0 {
            return a.1 + (b.1 - a.1) * (progress - a.0) / (b.0 - a.0)
        }
        return 0
    }
}
