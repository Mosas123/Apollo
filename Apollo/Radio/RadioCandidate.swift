import Foundation

/// How far a candidate sits from the seed song.
enum RadioRing: Int, CaseIterable, Sendable {
    /// The seed artist, its album and its hits.
    case anchor = 0
    /// Related artists of the same sound.
    case near = 1
    /// Neighbours of neighbours and co-listening discoveries.
    case discovery = 2
}

/// A pool entry. Pure data: the playable `SongItem` lives in the session,
/// keyed by `key`, so the picker can be tested without the app.
struct RadioCandidate: Equatable, Sendable {
    /// `catalogID ?? videoId` of the song.
    let key: String
    /// Normalised primary artist; empty means unknown.
    let artistKey: String
    let ring: RadioRing
    /// 0…1 closeness to the seed's vibe.
    var vibe: Double
    /// 0…1 inside its source (1 = the artist's biggest hit).
    var popularity: Double
    /// Session multiplier from likes and skips. 1 = neutral.
    var weight: Double = 1
    /// 0…1 when known (measured, or estimated from the artist's other songs).
    var energy: Double?
    /// The song's own genre when known (never the artist's or the album's).
    var genre: String?
    /// Listeners of the seed song also play this one (YouTube Music's song
    /// radio, names only).
    var coListened = false
    /// The song's sung language ("es", "en"…) when known.
    var language: String?
    /// Normalised keys of the song's other credited acts ("feat." guests…).
    var otherArtistKeys: [String] = []

    /// Every credited act, primary first: the artist rule counts a guest
    /// appearance like any other song by that artist.
    var artistKeys: [String] {
        ([artistKey] + otherArtistKeys).filter { !$0.isEmpty }
    }
}

/// YouTube Music co-listening is a confirming signal only.
enum RadioCoListeningPolicy {
    /// A co-listened song may join the pool only when its artist is the
    /// seed's or one another source (Deezer, ListenBrainz) already
    /// links to the seed. Songs already in the pool are always marked.
    static func isLinked(_ artist: String, seedArtist: String, linkedArtists: Set<String>) -> Bool {
        guard !artist.isEmpty else { return false }
        return artist == seedArtist || linkedArtists.contains(artist)
    }
}

/// Finds every act credited on a song, so an artist who appears as a guest
/// ("A feat. B", "A, B", "A & B", "Song (feat. B)") still counts as playing.
enum RadioArtistCredits {
    private static let separators = [" featuring ", " feat. ", " feat ", " ft. ", " ft ", " & ", " x ", ","]

    /// Acts listed inside one artist field.
    static func acts(in name: String) -> [String] {
        var parts = [name]
        for separator in separators {
            parts = parts.flatMap { split($0, by: separator) }
        }
        return parts
            .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
    }

    /// Acts named after "feat." / "ft." / "featuring" in a title.
    static func featured(inTitle title: String) -> [String] {
        guard let marker = title.range(
            of: #"(?:^|[\s(\[])(?:feat\.?|ft\.?|featuring)\s+"#,
            options: [.regularExpression, .caseInsensitive]
        ) else { return [] }
        var rest = title[marker.upperBound...]
        if let close = rest.firstIndex(where: { $0 == ")" || $0 == "]" }) {
            rest = rest[..<close]
        }
        return acts(in: String(rest))
    }

    private static func split(_ text: String, by separator: String) -> [String] {
        var parts: [String] = []
        var rest = Substring(text)
        while let range = rest.range(of: separator, options: .caseInsensitive) {
            parts.append(String(rest[..<range.lowerBound]))
            rest = rest[range.upperBound...]
        }
        parts.append(String(rest))
        return parts
    }
}

/// Vibe score of a candidate: ring base, a small decay by rank inside its
/// source, and a bonus when several independent sources link its artist to
/// the seed (Deezer, ListenBrainz…).
enum RadioVibePolicy {
    static let consensusStep = 0.07
    static let consensusCap = 0.21

    static func base(for ring: RadioRing) -> Double {
        switch ring {
        case .anchor: return 0.9
        case .near: return 0.75
        case .discovery: return 0.6
        }
    }

    static func score(ring: RadioRing, rank: Int, sourceCount: Int, hops: Int = 0) -> Double {
        let decay = min(Double(max(rank, 0)) * 0.01, 0.1)
        let consensus = min(Double(max(sourceCount - 1, 0)) * consensusStep, consensusCap)
        let distance = Double(max(hops, 0)) * 0.05
        return min(max(base(for: ring) - decay + consensus - distance, 0), 1)
    }
}


/// Radio is a discovery queue, not a search for alternative uploads of its
/// seed. Inputs are the existing normalized titles/artist and title segments.
enum RadioRecordingPolicy {
    /// Only canonical Deezer identities may be added by a station. Manual
    /// queue entries are not affected; audio carriers are chosen later.
    static func isCanonicalDeezerTrack(catalogID: String?, videoID: String) -> Bool {
        guard let catalogID, catalogID == videoID, catalogID.hasPrefix("deezer:track:") else { return false }
        let raw = String(catalogID.dropFirst("deezer:track:".count))
        guard let id = Int64(raw), id > 0 else { return false }
        return String(id) == raw
    }

    static func unrequestedUtilityTrack(title: String, seedTitle: String) -> Bool {
        let text = " " + title + " ", seed = " " + seedTitle + " "
        return [" type beat ", " karaoke "].contains { text.contains($0) && !seed.contains($0) }
    }

    static func repeatsSeed(title: String, segments: [String], seedTitle: String, seedArtist: String) -> Bool {
        guard !seedTitle.isEmpty else { return false }
        if title == seedTitle || segments.contains(seedTitle) { return true }
        // "Dame Hombro Bulin 47" (also bracketed remix variants) is a
        // repost shape. Do not reject arbitrary titles containing "Kids".
        let artist = seedArtist.replacingOccurrences(of:" ",with:"")
        guard !artist.isEmpty else { return false }
        if title.hasPrefix(seedTitle + " ") {
            let suffix = String(title.dropFirst(seedTitle.count + 1)).replacingOccurrences(of:" ",with:"")
            if suffix == artist { return true }
        }
        if title.hasSuffix(" " + seedTitle) {
            let prefix = String(title.dropLast(seedTitle.count + 1)).replacingOccurrences(of:" ",with:"")
            if prefix == artist { return true }
        }
        return false
    }
}
