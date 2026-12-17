#if PM01_CAPTURE
import Foundation

extension PM01Capture {
    static func song(_ song: SongItem, source: Bool = false) -> Metadata {
        Metadata(id: source ? song.videoId : publicID(song.videoId, provider: .youtube),
                 title: song.title, artists: song.artists.map(\.name), creditForm: "parsedStructured",
                 album: song.album, duration: song.duration, isrc: song.isrc,
                 explicit: source ? song.isExplicit : (song.isExplicit ? true : nil),
                 media: song.musicVideoType ?? (song.isVideo == true ? "video" : nil))
    }

    static func jio(_ track: MusicCatalogTrack) -> Metadata {
        let evidence = track.jioMetadata
        return Metadata(id: publicID(track.id.rawValue, provider: .jio), title: track.title,
                 artists: evidence?.atomicCredits ?? [track.artist],
                 creditForm: evidence?.atomicCredits == nil ? "parsedFlattened" : "parsedStructured",
                 album: evidence?.album, duration: evidence == nil ? track.durationSeconds : evidence?.duration,
                 isrc: track.isrc, metadataConflicts: evidence.map { Array($0.conflicts) })
    }

    static func addon(_ track: AddonTrack) -> Metadata {
        Metadata(id: addonID(installation: track.installationKey, id: track.id),
                 title: track.title, artists: track.artist.map { [$0] } ?? [],
                 creditForm: "parsedFlattened", album: track.album,
                 duration: track.durationSeconds, isrc: track.isrc, media: track.type,
                 isHiRes: track.isHiRes, isAtmos: track.isAtmos, isAtmosOnly: track.isAtmosOnly)
    }

    static func offer(_ stream: AddonStream, requested: AddonStreamQuality) -> StreamEvidence {
        StreamEvidence(requestedQuality: requested.rawValue, declaredTier: stream.qualityTier,
                       bitrate: stream.bitrate, sampleRateHz: stream.sampleRateHz, bitDepth: stream.bitDepth,
                       isHiRes: AddonStreamQualityPolicy.isHiRes(stream),
                       isAtmos: AddonStreamQualityPolicy.isAtmos(stream), isEncrypted: stream.isEncrypted)
    }
}
#endif
