//
//  PlaybackResult.swift
//  ApolloTube
//
//  Created by 686udjie on 03/10/2026.
//

import Foundation

/// Result of a successful stream resolution.
public struct PlaybackResult: Sendable, Hashable, Codable {
    public let streamUrl: String
    public let itag: Int
    public let mimeType: String
    public let bitrate: Int
    public let audioQuality: String
    public let videoId: String
    public let title: String?
    public let author: String?
    public let duration: Int?
    public let expiresInSeconds: Int
    public let clientName: String
    /// Process-local addon registry revision, absent for non-addon and legacy results.
    public let addonConfigurationRevision: UInt64?
    public let musicVideoType: String?
    /// Has video dimensions.
    public let hasVideoContent: Bool
    /// Combined audio-video stream URL for instant toggling without reloads.
    public let muxedStreamUrl: String?
    /// Dimensions of the muxed stream (when present), for a quality picker.
    public let muxedWidth: Int?
    public let muxedHeight: Int?
    /// Loudness of the selected stream (LUFS) for normalization.
    public let loudnessDb: Double?

    public init(
        streamUrl: String,
        itag: Int,
        mimeType: String,
        bitrate: Int,
        audioQuality: String,
        videoId: String,
        title: String?,
        author: String?,
        duration: Int?,
        expiresInSeconds: Int,
        clientName: String,
        musicVideoType: String?,
        hasVideoContent: Bool,
        muxedStreamUrl: String?,
        muxedWidth: Int? = nil,
        muxedHeight: Int? = nil,
        loudnessDb: Double?,
        addonConfigurationRevision: UInt64? = nil
    ) {
        self.streamUrl = streamUrl
        self.itag = itag
        self.mimeType = mimeType
        self.bitrate = bitrate
        self.audioQuality = audioQuality
        self.videoId = videoId
        self.title = title
        self.author = author
        self.duration = duration
        self.expiresInSeconds = expiresInSeconds
        self.clientName = clientName
        self.addonConfigurationRevision = addonConfigurationRevision
        self.musicVideoType = musicVideoType
        self.hasVideoContent = hasVideoContent
        self.muxedStreamUrl = muxedStreamUrl
        self.muxedWidth = muxedWidth
        self.muxedHeight = muxedHeight
        self.loudnessDb = loudnessDb
    }

    /// Whether a real (watchable) video exists — not just an auto-generated
    /// art-track still. An ATV always ships video streams (cover stills), so
    /// bare stream presence must not imply video; only a non-ATV type counts,
    /// with unknown types keeping the stream fallback.
    public var hasRealVideo: Bool {
        Self.hasWatchableVideo(musicVideoType: musicVideoType, hasVideoContent: hasVideoContent)
    }

    /// Pure form of the verdict, for callers combining a row-level type with
    /// resolve-level stream info.
    public static func hasWatchableVideo(musicVideoType: String?, hasVideoContent: Bool) -> Bool {
        let typeHasVideo = musicVideoType != nil
            && musicVideoType != "MUSIC_VIDEO_TYPE_ATV"
            && musicVideoType != "MUSIC_VIDEO_TYPE_PODCAST_EPISODE"
        return typeHasVideo || (hasVideoContent && musicVideoType != "MUSIC_VIDEO_TYPE_ATV")
    }
}
