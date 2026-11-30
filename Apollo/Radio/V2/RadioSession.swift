import Foundation
import Observation

/// Owns a song radio from "Start radio" until another queue replaces it.
/// `NowPlaying` only reports events; every radio decision lives here.
///
/// The pool is built once per session. Picking the next songs is local and
/// instant, so the queue never waits on the network; the pool grows in the
/// background before it runs low.
@MainActor
@Observable
final class RadioSession {
    static let shared = RadioSession()

    private(set) var isActive = false
    /// True while the first pool is being built.
    private(set) var isPreparing = false
    private(set) var seedTitle: String?
    private(set) var tuning = RadioTuning()

    @ObservationIgnored private var seed: SongItem?
    @ObservationIgnored private var builder: RadioPoolBuilder?
    @ObservationIgnored private var candidates: [RadioCandidate] = []
    @ObservationIgnored private var songs: [String: SongItem] = [:]
    @ObservationIgnored private var picker = RadioPicker()
    @ObservationIgnored private var generation = 0
    @ObservationIgnored private var expansionTask: Task<Void, Never>?
    @ObservationIgnored private var endOfQueueTask: Task<Void, Never>?
    @ObservationIgnored private var lastExpansionAt = Date.distantPast

    private init() {}

    // MARK: - Lifecycle

    /// Starts a station for `seed`, which must already be the current song.
    func start(seed: SongItem, options: RadioOptions) {
        stop()
        generation &+= 1
        let session = generation
        isActive = true
        isPreparing = true
        seedTitle = seed.title
        self.seed = seed
        tuning = RadioTuning(style: options.style)
        picker = RadioPicker(tuning: tuning)
        let builder = RadioPoolBuilder(seed: seed, allowExplicit: options.allowExplicit)
        self.builder = builder
        Log.player.info("RADIO_START seed=\(seed.title) tuning=\(tuning.discovery.rawValue)/\(tuning.variety.rawValue)")

        Task {
            let pool = await builder.build()
            guard session == generation, isActive else { return }
            isPreparing = false
            // The listener moved on while the station was being built.
            guard isCurrent(seed) else {
                Log.player.info("RADIO_START dropped: seed is no longer current")
                stop()
                return
            }
            absorb(pool)
            installQueue()
        }
    }

    /// Ends the session. Called whenever a regular queue replaces the radio.
    func stop() {
        guard isActive || builder != nil else { return }
        generation &+= 1
        isActive = false
        isPreparing = false
        seedTitle = nil
        seed = nil
        builder = nil
        candidates.removeAll()
        songs.removeAll()
        picker = RadioPicker()
        expansionTask?.cancel()
        expansionTask = nil
        endOfQueueTask?.cancel()
        endOfQueueTask = nil
        lastExpansionAt = .distantPast
    }

    // MARK: - Events from NowPlaying

    /// A queue song started playing: keep the buffer topped up.
    func noteTrackStarted() {
        ensureBuffer()
    }

    /// The queue ran out at EOF. Never let the radio go silent: refill, or
    /// wait for the background expansion, and only then give up.
    func continueAfterQueueEnd() {
        let nowPlaying = NowPlaying.shared
        ensureBuffer()
        if nowPlaying.hasNext {
            nowPlaying.playNext(automatic: true)
            return
        }
        endOfQueueTask?.cancel()
        let session = generation
        endOfQueueTask = Task {
            for _ in 0..<40 {
                try? await Task.sleep(for: .milliseconds(500))
                guard session == generation, isActive, !Task.isCancelled else { return }
                ensureBuffer()
                if nowPlaying.hasNext {
                    Log.player.info("RADIO_QUEUE_END recovered")
                    nowPlaying.playNext(automatic: true)
                    return
                }
            }
            guard session == generation else { return }
            Log.player.info("RADIO_QUEUE_END nothing left to play")
            nowPlaying.pauseAtEndOfQueue()
        }
    }

    // MARK: - Queue

    private func installQueue() {
        let nowPlaying = NowPlaying.shared
        guard nowPlaying.queueSongs.indices.contains(nowPlaying.queueIndex) else { return }
        let current = nowPlaying.queueSongs[nowPlaying.queueIndex]
        picker.artistHistory = [RadioKeys.artistKey(current)]
        picker.used = [RadioKeys.key(current)]
        let picks = pickSongs(RadioBufferPolicy.targetAhead)
        nowPlaying.queueSongs = [current] + picks
        nowPlaying.queueIndex = 0
        nowPlaying.queueDidChange()
        nowPlaying.persistQueueState()
        Log.player.info("RADIO_QUEUE installed picks=\(picks.count) pool=\(candidates.count)")
        expandIfNeeded()
    }

    /// Keeps 5–8 songs ahead. Local and instant: no network here.
    private func ensureBuffer() {
        guard isActive, !isPreparing else { return }
        let nowPlaying = NowPlaying.shared
        let ahead = max(nowPlaying.queueSongs.count - nowPlaying.queueIndex - 1, 0)
        let needed = RadioBufferPolicy.picksNeeded(ahead: ahead)
        if needed > 0 {
            // The listener may have reordered or removed songs: the artist
            // rule always looks at the real queue.
            picker.artistHistory = nowPlaying.queueSongs.map(RadioKeys.artistKey)
            picker.used.formUnion(nowPlaying.queueSongs.map(RadioKeys.key))
            let picks = pickSongs(needed)
            if !picks.isEmpty {
                nowPlaying.queueSongs.append(contentsOf: picks)
                nowPlaying.queueDidChange()
                nowPlaying.persistQueueState()
            }
        }
        expandIfNeeded()
    }

    private func pickSongs(_ count: Int) -> [SongItem] {
        var generator = SystemRandomNumberGenerator()
        return picker.pick(count, from: candidates, using: &generator).compactMap { songs[$0.key] }
    }

    // MARK: - Pool

    private func expandIfNeeded() {
        guard isActive, !isPreparing, expansionTask == nil, let builder else { return }
        let nowPlaying = NowPlaying.shared
        let ahead = max(nowPlaying.queueSongs.count - nowPlaying.queueIndex - 1, 0)
        guard RadioBufferPolicy.shouldExpand(
            unused: picker.unusedCount(in: candidates),
            ahead: ahead,
            secondsSinceLastExpansion: Date().timeIntervalSince(lastExpansionAt)
        ) else { return }
        guard let anchor = expansionAnchor() else { return }
        lastExpansionAt = Date()
        let session = generation
        expansionTask = Task {
            let pool = await builder.expand(around: anchor)
            guard session == generation, isActive else { return }
            expansionTask = nil
            absorb(pool)
            if !pool.isEmpty {
                ensureBuffer()
            }
        }
    }

    /// The song the pool grows around. Phase 1: the current song, so the
    /// station follows where the listener is now.
    private func expansionAnchor() -> SongItem? {
        let nowPlaying = NowPlaying.shared
        if nowPlaying.queueSongs.indices.contains(nowPlaying.queueIndex) {
            return nowPlaying.queueSongs[nowPlaying.queueIndex]
        }
        return seed
    }

    private func absorb(_ pool: RadioPool) {
        for candidate in pool.candidates where songs[candidate.key] == nil {
            candidates.append(candidate)
        }
        songs.merge(pool.songs) { current, _ in current }
    }

    private func isCurrent(_ seed: SongItem) -> Bool {
        let nowPlaying = NowPlaying.shared
        if nowPlaying.videoId == seed.videoId { return true }
        guard nowPlaying.queueSongs.indices.contains(nowPlaying.queueIndex) else { return false }
        let current = nowPlaying.queueSongs[nowPlaying.queueIndex]
        return current.videoId == seed.videoId || RadioKeys.key(current) == RadioKeys.key(seed)
    }
}

extension RadioTuning {
    /// Maps the "Customize Radio" style to the v2 controls.
    init(style: RadioStyle) {
        switch style {
        case .similar: self.init(discovery: .balanced, variety: .balanced)
        case .variety: self.init(discovery: .explore, variety: .varied)
        case .deepCuts: self.init(discovery: .explore, variety: .balanced)
        }
    }
}
