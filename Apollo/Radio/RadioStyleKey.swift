import Foundation

/// Derives a coarse style key from the station reason/album. It is not a real
/// embedding; it is enough to separate “liked this sound” from “this artist”.
enum RadioStyleKey {
    static func songKey(_ song: SongItem) -> String {
        if let reason = song.stationReason?.lowercased(),
           reason.contains("same genre") {
            let tag = reason.components(separatedBy: "·").first ?? reason
            let key = TextMatch.normalize(tag)
            if !key.isEmpty { return "genre:\(key)" }
        }
        if let album = song.album, !album.isEmpty {
            return "album:\(TextMatch.normalizeTitle(album))"
        }
        return "artist:\(TextMatch.normalizeArtist(song.artists.first?.name ?? ""))"
    }
}

