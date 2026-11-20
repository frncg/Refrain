import Foundation
import Testing
@testable import Refrain

struct TTMLParserTests {

    private func parse(_ xml: String) throws -> TTMLParser.Document {
        try TTMLParser.parse(Data(xml.utf8))
    }

    private func lines(_ document: TTMLParser.Document) -> [LyricLine] {
        guard case .synced(let lines) = document.lyrics else { return [] }
        return lines
    }

    @Test func parsesWordsSyllablesAndSpacing() throws {
        // Syllables are adjacent spans; spaces are text between them.
        let document = try parse("""
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><body dur="3:40.820"><div begin="7.920" end="22.480"><p begin="7.920" end="9.140" ttm:agent="v1"><span begin="7.920" end="8.020">I</span> <span begin="8.020" end="8.120">been</span> <span begin="8.120" end="8.290">fa</span><span begin="8.290" end="8.370">ce</span></p><p begin="00:09.840" end="00:11.000"><span begin="00:09.840" end="00:10.000">Higher</span><span ttm:role="x-translation" xml:lang="zh-CN">更高</span></p></div></body></tt>
        """)

        let lines = lines(document)
        #expect(lines.map(\.text) == ["I been face", "Higher"])
        #expect(lines.map(\.time) == [7.92, 9.84])
        #expect(lines.map(\.id) == [0, 1])
        #expect(lines[0].words?.map(\.text) == ["I ", "been ", "fa", "ce"])
        #expect(lines[0].words?.last?.end == 8.37)
        #expect(document.end == 11)
    }

    @Test func keepsBackgroundVocalsAndSkipsTheHead() throws {
        // As Apple writes it: timed transliterations in the head, background vocals in an x-bg span.
        let document = try parse("""
        <tt xmlns="http://www.w3.org/ns/ttml" xmlns:ttm="http://www.w3.org/ns/ttml#metadata"><head><metadata><transliterations><text for="L1"><span begin="0.5" end="1">Nope</span></text></transliterations></metadata></head><body><div><p begin="0.571" end="3.031"><span begin="0.571" end="0.834">Couldn't</span> <span begin="0.834" end="1.096">beat</span><span ttm:role="x-bg"><span begin="2.0" end="2.5">(oh</span> <span begin="2.5" end="3.0">no)</span></span></p></div></body></tt>
        """)

        let lines = lines(document)
        #expect(lines.map(\.text) == ["Couldn't beat (oh no)"])
        #expect(lines[0].words?.map(\.text) == ["Couldn't ", "beat ", "(oh ", "no)"])
    }

    @Test func lineTimedParagraphsHaveNoWords() throws {
        let document = try parse("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p begin="1.0" end="2.0">First   line</p><p begin="12.0" end="14.0">Second line</p></div></body></tt>
        """)

        let lines = lines(document)
        // A pause of 5s or more gets an empty line, as LRC files have.
        #expect(lines.map(\.text) == ["First line", "", "Second line"])
        #expect(lines.map(\.time) == [1, 2, 12])
        #expect(lines.allSatisfy { $0.words == nil })
    }

    @Test func untimedLyricsArePlainWithStanzas() throws {
        let document = try parse("""
        <tt xmlns="http://www.w3.org/ns/ttml"><body><div><p>One</p><p>Two</p></div><div><p>Three</p></div></body></tt>
        """)

        #expect(document.lyrics == .plain("One\nTwo\n\nThree"))
    }

    @Test func parsesTimeFormats() {
        #expect(TTMLParser.parseTime("1:02:03.5") == 3723.5)
        #expect(TTMLParser.parseTime("02:03.5") == 123.5)
        #expect(TTMLParser.parseTime("3.5") == 3.5)
        #expect(TTMLParser.parseTime("3.5s") == 3.5)
        #expect(TTMLParser.parseTime("3500ms") == 3.5)
        #expect(TTMLParser.parseTime("abc") == nil)
    }

    @Test func wordProgress() {
        let word = LyricWord(start: 1, end: 2, text: "la")
        #expect(word.progress(at: 0.5) == 0)
        #expect(word.progress(at: 1.5) == 0.5)
        #expect(word.progress(at: 3) == 1)
    }
}

struct AppleMusicLyricsTests {

    private func match(_ title: String, _ artist: String, _ duration: Double, _ timing: String = "word") -> AppleMusicLyrics.Match {
        AppleMusicLyrics.Match(trackName: title, artistName: artist, duration: duration, timingType: timing, lyricsUrl: "https://lrc.red/s/\(title).ttml")
    }

    // As the catalogue answered for "Blinding Lights" by The Weeknd, 200s.
    private var blindingLights: [AppleMusicLyrics.Match] {
        [
            match("Blinding Lights (feat. Major Lazer) [Major Lazer Remix]", "The Weeknd", 198, "line"),
            match("Blinding Lights", "All Hail The Queen", 199, "none"),
            match("Blinding Lights (Remix)", "The Weeknd, ROSALÍA", 216, "line"),
            match("Blinding Lights", "The Weeknd", 200),
        ]
    }

    @Test func prefersTheExactTitleOverRemixesAndCovers() {
        let best = AppleMusicLyrics.bestMatch(in: blindingLights, title: "Blinding Lights", artist: "The Weeknd", duration: 200)
        #expect(best == match("Blinding Lights", "The Weeknd", 200))
    }

    @Test func matchesRemasteredAndFeaturingTitles() {
        let queen = [match("Bohemian Rhapsody", "Queen", 357)]
        #expect(AppleMusicLyrics.bestMatch(in: queen, title: "Bohemian Rhapsody - Remastered 2011", artist: "Queen", duration: 354) != nil)
        let gambit = [match("Gambit (feat. Mishon)", "HOYO-MiX & Mishon", 221)]
        #expect(AppleMusicLyrics.bestMatch(in: gambit, title: "Gambit", artist: "Mishon", duration: 220.8) != nil)
    }

    @Test func rejectsOtherArtistsAndLengths() {
        let covers = [match("Blinding Lights", "All Hail The Queen", 199)]
        #expect(AppleMusicLyrics.bestMatch(in: covers, title: "Blinding Lights", artist: "The Weeknd", duration: 200) == nil)
        let live = [match("Idol", "YOASOBI", 288)]
        #expect(AppleMusicLyrics.bestMatch(in: live, title: "Idol", artist: "YOASOBI", duration: 213) == nil)
    }

    @Test func prefersWordTimingAmongEqualTitles() {
        let matches = [match("Idol", "YOASOBI", 213, "line"), match("Idol", "YOASOBI", 213, "word")]
        #expect(AppleMusicLyrics.bestMatch(in: matches, title: "Idol", artist: "YOASOBI", duration: 213)?.timingType == "word")
    }
}

struct KaraokePlanTests {

    private func word(_ start: Double, _ end: Double, _ text: String) -> LyricWord {
        LyricWord(start: start, end: end, text: text)
    }

    @Test func groupsSyllablesBetweenSpaces() {
        let plan = KaraokePlan([word(0, 0.2, "fa"), word(0.2, 0.4, "ce "), word(0.5, 0.7, "to")])
        #expect(plan.words.map(\.syllables) == [0..<2, 2..<3])
        #expect(plan.words[0].letters == 4)
        #expect(plan.words[0].end == 0.4)
    }

    @Test func handsOffToTheNextWordEarly() {
        // "to" starts 0.1s after "face" ends: it starts filling early, but not before 0.1s
        // ahead of the end of "face".
        let plan = KaraokePlan([word(0, 0.4, "face "), word(0.5, 0.7, "to "), word(2, 2.5, "me")])
        #expect(abs(plan.words[1].wipeStart - max(0.5 - KaraokePlan.preWipe(letters: 2), 0.3)) < 1e-9)
        // A long pause: no handoff.
        #expect(plan.words[2].wipeStart == 2)
    }

    @Test func clampsOverlappingWords() {
        let plan = KaraokePlan([word(0, 0.8, "over "), word(0.5, 1, "lap")])
        #expect(plan.words[0].end == 0.5)
    }

    @Test func emphasisOnlyForHeldShortWords() {
        let plan = KaraokePlan([
            word(0, 2, "oh "),
            word(2, 3.2, "everything "),
            word(3.2, 3.5, "now "),
            word(4, 5, "夜空"),
        ])
        #expect(plan.words.map(\.motion) == [.emphasis, .word, .word, .characterRise])
    }

    @Test func speedsUpALineThatWouldOverrun() {
        // Ends at 4s, but the next line takes over at 3s.
        let plan = KaraokePlan([word(0, 1, "one "), word(1, 4, "two")])
        // On time until 1s (twice the 1s overrun before the handover)…
        #expect(plan.wordTime(0.5, until: 3) == 0.5)
        #expect(plan.wordTime(1, until: 3) == 1)
        // …then 1.5× fast, finishing at the handover.
        #expect(plan.wordTime(2, until: 3) == 2.5)
        #expect(plan.wordTime(3, until: 3) == 4)
        #expect(plan.wordTime(3.5, until: 3) == 4.5)
        // A line that finishes in time, or the last line, is untouched.
        #expect(plan.wordTime(2, until: 5) == 2)
        #expect(plan.wordTime(2, until: nil) == 2)
    }

    @Test func preWipeGrowsWithLength() {
        #expect(KaraokePlan.preWipe(letters: 1) == 0.08)
        #expect(KaraokePlan.preWipe(letters: 30) == 0.24)
    }
}

struct KaraokeTextRendererTests {

    @Test func springsRiseAndSettle() {
        #expect(KaraokeTextRenderer.spring(-1, response: 1) == 0)
        // Never overshoots, so a finished word doesn't drift.
        #expect(stride(from: 0.0, through: 2, by: 0.01).allSatisfy { KaraokeTextRenderer.spring($0, response: 0.5) <= 1 })
        #expect(KaraokeTextRenderer.spring(0, response: 1) == 0)
        #expect(KaraokeTextRenderer.spring(1, response: 1) > 0.98)
    }

    @Test func glowFlaresThenFades() {
        #expect(KaraokeTextRenderer.glowCurve(0) == 0)
        #expect(KaraokeTextRenderer.glowCurve(0.3) == 1)
        #expect(abs(KaraokeTextRenderer.glowCurve(0.6) - 0.3) < 1e-9)
        #expect(KaraokeTextRenderer.glowCurve(1) == 0)
    }
}
