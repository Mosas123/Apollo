import Foundation
import Observation

/// A short message shown in the queue after the radio changed course.
struct RadioNotice: Equatable, Identifiable {
    let id: Int
    let message: String
    let canUndo: Bool
}

/// Owns a song radio from "Start radio" until another queue replaces it.
/// `NowPlaying` only reports events; every radio decision lives here.
///
/// The pool is built once per session. Picking the next songs is local and
/// instant, so the queue never waits on the network; the pool grows in the
/// background before it runs low. Likes and skips re-pick only the upcoming
/// songs, never the one playing.
@MainActor
@Observable
final class RadioSession {
    static let shared = RadioSession()

    private(set) var isActive = false
    /// True while the first pool is being built.
    private(set) var isPreparing = false
    private(set) var seedTitle: String?
    private(set) var tuning = RadioTuning()
    private(set) var notice: RadioNotice?
    /// True once the seed's energy is known: the Energy control can work.
    private(set) var hasEnergy = false

    private struct UndoSnapshot {
        let feedback: RadioFeedbackPolicy
        let upcoming: [SongItem]
    }

    private struct EnergyMeasurement: Sendable {
        let key: String
        let artist: String
        let value: Double?
        var genre: String?
    }

    /// Measured energies of one artist. The average only stands in for the
    /// artist's other songs when they agree: many artists (and albums) mix
    /// genres, and a salsa track must not inherit a reggaeton average.
    private struct ArtistEnergy {
        var sum: Double = 0
        var count = 0
        var lowest: Double = 1
        var highest: Double = 0

        static let maximumSpread = 0.2

        var estimate: Double? {
            guard count > 0, highest - lowest <= Self.maximumSpread else { return nil }
            return sum / Double(count)
        }

        mutating func add(_ value: Double) {
            sum += value
            count += 1
            lowest = min(lowest, value)
            highest = max(highest, value)
        }
    }

    @ObservationIgnored private var seed: SongItem?
    @ObservationIgnored private var builder: RadioPoolBuilder?
    @ObservationIgnored private var candidates: [RadioCandidate] = []
    @ObservationIgnored private var ringByKey: [String: RadioRing] = [:]
    @ObservationIgnored private var songs: [String: SongItem] = [:]
    @ObservationIgnored private var picker = RadioPicker()
    @ObservationIgnored private var feedback = RadioFeedbackPolicy()
    @ObservationIgnored private var undoSnapshot: UndoSnapshot?
    @ObservationIgnored private var generation = 0
    /// Bumped by every re-centre and undo, so a late re-centre never lands
    /// on top of an undo.
    @ObservationIgnored private var adjustmentID = 0
    @ObservationIgnored private var expansionTask: Task<Void, Never>?
    @ObservationIgnored private var endOfQueueTask: Task<Void, Never>?
    @ObservationIgnored private var noticeTask: Task<Void, Never>?
    @ObservationIgnored private var lastExpansionAt = Date.distantPast
    @ObservationIgnored private var seedEnergy: Double?
    @ObservationIgnored private var energyByKey: [String: Double] = [:]
    @ObservationIgnored private var genreByKey: [String: String] = [:]
    @ObservationIgnored private var artistEnergy: [String: ArtistEnergy] = [:]
    /// The first measurements re-check the opening songs once.
    @ObservationIgnored private var refinedOpening = false
    @ObservationIgnored private var measuredKeys = Set<String>()
    @ObservationIgnored private var energyTask: Task<Void, Never>?
    @ObservationIgnored private var lastEnergyRunAt = Date.distantPast

    private init() {}

    // MARK: - Lifecycle

    /// Starts a station for `seed`, which must already be the current song.
    /// `advanceWhenReady` plays the first radio song as soon as the queue is
    /// installed (autoplay after the last song of a regular queue).
    func start(seed: SongItem, advanceWhenReady: Bool = false) {
        stop()
        generation &+= 1
        let session = generation
        isActive = true
        isPreparing = true
        seedTitle = seed.title
        self.seed = seed
        tuning = RadioTuning()
        picker = RadioPicker(tuning: tuning)
        let builder = RadioPoolBuilder(seed: seed, allowExplicit: !ExplicitContentPolicy.hidesExplicit)
        self.builder = builder
        let useYouTube = SettingsStore.shared.radioYouTubeSignal
        Log.player.info("RADIO_START seed=\(seed.title) tuning=\(tuning.discovery.rawValue)/\(tuning.variety.rawValue)")

        // The seed's energy is the target "Same energy" keeps; it is looked
        // up while the pool is being built.
        Task {
            let genre = await RadioGenreProvider.shared.genre(for: seed, allowNetwork: true)
            guard session == generation, isActive, let genre else { return }
            genreByKey[RadioKeys.key(seed)] = genre
            picker.targetGenre = genre
            Log.player.info("RADIO_GENRE seed=\(genre)")
        }

        Task {
            let reading = await RadioEnergyProvider.shared.seedReading(for: seed)
            guard session == generation, isActive, let reading else { return }
            seedEnergy = reading.value
            record(EnergyMeasurement(
                key: RadioKeys.key(seed),
                artist: RadioKeys.artistKey(seed),
                value: reading.value
            ))
            hasEnergy = true
            applyEnergyTarget()
            let value = String(format: "%.2f", reading.value)
            Log.player.info("RADIO_ENERGY seed=\(value) source=\(reading.source.rawValue)")
        }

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
            if useYouTube {
                startYouTubeSignal(seed: seed, builder: builder)
            }
            if advanceWhenReady {
                let nowPlaying = NowPlaying.shared
                if nowPlaying.hasNext {
                    nowPlaying.playNext(automatic: true)
                } else {
                    nowPlaying.pauseAtEndOfQueue()
                }
            }
        }
    }

    /// Ends the session. Called whenever a regular queue replaces the radio.
    func stop() {
        guard isActive || builder != nil else { return }
        generation &+= 1
        adjustmentID &+= 1
        isActive = false
        isPreparing = false
        seedTitle = nil
        notice = nil
        hasEnergy = false
        seed = nil
        builder = nil
        candidates.removeAll()
        ringByKey.removeAll()
        songs.removeAll()
        picker = RadioPicker()
        feedback = RadioFeedbackPolicy()
        undoSnapshot = nil
        expansionTask?.cancel()
        expansionTask = nil
        endOfQueueTask?.cancel()
        endOfQueueTask = nil
        noticeTask?.cancel()
        noticeTask = nil
        lastExpansionAt = .distantPast
        seedEnergy = nil
        energyByKey.removeAll()
        genreByKey.removeAll()
        artistEnergy.removeAll()
        measuredKeys.removeAll()
        energyTask?.cancel()
        energyTask = nil
        lastEnergyRunAt = .distantPast
        refinedOpening = false
    }

    // MARK: - Events from NowPlaying

    /// A queue song started playing: keep the buffer topped up.
    func noteTrackStarted() {
        ensureBuffer()
    }

    /// The listener skipped `song` after `seconds` of playback. Called
    /// before the queue advances, so the very next song is kept.
    func noteSkip(_ song: SongItem, at seconds: TimeInterval) {
        guard isActive, !isPreparing else { return }
        let before = feedback
        let decision = feedback.skipped(
            key: RadioKeys.key(song),
            artist: RadioKeys.artistKey(song),
            at: seconds
        )
        Log.player.info(
            "RADIO_FEEDBACK skip artist=\(RadioKeys.artistKey(song)) at=\(seconds.isFinite ? Int(seconds) : -1)s "
                + "rebuild=\(decision.rebuildUpcoming) recenter=\(decision.recenter)"
        )
        apply(decision, before: before)
    }

    func noteLike(_ song: SongItem) {
        guard isActive, !isPreparing else { return }
        let before = feedback
        let decision = feedback.liked(key: RadioKeys.key(song), artist: RadioKeys.artistKey(song))
        songs[RadioKeys.key(song)] = songs[RadioKeys.key(song)] ?? song
        Log.player.info("RADIO_FEEDBACK like artist=\(RadioKeys.artistKey(song))")
        apply(decision, before: before)
    }

    func noteCompleted(_ song: SongItem) {
        guard isActive else { return }
        feedback.completed(key: RadioKeys.key(song))
        songs[RadioKeys.key(song)] = songs[RadioKeys.key(song)] ?? song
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

    // MARK: - Controls

    func setDiscovery(_ discovery: RadioDiscovery) {
        updateTuning { $0.discovery = discovery }
    }

    func setVariety(_ variety: RadioVariety) {
        updateTuning { $0.variety = variety }
    }

    func setEnergy(_ energy: RadioEnergyShift) {
        guard hasEnergy else { return }
        updateTuning { $0.energy = energy }
    }

    /// Re-picks only the upcoming radio songs with the new controls. Local and
    /// instant: the pool is already in memory.
    private func updateTuning(_ change: (inout RadioTuning) -> Void) {
        guard isActive else { return }
        var next = tuning
        change(&next)
        guard next != tuning else { return }
        tuning = next
        picker.tuning = next
        applyEnergyTarget()
        Log.player.info(
            "RADIO_TUNING discovery=\(next.discovery.rawValue) variety=\(next.variety.rawValue) "
                + "energy=\(next.energy.rawValue)"
        )
        guard !isPreparing else { return }
        rebuildUpcoming()
    }

    // MARK: - Feedback

    private func apply(_ decision: RadioFeedbackDecision, before: RadioFeedbackPolicy) {
        if decision.recenter {
            recenter(on: decision.recenterKey, before: before)
            return
        }
        if let key = decision.expandAroundKey,
           let anchor = song(forKey: key),
           Date().timeIntervalSince(lastExpansionAt) >= 10 {
            startExpansion(around: anchor)
        }
        if decision.rebuildUpcoming {
            rebuildUpcoming()
        }
    }

    /// Three early skips in a row: steer the next songs back to the
    /// neighbourhood of the last song that worked, with an undo.
    private func recenter(on key: String?, before: RadioFeedbackPolicy) {
        guard let builder, let anchor = key.flatMap({ song(forKey: $0) }) ?? seed else { return }
        undoSnapshot = UndoSnapshot(feedback: before, upcoming: upcomingAfterNext())
        adjustmentID &+= 1
        let adjustment = adjustmentID
        let session = generation
        showNotice(String(localized: "Back to the vibe of “\(anchor.title)”"), canUndo: true)
        Log.player.info("RADIO_FEEDBACK recenter on=\(anchor.title)")

        Task {
            let (pool, artists) = await builder.neighborhood(of: anchor)
            guard session == generation, isActive, adjustment == adjustmentID else { return }
            absorb(pool)
            picker.focus = artists
            picker.focusRemaining = RadioBufferPolicy.targetAhead
            rebuildUpcoming()
        }
    }

    /// Restores the feedback and the upcoming songs from before the last
    /// re-centre.
    func undoLastAdjustment() {
        guard isActive, let snapshot = undoSnapshot else { return }
        undoSnapshot = nil
        adjustmentID &+= 1
        notice = nil
        noticeTask?.cancel()
        feedback = snapshot.feedback
        picker.focus = []
        picker.focusRemaining = 0
        rebuildUpcoming(restoring: snapshot.upcoming)
        Log.player.info("RADIO_FEEDBACK undo")
    }

    private func showNotice(_ message: String, canUndo: Bool) {
        let notice = RadioNotice(id: adjustmentID, message: message, canUndo: canUndo)
        self.notice = notice
        noticeTask?.cancel()
        noticeTask = Task {
            try? await Task.sleep(for: .seconds(8))
            guard !Task.isCancelled, self.notice?.id == notice.id else { return }
            self.notice = nil
            self.undoSnapshot = nil
        }
    }

    // MARK: - Queue

    private func installQueue() {
        let nowPlaying = NowPlaying.shared
        guard nowPlaying.queueSongs.indices.contains(nowPlaying.queueIndex) else { return }
        let current = nowPlaying.queueSongs[nowPlaying.queueIndex]
        picker.artistHistory = [RadioKeys.artistKey(current)]
        picker.used = [RadioKeys.key(current)]
        picker.lastEnergy = energy(key: RadioKeys.key(current), artist: RadioKeys.artistKey(current))
        let picks = pickSongs(RadioBufferPolicy.targetAhead)
        nowPlaying.adoptRadioQueue([current] + picks)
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
            syncPicker(with: nowPlaying.queueSongs)
            let picks = pickSongs(needed)
            if !picks.isEmpty {
                nowPlaying.queueSongs.append(contentsOf: picks)
                nowPlaying.queueDidChange()
                nowPlaying.persistQueueState()
            }
        }
        expandIfNeeded()
        measureEnergyIfNeeded()
    }

    /// Re-picks the radio songs after the next one. Songs the listener added
    /// themselves stay in place; the next song stays because it may already
    /// be preloaded. `restoring` puts back a previous upcoming list (undo).
    private func rebuildUpcoming(restoring saved: [SongItem]? = nil) {
        let nowPlaying = NowPlaying.shared
        guard nowPlaying.queueSongs.indices.contains(nowPlaying.queueIndex) else { return }
        let firstUpcoming = nowPlaying.queueIndex + 1
        let history = Array(nowPlaying.queueSongs[..<firstUpcoming])
        let upcoming = Array(nowPlaying.queueSongs[firstUpcoming...])
        var rebuilt = history + upcoming.prefix(1)
        for song in upcoming.dropFirst() {
            let key = RadioKeys.key(song)
            if let ring = ringByKey[key] {
                picker.release(key, ring: ring)
            } else {
                rebuilt.append(song)
            }
        }
        if let saved {
            var present = Set(rebuilt.map(RadioKeys.key))
            for song in saved {
                let key = RadioKeys.key(song)
                guard present.insert(key).inserted else { continue }
                rebuilt.append(song)
                picker.used.insert(key)
            }
        }
        nowPlaying.queueSongs = rebuilt
        nowPlaying.queueDidChange()
        nowPlaying.persistQueueState()
        ensureBuffer()
    }

    private func upcomingAfterNext() -> [SongItem] {
        let nowPlaying = NowPlaying.shared
        let start = nowPlaying.queueIndex + 2
        guard start < nowPlaying.queueSongs.count else { return [] }
        return Array(nowPlaying.queueSongs[start...])
    }

    /// The artist rule always looks at the real queue: the listener may have
    /// reordered or removed songs.
    private func syncPicker(with queue: [SongItem]) {
        picker.artistHistory = queue.map(RadioKeys.artistKey)
        picker.used.formUnion(queue.map(RadioKeys.key))
        picker.lastEnergy = queue.last.flatMap { energy(key: RadioKeys.key($0), artist: RadioKeys.artistKey($0)) }
    }

    private func pickSongs(_ count: Int) -> [SongItem] {
        var generator = SystemRandomNumberGenerator()
        return picker.pick(count, from: weightedPool(), using: &generator).compactMap { songs[$0.key] }
    }

    /// The pool as feedback sees it: removed artists are gone, liked and
    /// skipped artists carry their session weight.
    private func weightedPool() -> [RadioCandidate] {
        candidates.compactMap { candidate in
            guard !feedback.isRemoved(candidate.artistKey) else { return nil }
            var weighted = candidate
            weighted.weight = feedback.weight(for: candidate.artistKey)
            weighted.energy = energy(key: candidate.key, artist: candidate.artistKey)
            weighted.genre = genreByKey[candidate.key]
            return weighted
        }
    }

    // MARK: - Energy

    private func applyEnergyTarget() {
        picker.targetEnergy = seedEnergy.map { RadioEnergyPolicy.target(seed: $0, shift: tuning.energy) }
    }

    /// A song's measured energy, or its artist's average as an estimate.
    private func energy(key: String, artist: String) -> Double? {
        if let measured = energyByKey[key] { return measured }
        return artistEnergy[artist]?.estimate
    }

    private func record(_ measurement: EnergyMeasurement) {
        measuredKeys.insert(measurement.key)
        if let genre = measurement.genre {
            genreByKey[measurement.key] = genre
        }
        guard let value = measurement.value else { return }
        energyByKey[measurement.key] = value
        guard !measurement.artist.isEmpty else { return }
        artistEnergy[measurement.artist, default: ArtistEnergy()].add(value)
    }

    /// Measures, in the background and a few at a time, the next songs of
    /// the queue and one song per artist of the pool. The artist averages
    /// cover the rest of the pool.
    private static let genreLookupsPerRun = 3

    private func measureEnergyIfNeeded() {
        guard isActive, !isPreparing, energyTask == nil,
              Date().timeIntervalSince(lastEnergyRunAt) >= 15 else { return }
        let backlog = energyBacklog(limit: 18)
        guard !backlog.isEmpty else { return }
        lastEnergyRunAt = Date()
        let session = generation
        energyTask = Task {
            var start = 0
            while start < backlog.count {
                let chunk = Array(backlog[start..<min(start + 3, backlog.count)])
                // Apple's catalogue is rate limited: only the first songs of
                // each run may look a genre up; the rest read the cache.
                let genreLookups = start < Self.genreLookupsPerRun
                start += 3
                let results = await withTaskGroup(of: EnergyMeasurement.self) { group in
                    for song in chunk {
                        group.addTask {
                            let reading = await RadioEnergyProvider.shared.reading(for: song)
                            let genre = await RadioGenreProvider.shared.genre(for: song, allowNetwork: genreLookups)
                            return EnergyMeasurement(
                                key: RadioKeys.key(song),
                                artist: RadioKeys.artistKey(song),
                                value: reading?.value,
                                genre: genre
                            )
                        }
                    }
                    var collected: [EnergyMeasurement] = []
                    for await result in group {
                        collected.append(result)
                    }
                    return collected
                }
                guard session == generation, isActive, !Task.isCancelled else { return }
                for result in results {
                    record(result)
                }
            }
            energyTask = nil
            Log.player.info("RADIO_ENERGY measured=\(energyByKey.count) artists=\(artistEnergy.count)")
            refineOpeningIfNeeded()
        }
    }

    /// The opening songs were picked before any energy was known. Once the
    /// first measurements land, re-pick the upcoming songs a single time if
    /// one of them turned out far from the seed (a reggaeton album mate after
    /// a salsa seed, for example).
    private func refineOpeningIfNeeded() {
        guard !refinedOpening, picker.targetEnergy != nil || picker.targetGenre != nil else { return }
        refinedOpening = true
        let off = upcomingAfterNext().contains { song in
            let key = RadioKeys.key(song)
            let value = energy(key: key, artist: RadioKeys.artistKey(song))
            let energyOff = RadioEnergyPolicy.penalty(energy: value, target: picker.targetEnergy) > 0
            let genreOff = RadioGenrePolicy.matches(genreByKey[key], picker.targetGenre) == false
            return energyOff || genreOff
        }
        guard off else { return }
        Log.player.info("RADIO_ENERGY refining the opening songs")
        rebuildUpcoming()
    }

    private func energyBacklog(limit: Int) -> [SongItem] {
        var result: [SongItem] = []
        var seen = measuredKeys
        let nowPlaying = NowPlaying.shared
        if nowPlaying.queueSongs.indices.contains(nowPlaying.queueIndex) {
            for song in nowPlaying.queueSongs.dropFirst(nowPlaying.queueIndex).prefix(11) {
                guard seen.insert(RadioKeys.key(song)).inserted else { continue }
                result.append(song)
            }
        }
        // The seed's own artist and album first: they are the most likely to
        // hide songs of another genre.
        if let seed {
            let seedArtist = RadioKeys.artistKey(seed)
            let seedAlbum = seed.album.flatMap { $0.isEmpty ? nil : $0 }
            let close = candidates
                .filter { candidate in
                    candidate.artistKey == seedArtist
                        || (seedAlbum != nil && songs[candidate.key]?.album == seedAlbum)
                }
                .sorted { $0.vibe > $1.vibe }
            for candidate in close.prefix(8) where result.count < limit {
                guard let song = songs[candidate.key], seen.insert(candidate.key).inserted else { continue }
                result.append(song)
            }
        }
        var artists = Set(artistEnergy.keys)
        for candidate in candidates.sorted(by: { $0.vibe > $1.vibe }) {
            guard result.count < limit else { break }
            guard !candidate.artistKey.isEmpty,
                  !artists.contains(candidate.artistKey),
                  !seen.contains(candidate.key),
                  let song = songs[candidate.key] else { continue }
            artists.insert(candidate.artistKey)
            seen.insert(candidate.key)
            result.append(song)
        }
        return Array(result.prefix(limit))
    }

    // MARK: - Pool

    private func expandIfNeeded() {
        guard isActive, !isPreparing, expansionTask == nil else { return }
        let nowPlaying = NowPlaying.shared
        let ahead = max(nowPlaying.queueSongs.count - nowPlaying.queueIndex - 1, 0)
        guard RadioBufferPolicy.shouldExpand(
            unused: picker.unusedCount(in: weightedPool()),
            ahead: ahead,
            secondsSinceLastExpansion: Date().timeIntervalSince(lastExpansionAt)
        ), let anchor = expansionAnchor() else { return }
        startExpansion(around: anchor)
    }

    private func startExpansion(around anchor: SongItem) {
        guard isActive, !isPreparing, expansionTask == nil, let builder else { return }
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

    /// The song the pool grows around: the last one the listener liked or
    /// finished, otherwise the one playing now.
    private func expansionAnchor() -> SongItem? {
        if let key = feedback.lastGoodKey, let liked = song(forKey: key) {
            return liked
        }
        let nowPlaying = NowPlaying.shared
        if nowPlaying.queueSongs.indices.contains(nowPlaying.queueIndex) {
            return nowPlaying.queueSongs[nowPlaying.queueIndex]
        }
        return seed
    }

    private func song(forKey key: String) -> SongItem? {
        if let song = songs[key] { return song }
        if let seed, RadioKeys.key(seed) == key { return seed }
        return NowPlaying.shared.queueSongs.first { RadioKeys.key($0) == key }
    }

    private func absorb(_ pool: RadioPool) {
        for candidate in pool.candidates where songs[candidate.key] == nil {
            candidates.append(candidate)
            ringByKey[candidate.key] = candidate.ring
        }
        songs.merge(pool.songs) { current, _ in current }
        if !pool.coListenedKeys.isEmpty {
            for index in candidates.indices where pool.coListenedKeys.contains(candidates[index].key) {
                candidates[index].coListened = true
            }
        }
    }

    // MARK: - YouTube co-listening (names only)

    /// Asks YouTube Music which songs its listeners play together with the
    /// seed, then re-picks the upcoming songs once with that knowledge.
    private func startYouTubeSignal(seed: SongItem, builder: RadioPoolBuilder) {
        let session = generation
        Task {
            // A Spotify seed gets its YouTube carrier while it starts playing.
            var videoID: String?
            for _ in 0..<12 {
                guard session == generation, isActive else { return }
                if let id = youTubeVideoID(for: seed) {
                    videoID = id
                    break
                }
                try? await Task.sleep(for: .seconds(1))
            }
            guard let videoID else {
                Log.player.info("RADIO_YOUTUBE skipped: the seed has no YouTube id")
                return
            }
            let pool = await builder.youTubeNeighbours(videoID: videoID)
            guard session == generation, isActive,
                  !pool.isEmpty || !pool.coListenedKeys.isEmpty else { return }
            absorb(pool)
            rebuildUpcoming()
        }
    }

    private func youTubeVideoID(for seed: SongItem) -> String? {
        if MusicPlaybackIdentity.isYouTube(seed.videoId) { return seed.videoId }
        guard isCurrent(seed), let playing = NowPlaying.shared.videoId,
              MusicPlaybackIdentity.isYouTube(playing) else { return nil }
        return playing
    }

    private func isCurrent(_ seed: SongItem) -> Bool {
        let nowPlaying = NowPlaying.shared
        if nowPlaying.videoId == seed.videoId { return true }
        guard nowPlaying.queueSongs.indices.contains(nowPlaying.queueIndex) else { return false }
        let current = nowPlaying.queueSongs[nowPlaying.queueIndex]
        return current.videoId == seed.videoId || RadioKeys.key(current) == RadioKeys.key(seed)
    }
}
