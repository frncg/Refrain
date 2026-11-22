import SwiftUI

struct LyricsStyle: Equatable {
    var lineSize: CGFloat = 42
    var lineSpacing: CGFloat = 24
    /// Lets the first and last lines scroll to the active position.
    var edgePadding: CGFloat = 300
    var plainSize: CGFloat = 22
    var plainPadding: CGFloat = 40
    var messageFont: Font = .title2.bold()

    static let lockScreen = LyricsStyle()

    func scaled(by scale: CGFloat) -> LyricsStyle {
        var style = self
        style.lineSize *= scale
        style.lineSpacing *= scale
        style.edgePadding *= scale
        style.plainSize *= scale
        style.plainPadding *= scale
        return style
    }
    static let vertical = LyricsStyle(lineSize: 30, lineSpacing: 18, edgePadding: 240, plainSize: 20, plainPadding: 24, messageFont: .title3.bold())
    static let menuBar = LyricsStyle(lineSize: 17, lineSpacing: 10, edgePadding: 120, plainSize: 13, plainPadding: 16, messageFont: .headline)
}

extension EnvironmentValues {
    /// Set by the player window while the user drags its edge.
    @Entry var isLiveResizing = false
}

struct LyricsColumn: View {
    let music: MusicController
    var style = LyricsStyle.lockScreen
    /// Where the active line's centre sits, as a share of the column's height; nil puts it near the top.
    var focus: CGFloat? = nil

    @Environment(\.playerTint) private var tint
    @Environment(\.isLiveResizing) private var isLiveResizing
    private let karaoke = Karaoke.shared

    var body: some View {
        ZStack {
            content
                .id(music.lyricsID)
                // Synced lines stagger in on their own.
                .transition(isSynced ? .asymmetric(insertion: .identity, removal: .opacity) : .opacity)
        }
        .highFrameRate()
        // Hidden while the window resizes, as the lines rewrap and scroll; it fades back in once the
        // active line is back in place.
        .animation(isLiveResizing ? nil : .easeOut(duration: 0.6)) { $0.opacity(isLiveResizing ? 0 : 1) }
    }

    private var isSynced: Bool {
        if case .synced = music.lyrics { true } else { false }
    }

    @ViewBuilder
    private var content: some View {
        switch music.lyrics {
        case .synced(let lines):
            // Karaoke audio trails the original.
            let activeIndex = LRCParser.activeIndex(in: lines, at: music.elapsed - karaoke.delay)
            SyncedLyricsView(
                lines: lines,
                activeIndex: activeIndex,
                // While scrubbing, the lyrics scroll with the bar but the highlight waits for the seek.
                scrollIndex: music.scrubTime.map { LRCParser.activeIndex(in: lines, at: $0) } ?? activeIndex,
                style: style,
                focus: focus,
                isPlaying: music.isPlaying,
                time: { [karaoke] date in music.elapsed(at: date) - karaoke.delay },
                onSeek: music.seek
            )
            // Its closures are new on each of the elapsed time's reports (4 a second), so without
            // this every line was rebuilt each time.
            .equatable()
        case .plain(let text):
            ScrollView(showsIndicators: false) {
                VStack(alignment: .leading, spacing: style.plainSize) {
                    Text(text)
                        .font(.system(size: style.plainSize, weight: .bold))
                        .foregroundStyle(tint.opacity(0.8))
                    LyricsAttribution(size: style.plainSize)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, style.plainPadding)
            }
        case .loading:
            ProgressView()
        case .instrumental:
            message("Instrumental")
        case .notFound:
            message("No lyrics found")
        case .failed:
            message("Couldn't load lyrics")
        case .idle:
            // Not EmptyView, which would collapse the column.
            Color.clear
        }
    }

    private func message(_ text: String) -> some View {
        Text(text)
            .font(style.messageFont)
            .foregroundStyle(tint.opacity(0.4))
    }
}

/// Where the lyrics come from, after their last line: smaller than the lyrics, semibold and
/// translucent.
private struct LyricsAttribution: View {
    /// The lyrics' text size.
    let size: CGFloat

    @Environment(\.playerTint) private var tint

    var body: some View {
        Text("Sourced from Lrc.Red or LRCLIB")
            .font(.system(size: max(size * 0.4, 11), weight: .semibold))
            .foregroundStyle(tint.opacity(0.4))
            .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct SyncedLyricsView: View, Equatable {
    let lines: [LyricLine]
    let activeIndex: Int?
    let scrollIndex: Int?
    let style: LyricsStyle
    let focus: CGFloat?
    let isPlaying: Bool
    /// The playback time at a date, for word timings.
    let time: (Date) -> TimeInterval
    var onSeek: (TimeInterval) -> Void

    /// The closures always read the same controller, so they're left out.
    nonisolated static func == (a: Self, b: Self) -> Bool {
        a.lines == b.lines && a.activeIndex == b.activeIndex && a.scrollIndex == b.scrollIndex
            && a.style == b.style && a.focus == b.focus && a.isPlaying == b.isPlaying
    }

    @Environment(\.playerTint) private var tint
    @Environment(\.isLiveResizing) private var isLiveResizing
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var hoveredID: Int?
    /// While the user scrolls the lyrics themselves, nothing is blurred, so every line can be read.
    @State private var isUserScrolling = false
    @State private var revealed = false
    @State private var position = ScrollPosition(idType: Int.self)
    /// How far lines are drawn from their place after an automatic scroll, before they spring back.
    @State private var lag: CGFloat = 0
    @State private var followsDown = true
    @State private var layout = SyncedLyricsLayout()

    private static let activeLineAnchor = UnitPoint(x: 0.5, y: 0.3)
    private static let coordinateSpace = "lyrics"
    private static let revealStep = 0.05
    /// Lines visible above the active one, which start the stagger.
    private static let revealLinesAbove = 3
    private static let revealMaxSteps = 12
    /// How far below their place an active line's unsung words sit, as a share of the text size.
    private static let inactiveScale: CGFloat = 0.85
    /// CSS's `ease`. Timings follow am-lyrics: a line comes into focus quickly (its colour in 0.18s,
    /// its size in 0.5s) and leaves gently over 0.7s.
    private static func ease(_ duration: TimeInterval) -> Animation {
        .timingCurve(0.25, 0.1, 0.25, 1, duration: duration)
    }
    fileprivate static let focusInDuration: TimeInterval = 0.18
    fileprivate static let focusOutDuration: TimeInterval = 1.2
    private static let focusIn = ease(focusInDuration)
    private static let growIn = ease(0.5)
    /// Only the dimming slowed down to 1.2s; the size change kept am-lyrics' 0.7s.
    private static let shrinkOut = ease(0.7)
    private static let focusOut = ease(focusOutDuration)
    /// Blur per line beyond the neighbours of the active line, as a share of the text size.
    private static let blurStep: CGFloat = 0.03
    private static let blurMaxSteps = 4

    /// Lines next to the focused one stay sharp; further ones blur a little more per line.
    private func blurRadius(for id: Int) -> CGFloat {
        guard id != hoveredID, !isUserScrolling else { return 0 }
        let distance = abs(id - (scrollIndex ?? 0))
        return CGFloat(min(max(distance - 1, 0), Self.blurMaxSteps)) * style.lineSize * Self.blurStep
    }

    /// Room around the lines for the blur and the karaoke swell, spread and glow, which the scroll
    /// view would clip. The scroll view is widened by as much, so the lines stay where they were.
    private var bleed: CGFloat {
        max(CGFloat(Self.blurMaxSteps) * Self.blurStep * 3, KaraokeTextRenderer.overflow) * style.lineSize
    }

    /// Staggers from the top of the visible lines; lines further down share the last delay.
    private func revealDelay(for id: Int) -> Double {
        let rank = id - (activeIndex ?? 0) + Self.revealLinesAbove
        return Double(min(max(rank, 0), Self.revealMaxSteps)) * Self.revealStep
    }

    /// Incoming lines settle last: lower lines when scrolling down, higher ones when scrolling up.
    private func lagAnimation(for id: Int) -> Animation {
        guard let frame = layout.lines[id], let height = layout.scroll?.containerSize.height, height > 0 else {
            return Animation(LyricsLagAnimation(along: 0))
        }
        let along = (frame.midY - layout.target) / height
        return Animation(LyricsLagAnimation(along: followsDown ? along : 1 - along))
    }

    private var anchor: UnitPoint {
        layout.focus.map { UnitPoint(x: 0.5, y: $0) } ?? Self.activeLineAnchor
    }

    /// The scroll offset that puts a line at the anchor (its centre at `focus`, when set).
    private func target(for id: Int) -> CGFloat? {
        guard let line = layout.lines[id], let geometry = layout.scroll else { return nil }
        let height = geometry.containerSize.height
        let lowest = -geometry.contentInsets.top
        let highest = max(lowest, geometry.contentSize.height - height + geometry.contentInsets.bottom)
        let offset = layout.focus.map { line.midY - height * $0 }
            ?? line.minY + (line.height - height) * Self.activeLineAnchor.y
        return min(max(offset, lowest), highest)
    }

    private func jump(to id: Int) {
        guard let target = target(for: id) else {
            position.scrollTo(id: id, anchor: anchor)
            return
        }
        position.scrollTo(y: target)
    }

    private func scroll(to id: Int) {
        guard let target = target(for: id), let geometry = layout.scroll else {
            position.scrollTo(id: id, anchor: anchor)
            return
        }
        let height = geometry.containerSize.height
        let delta = target - geometry.contentOffset.y
        guard delta != 0 else { return }
        if reduceMotion || abs(delta) > height {
            withAnimation(.easeInOut(duration: 0.5)) { position.scrollTo(y: target) }
            return
        }
        // Moves the lines back to where they were, unanimated, then lets each spring into place.
        var transaction = Transaction()
        transaction.disablesAnimations = true
        withTransaction(transaction) {
            followsDown = delta > 0
            layout.target = target
            lag += delta
            position.scrollTo(y: target)
        }
        DispatchQueue.main.async { lag = 0 }
    }

    var body: some View {
        ScrollView(showsIndicators: false) {
            VStack(alignment: .leading, spacing: style.lineSpacing) {
                ForEach(lines) { line in
                    let isActive = line.id == activeIndex
                    LyricLineText(
                        line: line,
                        isActive: isActive,
                        // When it becomes active and gives way to the next line, as `LRCParser.activeIndex` decides.
                        activeFrom: line.time - LRCParser.lead,
                        activeUntil: lines.indices.contains(line.id + 1) ? lines[line.id + 1].time - LRCParser.lead : nil,
                        isPlaying: isPlaying,
                        fontSize: style.lineSize,
                        time: time
                    )
                        .font(.system(size: style.lineSize, weight: .bold))
                        .foregroundStyle(tint)
                        // Dimmed with `opacity`, not the colour: word-timed lines have
                        // `.contentTransition(.identity)`, which made a colour change instant.
                        .opacity(isActive || line.id == hoveredID ? 1 : 0.3)
                        // Brightness, then size. `LyricLineText` eases its karaoke dimming over the same times.
                        .animation(isActive ? Self.focusIn : Self.focusOut, value: isActive)
                        .scaleEffect(isActive ? 1 : Self.inactiveScale, anchor: .leading)
                        .animation(isActive ? Self.growIn : Self.shrinkOut, value: isActive)
                        // Clears quickly when the user starts scrolling; settles back slowly.
                        .animation(isUserScrolling ? .easeOut(duration: 0.25) : Self.focusOut) {
                            $0.blur(radius: blurRadius(for: line.id))
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .contentShape(Rectangle())
                        .onTapGesture { onSeek(line.time) }
                        .onHover { hovering in
                            if hovering {
                                hoveredID = line.id
                            } else if hoveredID == line.id {
                                hoveredID = nil
                            }
                        }
                        .opacity(revealed ? 1 : 0)
                        .offset(y: revealed ? 0 : style.lineSpacing)
                        .animation(.smooth(duration: 0.5).delay(revealDelay(for: line.id)), value: revealed)
                        .offset(y: lag)
                        .animation(lagAnimation(for: line.id), value: lag)
                        .onGeometryChange(for: CGRect.self) { proxy in
                            proxy.frame(in: .named(Self.coordinateSpace))
                        } action: { frame in
                            layout.lines[line.id] = frame
                        }
                        .id(line.id)
                }
                LyricsAttribution(size: style.lineSize)
                    .opacity(revealed ? 1 : 0)
                    .offset(y: lag)
                    .animation(lagAnimation(for: lines.count), value: lag)
            }
            .animation(.interpolatingSpring(.smooth), value: activeIndex)
            .animation(.easeOut(duration: 0.15), value: hoveredID)
            .padding(.vertical, style.edgePadding)
            .padding(.horizontal, bleed)
            .coordinateSpace(.named(Self.coordinateSpace))
        }
        .scrollPosition($position)
        .onScrollGeometryChange(for: ScrollGeometry.self) { $0 } action: { _, geometry in
            layout.scroll = geometry
        }
        // Not `.animating`, which is the automatic scroll to the active line.
        .onScrollPhaseChange { _, phase in
            isUserScrolling = phase == .tracking || phase == .interacting || phase == .decelerating
        }
        .mask {
            LinearGradient(
                stops: [
                    .init(color: .clear, location: 0),
                    .init(color: .black, location: 0.15),
                    .init(color: .black, location: 0.85),
                    .init(color: .clear, location: 1),
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        // After the mask: a mask outside the negative padding only covers the column's own width, so
        // it cut off the blur and glow in the bleed it was meant to make room for.
        .padding(.horizontal, -bleed)
        .onAppear {
            layout.focus = focus
            position.scrollTo(id: scrollIndex ?? 0, anchor: anchor)
            revealed = true
            // The anchor only centres a line exactly once it has been measured.
            DispatchQueue.main.async { jump(to: scrollIndex ?? 0) }
        }
        .onChange(of: scrollIndex) { _, newIndex in
            scroll(to: newIndex ?? 0)
        }
        .onChange(of: focus) { _, focus in
            layout.focus = focus
            jump(to: scrollIndex ?? 0)
        }
        .onChange(of: isLiveResizing) { _, resizing in
            if !resizing { jump(to: scrollIndex ?? 0) }
        }
        .onChange(of: lines) {
            jump(to: scrollIndex ?? 0)
        }
    }
}

/// A line's text. While active, a line with word timings is drawn by `KaraokeTextRenderer`.
private struct LyricLineText: View {
    let line: LyricLine
    let isActive: Bool
    let activeFrom: TimeInterval
    let activeUntil: TimeInterval?
    let isPlaying: Bool
    let fontSize: CGFloat
    let time: (Date) -> TimeInterval

    @Environment(\.playerTint) private var tint
    @Environment(\.isWindowVisible) private var isWindowVisible
    /// Ticking on while the line eases out, so a word still being sung when the next line takes
    /// over (it does 0.5s early) finishes filling rather than freezing.
    @State private var isEasingOut = false

    /// How far the line is into its sung state, eased over the same time as its colour. Worked out
    /// from playback time, from the moments the line starts and stops being active: as an animated
    /// value it fell behind the colour, and timed from `onChange` it started a frame late, so either
    /// way a new line flashed fully lit before its unsung words dimmed.
    private func activation(at time: TimeInterval) -> Double {
        guard isPlaying else { return isActive ? 1 : 0 }
        func eased(_ elapsed: TimeInterval, over duration: TimeInterval) -> Double {
            let x = min(max(elapsed / duration, 0), 1)
            return x * x * (3 - 2 * x)
        }
        if isActive {
            return eased(time - activeFrom, over: SyncedLyricsView.focusInDuration)
        }
        guard let activeUntil, time >= activeUntil else { return 0 }
        return 1 - eased(time - activeUntil, over: SyncedLyricsView.focusOutDuration)
    }

    var body: some View {
        if let words = line.words {
            let text = Self.text(of: words)
            let plan = KaraokePlan(words)
            // Always present, so the line keeps its identity; it only ticks while it's animating.
            TimelineView(.animation(paused: !(isWindowVisible && isPlaying && (isActive || isEasingOut)))) { context in
                let now = time(context.date)
                text.textRenderer(KaraokeTextRenderer(
                    plan: plan,
                    time: plan.wordTime(now, until: activeUntil),
                    fontSize: fontSize,
                    glowColor: tint,
                    activation: activation(at: now)
                ))
                // The text is rebuilt on every update; SwiftUI would otherwise morph glyphs between
                // the copies when the line changes, shuffling letters.
                .contentTransition(.identity)
            }
            .onChange(of: isActive) { _, active in
                isEasingOut = !active
                guard !active else { return }
                Task {
                    try? await Task.sleep(for: .seconds(SyncedLyricsView.focusOutDuration + 0.3))
                    if !isActive { isEasingOut = false }
                }
            }
        } else {
            Text(line.text.isEmpty ? "♪" : line.text)
        }
    }

    /// Trailing spaces are left untagged, so a word's fill ends at its last letter.
    private static func text(of words: [LyricWord]) -> Text {
        words.enumerated().reduce(Text(verbatim: "")) { text, word in
            let letters = String(word.element.text.reversed().drop { $0.isWhitespace }.reversed())
            let space = String(word.element.text.dropFirst(letters.count))
            let tagged = Text(verbatim: letters).customAttribute(LyricWordIndex(index: word.offset))
            return Text("\(text)\(tagged)\(Text(verbatim: space))")
        }
    }
}

/// Measurements read when a line changes, kept out of view state so scrolling doesn't redraw.
private final class SyncedLyricsLayout {
    var lines: [Int: CGRect] = [:]
    var scroll: ScrollGeometry?
    /// Where the last automatic scroll went.
    var target: CGFloat = 0
    /// Kept here so a deferred scroll sees the current focus rather than the one it captured.
    var focus: CGFloat?
}
