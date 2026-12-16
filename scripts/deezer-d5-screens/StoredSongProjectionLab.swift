import Foundation

@main struct StoredSongProjectionLab {
    static func check(_ name: String, _ condition: @autoclosure () -> Bool) {
        guard condition() else { print("FAIL \(name)"); exit(1) }
        print("PASS \(name)")
    }

    static func row(_ id: String, episode: Bool = false, uploaded: Bool = false,
                    video: Bool = false) -> SongEntity {
        SongEntity.merging(existing: nil, id: id, title: "Kids", artistName: "MGMT",
                           albumName: "Oracular Spectacular", duration: 302,
                           thumbnailUrl: nil, isEpisode: episode, isUploaded: uploaded,
                           isVideo: video)
    }

    static func main() throws {
        let id = "deezer:track:536485"
        let canonical = SongItem(entity: row(id))
        check("Home and history row restores exact canonical key", canonical.catalogID == id)
        check("Canonical reconstructed row reaches selection", DeezerNavigation.canSelectCanonicalSong(canonical))
        check("Saved display fields preserved", canonical.title == "Kids" && canonical.duration == 302)
        check("No fabricated recording evidence", canonical.isrc == nil && canonical.albumId == nil &&
              canonical.artists.allSatisfy { $0.id == nil })
        let queue = [row(id), row("deezer:track:841897042")].toSongItems()
        check("Every reconstructed queue position is canonical", queue.allSatisfy { DeezerNavigation.canSelectCanonicalSong($0) })
        let pinned = SpeedDialEntry(song: canonical)
        let restoredPin = try JSONDecoder().decode(SpeedDialEntry.self, from: JSONEncoder().encode(pinned))
        check("Pinned row round-trip reaches canonical selection", DeezerNavigation.canSelectCanonicalSong(restoredPin.toSongItem()))
        let download = DownloadedTrackEntity(id: id, title: "Kids", artist: "MGMT", duration: 302,
                           thumbnailUrl: nil, localPath: "fixture", downloadedAt: Date())
        check("Canonical download row restores the exact key", SongItem(entity: download).catalogID == id)
        for bad in ["AAAAAAAAAAA", "deezer:album:9", "deezer:track:09", "Deezer:track:9", "deezer:track:0"] {
            let song = SongItem(entity: row(bad))
            check("No canonical promotion of \(bad)", song.catalogID == nil && !DeezerNavigation.canSelectCanonicalSong(song))
            check("No pin promotion of \(bad)", SpeedDialEntry(song: song).toSongItem().catalogID == nil)
        }
        for conflict in [row(id, episode: true), row(id, uploaded: true), row(id, video: true)] {
            check("Conflicting saved media type is not promoted", SongItem(entity: conflict).catalogID == nil)
        }
        var conflicting = canonical
        conflicting.catalogID = "deezer:track:999"
        check("Strict live selection guard remains intact", !DeezerNavigation.canSelectCanonicalSong(conflicting))
        print("STORED_SONG_PROJECTION_PASS")
    }
}
