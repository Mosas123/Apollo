// R5 experiment: independently implemented score based on the public
// Monochrome playlist-import behavior, NOT a playback contract.
// This file is compiled only by the offline laboratory.
import Foundation

struct SimpleMatchTrack: Decodable {
    let title: String
    let artists: [String]
    let album: String?
    let duration: Int?
    let isrc: String?
    let explicit: Bool?
    let kind: String
}

enum SimpleMatchExperiment {
    struct Score {
        let title: Double
        let artist: Double
        let album: Double
        var total: Double { 0.5 * title + 0.4 * artist + 0.1 * album }
    }

    // Reference algorithm intentionally follows the behavior of playlist
    // import: punctuation-free lowercase, containment, token overlap.
    static func compact(_ value: String) -> String {
        String(value.unicodeScalars.filter { CharacterSet.alphanumerics.contains($0) }.map { Character($0) }).lowercased()
    }
    static func tokenSet(_ value: String) -> Set<String> {
        Set(value.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty })
    }
    static func similarity(_ left: String, _ right: String) -> Double {
        let a = compact(left), b = compact(right)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 1 }
        if a.contains(b) || b.contains(a) { return 0.85 }
        let x = tokenSet(left), y = tokenSet(right)
        guard !x.isEmpty, !y.isEmpty else { return 0 }
        return Double(x.intersection(y).count) / Double(max(x.count, y.count))
    }
    static func score(_ wanted: SimpleMatchTrack, _ row: SimpleMatchTrack) -> Score {
        let credit = wanted.artists.joined(separator: ", ")
        let fragments = credit.replacingOccurrences(
            of: #"(?i)[,&]| and | feat\.? | featuring "#,
            with: "|", options: .regularExpression)
            .components(separatedBy: "|").map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
        let names = row.artists.filter { !$0.isEmpty }
        let pairwise = fragments.flatMap { a in names.map { similarity(a, $0) } }.max() ?? 0
        return Score(title: similarity(wanted.title, row.title),
                     artist: max(pairwise, similarity(names.joined(separator: " "), credit)),
                     album: similarity(wanted.album ?? "", row.album ?? ""))
    }

    static func referenceCode(_ value: String?) -> String {
        String((value ?? "").unicodeScalars.filter {
            let n = $0.value
            return (48...57).contains(n) || (65...90).contains(n) || (97...122).contains(n)
        }.map { Character($0) }).uppercased()
    }
    static func code(_ value: String?) -> String? {
        let input = (value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let normalized = input.replacingOccurrences(of: "-", with: "")
        guard input.range(of: #"^(?:[A-Z]{2}[A-Z0-9]{3}[0-9]{7}|[A-Z]{2}-[A-Z0-9]{3}-[0-9]{2}-[0-9]{5})$"#,
                          options: .regularExpression) != nil else { return nil }
        return normalized
    }
    static func sameCode(_ a: SimpleMatchTrack, _ b: SimpleMatchTrack) -> Bool {
        guard let x = code(a.isrc), let y = code(b.isrc) else { return false }
        return x == y
    }

    static func reference(_ a: SimpleMatchTrack, _ b: SimpleMatchTrack) -> Double? {
        // Import matches by ISRC before scoring. Keep this unsafe behavior
        // only for comparison; never call this from playback.
        let x = referenceCode(a.isrc)
        if !x.isEmpty, x == referenceCode(b.isrc) { return 2 }
        let s = score(a, b)
        guard !a.title.isEmpty, s.title >= 0.5,
              a.artists.joined(separator: ", ").isEmpty || s.artist >= 0.5,
              s.total >= 0.55 else { return nil }
        return s.total
    }

    private static func hardChecks(_ a: SimpleMatchTrack, _ b: SimpleMatchTrack) -> Bool {
        if b.kind == "video" { return false }
        if let x = code(a.isrc), let y = code(b.isrc), x != y { return false }
        if let x = a.explicit, let y = b.explicit, x != y { return false }
        if let x = a.explicit, !MusicVersionPolicy.isCompatible(candidateTitle:b.title, requestedExplicit:x) { return false }
        return true
    }
    static func baseline(_ a: SimpleMatchTrack, _ b: SimpleMatchTrack, provider: String) -> Double? {
        guard hardChecks(a,b) else { return nil }
        let rejection: TextMatch.CatalogueMatchRejection?
        if provider == "addon" {
            rejection = TextMatch.catalogueCorroboratedAudioRejection(
                wantedTitle:a.title,wantedArtists:a.artists,wantedAlbum:a.album,wantedDuration:a.duration,
                candidateTitle:b.title,candidateArtists:b.artists,candidateAlbum:b.album,candidateDuration:b.duration,
                confirmedSameCode:sameCode(a,b))
        } else {
            rejection = TextMatch.catalogueAudioRejection(
                wantedTitle:a.title,wantedArtists:a.artists,wantedAlbum:a.album,wantedDuration:a.duration,
                candidateTitle:b.title,candidateArtists:b.artists,candidateAlbum:provider == "jio" ? nil : b.album,
                candidateDuration:b.duration)
        }
        // Comparison of acceptance only; not claiming to reproduce each
        // provider's production sorting or availability checks.
        return rejection == nil ? 1 : nil
    }
    static func guarded(_ a: SimpleMatchTrack, _ b: SimpleMatchTrack) -> Double? {
        guard hardChecks(a,b) else { return nil }
        let s = score(a,b), positive = sameCode(a,b)
        guard s.total >= 0.55 || positive else { return nil }
        let tight: Bool
        if let x = a.duration, let y = b.duration, (1...86400).contains(x), (1...86400).contains(y) {
            tight = abs(x-y) <= 3
        } else { tight = false }

        // Album is a ranking hint, not a veto, only when strongly supported
        // by exact title/credits and close timing. All other checks are
        // still performed by the existing canonical identity helper.
        let normal = TextMatch.catalogueCorroboratedAudioRejection(
            wantedTitle:a.title,wantedArtists:a.artists,wantedAlbum:a.album,wantedDuration:a.duration,
            candidateTitle:b.title,candidateArtists:b.artists,candidateAlbum:b.album,candidateDuration:b.duration,
            confirmedSameCode:positive)
        var eligible = normal == nil
        if !eligible && tight {
            eligible = TextMatch.catalogueAudioRejection(
                wantedTitle:a.title,wantedArtists:a.artists,wantedAlbum:a.album,wantedDuration:a.duration,
                candidateTitle:b.title,candidateArtists:b.artists,candidateAlbum:nil,candidateDuration:b.duration) == nil
        }
        // A missing secondary credit is not an added/wrong performer.
        // Only exact positive code, close timing, identical unqualified title
        // and exact observed subset with primary present may test this case.
        // Explicit title guests (e.g. Dracula with JENNIE) are not relaxed.
        if !eligible && positive && tight && normal == .performer &&
            TextMatch.normalize(a.title) == TextMatch.normalize(b.title) &&
            TextMatch.catalogueCollaborationQuery(title:a.title,artists:Array(a.artists.prefix(1))) == nil &&
            TextMatch.catalogueCollaborationQuery(title:b.title,artists:Array(b.artists.prefix(1))) == nil &&
            a.title.range(of: #"[\[\]()]"#, options: .regularExpression) == nil &&
            b.title.range(of: #"[\[\]()]"#, options: .regularExpression) == nil {
            let wanted = Set(a.artists.map(TextMatch.normalize))
            let observed = Set(b.artists.map(TextMatch.normalize))
            if let first = a.artists.first.map(TextMatch.normalize), !first.isEmpty,
               observed.contains(first), !observed.contains(""), observed.isStrictSubset(of:wanted) {
                eligible = TextMatch.catalogueAudioRejection(
                    wantedTitle:a.title,wantedArtists:b.artists,wantedAlbum:a.album,wantedDuration:a.duration,
                    candidateTitle:b.title,candidateArtists:b.artists,candidateAlbum:nil,candidateDuration:b.duration) == nil
            }
        }
        guard eligible else { return nil }
        // A code is a preference only after metadata guards.
        return (positive ? 2 : 0) + s.total
    }
}
