import Foundation

enum DeezerLibraryReferenceError: Error, Equatable {
    case invalidPlaylist, invalidPosition, invalidFilename, conflictingDownload
}

/// Pure reference planning against existing entity types. No DB or file
/// mutation, no audio admission, no automatic legacy aliases.
enum DeezerLibraryReferences {
    /// Only an existing editable local playlist supplied by the caller.
    /// Remote Deezer collections remain metadata-only, never editable here.
    static func membership(song: SongEntity, playlist: PlaylistEntity, position: Int) throws -> PlaylistSongMap {
        let seed = try DeezerLibraryIdentity.seed(from: song)
        guard playlist.isEditable, !playlist.isAutoSync, playlist.browseId == nil,
              !playlist.id.isEmpty, playlist.id.utf8.count <= 512,
              !playlist.id.contains(":"),
              !playlist.id.unicodeScalars.contains(where: { CharacterSet.whitespacesAndNewlines.contains($0) || CharacterSet.controlCharacters.contains($0) })
        else { throw DeezerLibraryReferenceError.invalidPlaylist }
        guard position >= 0 else { throw DeezerLibraryReferenceError.invalidPosition }
        return PlaylistSongMap(id:nil, playlistId:playlist.id, songId:seed.catalogueID,
                               position:position, setVideoId:nil)
    }

    /// Keep the identity encoded in a filename independent of the carrier.
    /// The caller must still authorize and validate the actual audio bytes.
    static func filename(song: SongEntity, fileExtension: String) throws -> String {
        let seed = try DeezerLibraryIdentity.seed(from:song)
        let ext = fileExtension.lowercased()
        guard LocalAudioFilePolicy.supportedExtensions.contains(ext) else {
            throw DeezerLibraryReferenceError.invalidFilename
        }
        let title = [seed.artistLabel, seed.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator:" - ")
        let safeTitle = String(title.unicodeScalars.filter { !CharacterSet.controlCharacters.contains($0) })
        return LocalAudioFilePolicy.storedFilename(title:safeTitle,videoId:seed.catalogueID,fileExtension:ext)
    }

    /// Validate a proposed existing download row, not the physical file.
    /// Require the row and relative filename to identify the same recording
    /// selection. No inference from old carrier filenames or arbitrary paths.
    static func validateReference(_ row: DownloadedTrackEntity, song: SongEntity) throws {
        let seed = try DeezerLibraryIdentity.seed(from:song)
        guard row.id == seed.catalogueID else { throw DeezerLibraryReferenceError.conflictingDownload }
        let name = row.localPath
        guard !name.isEmpty, name.utf8.count <= 1024,
              !name.contains("/"), !name.contains("\\"),
              !name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }),
              LocalAudioFilePolicy.supportedExtensions.contains((name as NSString).pathExtension.lowercased()),
              LocalAudioFilePolicy.videoId(from:name) == seed.catalogueID else {
            throw DeezerLibraryReferenceError.invalidFilename
        }
    }
}
