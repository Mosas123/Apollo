//
//  PlaybackQueue.swift
//  Apollo
//
// Created by 686udjie on 12/09/2026.
//

import Foundation

/// Shared queue setup + resolve-and-play flows used by every tap-to-play site.
/// Each entry sets the queue on `NowPlaying` and resolves the stream via
/// `PlaybackManager`, logging failures instead of going silent.
@MainActor
enum PlaybackQueue {
    /// Plays `songs[startIndex]` (clamped). Used by detail play-all / play-song.
    static func play(_ songs: [SongItem], startIndex: Int = 0, log: AppLogger, context: String) {
        guard !songs.isEmpty else { return }
        NowPlaying.shared.isSurpriseSession = false
        let index = min(max(startIndex, 0), songs.count - 1)
        NowPlaying.shared.setQueue(songs, startIndex: index, context: context)
        log.info(
            "QUEUE_START context=\(context) index=\(index) count=\(songs.count) videoId=\(songs[index].videoId)"
        )
        // The same generation-fenced start path as Next/Previous owns
        // the selected metadata and bounded unavailable-source recovery.
        // Never leave a failed playlist head pointing at the prior song.
        NowPlaying.shared.playCurrentSong(logContext: context)
    }

    /// Shuffled variant of `play(_:startIndex:)`.
    static func playShuffled(_ songs: [SongItem], log: AppLogger, context: String) {
        guard !songs.isEmpty else { return }
        play(songs.shuffled(), log: log, context: context)
    }

    /// Plays `song`, reusing `songs` as the queue when it contains it.
    static func play(_ song: SongItem, in songs: [SongItem], log: AppLogger, context: String) {
        if let index = songs.firstIndex(where: { $0.videoId == song.videoId }) {
            play(songs, startIndex: index, log: log, context: context)
        } else {
            play([song], log: log, context: context)
        }
    }

    /// Starts a song radio for `song`: plays it first unless already current,
    /// then hands the queue to `RadioSession`, which keeps it going. Used by
    /// the song and player "Start Radio" menu actions.
    static func startRadio(for song: SongItem) {
        if !isRadioSeedCurrent(song) {
            play([song], log: Log.player, context: "Start radio seed")
        }
        RadioSession.shared.start(seed: song)
    }

    /// A radio from several songs (a playlist): up to five seeds spread across
    /// the list and across artists. The first one plays right away.
    static func startRadio(from songs: [SongItem], title: String? = nil) {
        let candidates = songs.filter { !$0.videoId.isEmpty }
        let seeds = RadioSeedSelection.pick(artists: candidates.map(RadioKeys.artistKey)).map { candidates[$0] }
        guard let first = seeds.first else { return }
        if !isRadioSeedCurrent(first) {
            play([first], log: Log.player, context: "Start playlist radio seed")
        }
        RadioSession.shared.start(seed: first, extraSeeds: Array(seeds.dropFirst()), title: title)
    }

    /// The seed may have been replaced by its audio carrier in the queue; the
    /// original catalogue id lets us still recognise it.
    private static func isRadioSeedCurrent(_ song: SongItem) -> Bool {
        let nowPlaying = NowPlaying.shared
        guard nowPlaying.isPlaying || nowPlaying.isResolvingNext else { return false }
        if nowPlaying.videoId == song.videoId { return true }
        guard nowPlaying.queueSongs.indices.contains(nowPlaying.queueIndex) else { return false }
        let current = nowPlaying.queueSongs[nowPlaying.queueIndex]
        if current.videoId == song.videoId { return true }
        return (current.catalogID ?? current.videoId) == (song.catalogID ?? song.videoId)
    }

    /// Plays a single song and continues with a song radio from it.
    static func playSingleWithRadio(_ song: SongItem, log: AppLogger) {
        startRadio(for: song)
    }
}
