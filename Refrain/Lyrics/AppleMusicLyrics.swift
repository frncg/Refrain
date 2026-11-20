import Foundation

/// Apple Music's TTML lyrics, often timed word by word, through the catalogue Sonora uses
/// (lyrics-api.binimum.org, which redirects to lrc.red). It's a third-party mirror, not Apple's API.
struct AppleMusicLyrics: Sendable {
    private static let searchURL = URL(string: "https://lyrics-api.binimum.org/")!
    private static let userAgent = "Refrain/1.0"
    private static let durationTolerance: TimeInterval = 5

    struct Match: Decodable, Equatable {
        let trackName: String
        let artistName: String
        let duration: Double?
        let timingType: String?
        let lyricsUrl: String?

        enum CodingKeys: String, CodingKey {
            case trackName = "track_name"
            case artistName = "artist_name"
            case duration
            case timingType = "timing_type"
            case lyricsUrl
        }

        var isWordTimed: Bool { timingType == "word" || timingType == "syllable" }
    }

    private struct Found: Decodable {
        let results: [Match]?
    }

    /// The track's lyrics, or nil when the catalogue doesn't have this recording.
    func lyrics(title: String, artist: String, album: String?, duration: TimeInterval) async throws -> Lyrics? {
        var matches: [Match] = []
        if let album, !album.isEmpty {
            matches = try await search(title: title, artist: artist, album: album, duration: duration)
        }
        // The catalogue may name the album edition differently.
        if matches.isEmpty {
            matches = try await search(title: title, artist: artist, album: nil, duration: duration)
        }
        guard let best = Self.bestMatch(in: matches, title: title, artist: artist, duration: duration),
              let url = best.lyricsUrl.flatMap(URL.init(string:)), url.scheme == "https"
        else { return nil }

        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        guard (response as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }

        let document = try TTMLParser.parse(data)
        if duration > 0, let end = document.end, end > duration + Self.durationTolerance { return nil }
        return document.lyrics.hasText ? document.lyrics : nil
    }

    private func search(title: String, artist: String, album: String?, duration: TimeInterval) async throws -> [Match] {
        var components = URLComponents(url: Self.searchURL, resolvingAgainstBaseURL: false)!
        components.queryItems = [
            URLQueryItem(name: "track", value: title),
            URLQueryItem(name: "artist", value: artist),
        ]
        if let album {
            components.queryItems?.append(URLQueryItem(name: "album", value: album))
        }
        if duration > 0 {
            components.queryItems?.append(URLQueryItem(name: "duration", value: String(Int(duration.rounded()))))
        }

        var request = URLRequest(url: components.url!)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession.shared.data(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        if status == 404 { return [] }
        guard (200..<300).contains(status) else { throw URLError(.badServerResponse) }
        return try JSONDecoder().decode(Found.self, from: data).results ?? []
    }

    // MARK: - Matching

    /// The catalogue also returns covers, remixes and live versions, so a match needs a shared
    /// artist, a length within 5s, and the same title, at least once suffixes like "- Remastered" or
    /// "(feat. …)" are dropped. The exact title wins, then word timing, then the closest length.
    static func bestMatch(in matches: [Match], title: String, artist: String, duration: TimeInterval) -> Match? {
        let exactTitle = normalize(title)
        let baseTitle = normalize(base(of: title))
        let artists = Set(artistKeys(artist))

        let candidates = matches.filter { match in
            guard match.lyricsUrl != nil, !artists.isDisjoint(with: artistKeys(match.artistName)) else { return false }
            if duration > 0, let length = match.duration, abs(length - duration) > durationTolerance { return false }
            return normalize(match.trackName) == exactTitle
                || (!baseTitle.isEmpty && normalize(base(of: match.trackName)) == baseTitle)
        }
        return candidates.min { a, b in
            let aExact = normalize(a.trackName) == exactTitle, bExact = normalize(b.trackName) == exactTitle
            if aExact != bExact { return aExact }
            if a.isWordTimed != b.isWordTimed { return a.isWordTimed }
            return abs((a.duration ?? duration) - duration) < abs((b.duration ?? duration) - duration)
        }
    }

    /// The title without bracketed parts and a trailing " - …", like "(feat. X)" or "- Remastered 2011".
    static func base(of title: String) -> String {
        title
            .replacing(#/\s*[(\[][^)\]]*[)\]]/#, with: "")
            .replacing(#/\s+[-–—]\s.*$/#, with: "")
    }

    /// The whole artist string and each artist in it.
    static func artistKeys(_ artist: String) -> [String] {
        let names = artist.split(separator: #/\s*(?:,|&|、|\/|;|\sx\s|\sand\s|\s(?:feat\.?|ft\.?|featuring|with)\s)\s*/#.ignoresCase())
        return Array(Set(([artist] + names.map(String.init)).map(normalize).filter { !$0.isEmpty }))
    }

    /// Case, accents, width, spaces and punctuation ignored.
    static func normalize(_ text: String) -> String {
        let folded = text.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive], locale: nil)
        return String(String.UnicodeScalarView(folded.unicodeScalars.filter {
            $0.properties.isAlphabetic || $0.properties.numericType != nil
        }))
    }
}
