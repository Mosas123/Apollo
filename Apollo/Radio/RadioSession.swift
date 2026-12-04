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
    /// Whether the Energy control has a reference to work from: the seed's
    /// own energy, or its measured neighbours when no source knows the seed.
    private(set) var energyStatus: RadioEnergyStatus = .measuring
    /// Started by "Autoplay similar" at the end of a regular queue.
    private(set) var isAutoplay = false
    var hasEnergy: Bool { energyStatus == .ready }

    private struct UndoSnapshot {
        let feedback: RadioFeedbackPolicy
        let upcoming: [SongItem]
    }

    private struct EnergyMeasurement: Sendable {
        let key: String
        let artist: String
        let value: Double?
        var bpm: Double?
        var source: RadioEnergySource?
        var detail: String?
        var sound: [String: Double]?
        /// Its sound was asked for (a preview), heard or not.
        var triedSound = false
        var genre: String?
        var subgenre: String?
        var genreSources: [String] = []
        var language: String?
        /// Apple was asked about the song itself (one of the next songs).
        var askedApple = false
    }

    /// Measured energies of one artist. The average only stands in for the
    /// artist's other songs when they agree: many artists (and albums) mix
    /// genres, and a salsa track must not inherit a reggaeton average.
    private struct ArtistEnergy {
        var sum: Double = 0
        var samples = 0
        var lowest: Double = 1
        var highest: Double = 0

        static let maximumSpread = 0.2

        var estimate: Double? {
            guard samples > 0, highest - lowest <= Self.maximumSpread else { return nil }
            return sum / Double(samples)
        }

        mutating func add(_ value: Double) {
            sum += value
            samples += 1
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
    /// The seed's energy from a measurement (tempo and gain, or analysis),
    /// not a guess from tags or neighbours.
    @ObservationIgnored private var measuredSeedEnergy: Double?
    /// The seed's own energy lookup finished (with or without an answer).
    @ObservationIgnored private var seedLookupDone = false
    /// The main seed doesn't sound like its artist (a salsa song by a
    /// reggaeton artist): its own YouTube mix may bring new artists.
    @ObservationIgnored private var seedIsOutlier = false
    /// The seed's genre is what hearing it says (its preview, the whole
    /// song in an earlier radio, or the song as it plays), not only what
    /// catalogues say.
    @ObservationIgnored private var seedGenreHeard = false
    /// The seed's energy came from hearing it (its preview, or the whole
    /// song in an earlier radio). A partial hearing of an intro then never
    /// replaces it.
    @ObservationIgnored private var seedEnergyHeard = false
    /// MusicBrainz knew the seed artist's genres, so `seedIsOutlier` was
    /// judged against them; otherwise the artist's own songs stand in.
    @ObservationIgnored private var seedArtistKnown = false
    @ObservationIgnored private var artistCheckStarted = false
    @ObservationIgnored private var youTubeRun = 0
    /// Subgenres the genre sources named, by song key.
    @ObservationIgnored private var subgenreByKey: [String: String] = [:]
    /// Subgenres each artist's MusicBrainz tags name, by artist key, and
    /// the artists already asked.
    @ObservationIgnored private var artistSubgenres: [String: [String]] = [:]
    @ObservationIgnored private var artistSubgenresAsked = Set<String>()
    /// The genre the artist's own songs said the seed doesn't fit with:
    /// hearing it again keeps that verdict.
    @ObservationIgnored private var outlierByArtistSongs: String?
    @ObservationIgnored private var energyByKey: [String: Double] = [:]
    /// With the audio model on, energies come from each song's sound (its
    /// preview: moods and measures), never from tempo: the two scales differ
    /// (a 95 BPM reggaeton reads as calm by tempo).
    @ObservationIgnored private var soundScale = false
    /// Songs whose sound was asked for (heard or not), and what each gave.
    @ObservationIgnored private var soundTriedKeys = Set<String>()
    @ObservationIgnored private var bpmByKey: [String: Double] = [:]
    @ObservationIgnored private var energySourceByKey: [String: RadioEnergySource] = [:]
    @ObservationIgnored private var energyDetailByKey: [String: String] = [:]
    /// What each heard song sounded like (its strongest styles).
    @ObservationIgnored private var soundByKey: [String: [String: Double]] = [:]
    @ObservationIgnored private var genreByKey: [String: String] = [:]
    /// The pool's songs with a precise genre of their own, by artist (key →
    /// family), and every pool song's artists: what an artist's songs with
    /// no genre most likely are. Rebuilt before picks, queue checks and the
    /// report.
    @ObservationIgnored private var knownSongsByArtist: [String: [String: String]] = [:]
    @ObservationIgnored private var artistKeysByKey: [String: [String]] = [:]
    @ObservationIgnored private var languageByKey: [String: String] = [:]
    @ObservationIgnored private var longTermMemory = RadioMemorySnapshot()
    /// Playlist radio: the other seeds (never picked) and how many seeds'
    /// pools share each artist.
    @ObservationIgnored private var extraSeedKeys = Set<String>()
    @ObservationIgnored private var seedArtistHits: [String: Int] = [:]
    @ObservationIgnored private var artistEnergy: [String: ArtistEnergy] = [:]
    /// The first measurements re-check the opening songs once.
    @ObservationIgnored private var refinedOpening = false

    // Long sessions (roadmap phase 5).
    @ObservationIgnored private var sessionStartedAt = Date()
    @ObservationIgnored private var lastInteractionAt = Date()
    @ObservationIgnored private var tracksSinceAnchor = 0
    @ObservationIgnored private var anchorKey: String?
    /// Hops from the seed of every pooled song; anchors stay within reach.
    @ObservationIgnored private var depthByKey: [String: Int] = [:]
    /// Liked or finished songs, oldest first: candidates to anchor on.
    @ObservationIgnored private var goodSongs: [String] = []
    @ObservationIgnored private var artistPlays: [RadioArtistPlay] = []
    @ObservationIgnored private var lastNotedKey: String?
    @ObservationIgnored private var measuredKeys = Set<String>()
    /// Upcoming songs Apple was asked about as one of the next songs.
    @ObservationIgnored private var appleAskedKeys = Set<String>()
    @ObservationIgnored private var energyTask: Task<Void, Never>?
    @ObservationIgnored private var lastEnergyRunAt = Date.distantPast

    // Diagnostics (roadmap phase 7): counters, recent events, and the
    // picture of the last session once it ends.
    private struct Stats {
        var likes = 0
        var earlySkips = 0
        var lateSkips = 0
        var completed = 0
        var recenters = 0
        var reanchors = 0
        var expansions = 0
        var played = 0
        var youTube = RadioYouTubeState.off
        var energyOrigin: String?
        /// Where the target genre came from: the seed's sources or its
        /// artist's songs.
        var genreOrigin: String?
        /// Songs each genre source helped to classify.
        var genreSources: [String: Int] = [:]
        /// What every genre source said about the main seed.
        var seedGenreVotes: String?
        /// What the audio model heard in the main seed, or why it didn't listen.
        var seedSound: String?
        var seedSoundDetails: String?
        /// Hearing the seed as it plays through ApoloEngine.
        var liveListening: String?
        /// Songs of the heard style added when the seed doesn't sound like its artist.
        var styleFill: String?
        /// Radio picks that left the queue once measured: a genre jump, or
        /// an energy far from the target.
        var droppedOnceMeasured = 0
        var droppedForEnergy = 0
        var events: [RadioDiagnosticEvent] = []
    }

    @ObservationIgnored private var stats = Stats()
    /// What the brain suggested for this radio (B3).
    @ObservationIgnored private var brainPlan = RadioBrainPlan.neutral
    /// The listener changed a control: their choice wins over the brain's.
    @ObservationIgnored private var tunedByListener = false
    /// Songs other shelves offered today or that played today (B4a): they
    /// can still play, but later.
    @ObservationIgnored private var tiredKeys = Set<String>()
    @ObservationIgnored private var tiredByKey: [String: Bool] = [:]
    @ObservationIgnored private var lastSession: RadioDiagnosticsInput?
    /// The songs this radio opened with (the lead-in), for the brain.
    @ObservationIgnored private var openingKeys = Set<String>()

    private init() {}

    /// Logs a radio decision and keeps it for the diagnostics screen.
    private func trace(_ message: String) {
        Log.player.info(message)
        let second = max(Int(Date().timeIntervalSince(sessionStartedAt)), 0)
        stats.events.append(RadioDiagnosticEvent(second: second, message: message))
        if stats.events.count > RadioDiagnostics.eventLimit {
            stats.events.removeFirst(stats.events.count - RadioDiagnostics.eventLimit)
        }
    }

    // MARK: - Brain

    /// What the radio knows about `song` when the brain records a signal:
    /// its ring, whether it opened the radio, and the energy jump from the
    /// song before it in the queue (when both are known).
    struct SignalContext {
        var ring: Int?
        var inOpening = false
        var energyJump: Double?
    }

    func signalContext(for song: SongItem) -> SignalContext {
        let key = RadioKeys.key(song)
        var context = SignalContext(ring: ringByKey[key]?.rawValue, inOpening: openingKeys.contains(key))
        let queue = NowPlaying.shared.queueSongs
        if let index = queue.firstIndex(where: { RadioKeys.key($0) == key }), index > 0 {
            let previous = queue[index - 1]
            if let before = energy(key: RadioKeys.key(previous), artist: RadioKeys.artistKey(previous)),
               let now = energy(key: key, artist: RadioKeys.artistKey(song)) {
                context.energyJump = abs(now - before)
            }
        }
        return context
    }

    // MARK: - Diagnostics

    /// What the radio is doing now, or how the last one went once it ended.
    func diagnostics() -> RadioDiagnostics {
        if isActive { return RadioDiagnostics(diagnosticsInput(endedAt: nil)) }
        guard var last = lastSession else { return RadioDiagnostics(RadioDiagnosticsInput()) }
        last.now = Date()
        return RadioDiagnostics(last)
    }

    private func diagnosticsInput(endedAt: Date?) -> RadioDiagnosticsInput {
        let now = Date()
        refreshArtistSongs()
        var input = RadioDiagnosticsInput()
        input.isActive = isActive && endedAt == nil
        input.seedTitle = seedTitle
        input.seedArtist = extraSeedKeys.isEmpty ? seed?.artists.first?.name : nil
        input.extraSeeds = extraSeedKeys.count
        input.startedAt = sessionStartedAt
        input.endedAt = endedAt
        input.now = now
        input.passive = RadioLongSessionPolicy.isPassive(lastInteraction: lastInteractionAt, now: now)
        input.tuning = tuning
        input.brainPlan = brainPlan.summary

        var byRing = [0, 0, 0]
        for candidate in candidates {
            byRing[candidate.ring.rawValue] += 1
        }
        input.poolByRing = byRing
        input.unused = picker.unusedCount(in: candidates)
        input.expansions = stats.expansions
        input.youTube = stats.youTube
        input.picksByRing = picker.ringCounts
        // The picker mirrors the radio queue (synced on every refill).
        input.queueArtists = picker.artistHistory
        input.played = stats.played
        if let seed, let opened = longTermMemory.openings[RadioKeys.key(seed)] {
            input.heldBack = candidates.filter { candidate in
                RadioMemoryPolicy.openingFactor(openedAt: opened[candidate.key], now: now) < 1
            }.count
        }

        input.likes = stats.likes
        input.earlySkips = stats.earlySkips
        input.lateSkips = stats.lateSkips
        input.completed = stats.completed
        input.recenters = stats.recenters
        input.reanchors = stats.reanchors
        input.removedArtists = Array(feedback.removedArtists)
        input.artistWeights = feedback.artistWeights
        input.lastAllowed = picker.lastAllowed
        input.genreEnergyTolerance = picker.genreEnergyTolerance
        input.genreOutsideShare = picker.genreOutsideShare
        input.lastKeptOutByGenre = picker.lastKeptOutByGenre
        for candidate in candidates {
            switch RadioGenreFamilies.classify(genreByKey[candidate.key]) {
            case nil: input.poolUnknownGenres += 1
            case let family? where family.isCoarse: input.poolUmbrellaGenres += 1
            default: input.poolPreciseGenres += 1
            }
        }

        input.energyStatus = energyStatus
        input.energyOrigin = stats.energyOrigin
        input.referenceEnergy = seedEnergy
        input.targetEnergy = picker.targetEnergy
        input.measured = energyByKey.count
        let nowPlaying = NowPlaying.shared
        if input.isActive, nowPlaying.queueIndex + 1 < nowPlaying.queueSongs.count {
            let upcoming = nowPlaying.queueSongs[(nowPlaying.queueIndex + 1)...]
            input.upcoming = upcoming.count
            input.upcomingWithEnergy = upcoming.filter { song in
                energy(key: RadioKeys.key(song), artist: RadioKeys.artistKey(song)) != nil
            }.count
            input.upcomingSound = upcoming.prefix(8).map { soundLine($0) }
            let shown = nowPlaying.queueSongs[nowPlaying.queueIndex...].prefix(9).map(RadioKeys.key)
            input.queueGenres = shown.map { genreByKey[$0] }
            input.upcomingSubgenres = upcoming.prefix(8).map { song in
                subgenre(key: RadioKeys.key(song), artist: RadioKeys.artistKey(song))
            }
            input.queueSoundProfiles = shown.filter { soundByKey[$0] != nil }.count
        }
        input.targetSubgenre = picker.targetSubgenre
        input.subgenresKnown = candidates.filter { subgenre(key: $0.key, artist: $0.artistKey) != nil }.count
        input.artistsTagged = artistSubgenres.count
        input.energyScale = soundScale
            ? "sound (moods + measures; queue previews always, the rest of the pool off cellular)"
            : "tempo (Deezer)"

        input.targetGenre = picker.targetGenre
        input.genreOrigin = stats.genreOrigin
        input.seedGenreVotes = stats.seedGenreVotes
        input.seedSound = stats.seedSound
        input.seedSoundDetails = stats.seedSoundDetails
        input.styleFill = stats.styleFill
        input.droppedOnceMeasured = stats.droppedOnceMeasured
        input.droppedForEnergy = stats.droppedForEnergy
        input.liveListening = stats.liveListening
        input.genreSources = stats.genreSources
        input.targetLanguage = picker.targetLanguage
        input.genresKnown = genreByKey.count
        input.languagesKnown = languageByKey.count
        input.rememberedArtists = longTermMemory.artists.count
        input.events = stats.events
        return input
    }

    /// "Caile — Bryant Myers: 0.82 · 96 BPM (preview)", or how its energy
    /// is only estimated.
    private func soundLine(_ song: SongItem) -> String {
        let key = RadioKeys.key(song)
        let name = song.title + " — " + (song.artists.first?.name ?? "?")
        let genre = " · " + genreNote(key: key, artist: RadioKeys.artistKey(song))
        guard let value = energyByKey[key] else {
            if let estimate = artistEnergy[RadioKeys.artistKey(song)]?.estimate {
                return name + ": ~" + String(format: "%.2f", estimate) + " (artist estimate)" + genre
            }
            let pending = soundScale && !soundTriedKeys.contains(key)
            return name + (pending ? ": not heard yet" : ": no energy") + genre
        }
        var line = name + ": " + String(format: "%.2f", value)
        let source = energySourceByKey[key]?.rawValue ?? "?"
        if let detail = energyDetailByKey[key] {
            line += " (\(source): \(detail))"
        } else {
            if let bpm = bpmByKey[key] { line += " · \(Int(bpm.rounded())) BPM" }
            line += " (\(source))"
        }
        return line + genre
    }

    /// What the station's rules see for a song, for the report: its genre
    /// and subgenre, and which ones came from the artist's MusicBrainz tags
    /// ("tropical (artist; song latin) · bachata (artist)").
    private func genreNote(key: String, artist: String) -> String {
        let own = genreByKey[key]
        let used = genre(key: key, artist: artist)
        var note = used ?? "genre ?"
        if used != own {
            let how = used == tagFamily(key: key, artist: artist) ? "artist tags" : "artist's songs"
            note += " (\(how); song \(own ?? "?"))"
        }
        guard let found = subgenre(key: key, artist: artist) else { return note }
        let from: String
        if found == subgenreByKey[key] {
            from = "song"
        } else if found == RadioSubgenres.subgenre(fromSound: soundByKey[key], family: own) {
            from = "sound"
        } else {
            from = "artist"
        }
        return note + " · \(found) (\(from))"
    }

    // MARK: - Lifecycle

    /// Starts a station for `seed`, which must already be the current song.
    /// `extraSeeds` turn it into a radio from several songs (a playlist):
    /// their pools are merged and the targets (energy, genre, language) are
    /// what the seeds share. `advanceWhenReady` plays the first radio song as
    /// soon as the queue is installed (autoplay after a regular queue).
    func start(
        seed: SongItem,
        extraSeeds: [SongItem] = [],
        title: String? = nil,
        advanceWhenReady: Bool = false
    ) {
        stop()
        generation &+= 1
        let session = generation
        isActive = true
        // Decided once per station, so one scale holds for all its songs.
        soundScale = SettingsStore.shared.radioAudioStyle
        isPreparing = true
        seedTitle = title ?? seed.title
        self.seed = seed
        isAutoplay = advanceWhenReady
        extraSeedKeys = Set(extraSeeds.map(RadioKeys.key))
        tuning = RadioTuning()
        picker = RadioPicker(tuning: tuning)
        feedback.protectedArtist = RadioKeys.artistKey(seed)
        brainPlan = .neutral
        tunedByListener = false
        tiredKeys = []
        tiredByKey = [:]
        let shelf: BrainShelf = advanceWhenReady ? .autoplay : .radio
        sessionStartedAt = Date()
        lastInteractionAt = Date()
        let allowExplicit = !ExplicitContentPolicy.hidesExplicit
        let builder = RadioPoolBuilder(seed: seed, allowExplicit: allowExplicit)
        self.builder = builder
        let useYouTube = SettingsStore.shared.radioYouTubeSignal
        trace(
            "RADIO_START seed=\(seed.title) extraSeeds=\(extraSeeds.count) "
                + "tuning=\(tuning.discovery.rawValue)/\(tuning.variety.rawValue)"
        )

        // Long-term memory from earlier sessions (local only).
        Task {
            let remembered = await RadioMemoryStore.shared.load()
            guard session == generation, isActive else { return }
            longTermMemory = remembered
        }

        // What the seeds sound like (energy, genre, language) sets the
        // targets; it is looked up while the pool is being built.
        Task {
            let profiles = await Self.seedProfiles([seed] + extraSeeds)
            guard session == generation, isActive else { return }
            applySeedProfiles(profiles)
            await adoptPreviewHearing(of: seed, session: session)
            refreshTargetSubgenre()
            await checkSeedAgainstArtist(session: session)
        }

        Task {
            async let primaryPool = builder.build()
            // What the brain learned about this listener at this moment; it
            // is ready long before the pool.
            async let plan = Self.brainPlan()
            async let tired = BrainFatigueStore.shared.tiredKeys(for: shelf)
            let extraPools = await Self.quickPools(for: extraSeeds, allowExplicit: allowExplicit)
            let pool = await primaryPool
            let brain = await plan
            let tiredToday = await tired
            guard session == generation, isActive else { return }
            isPreparing = false
            // The listener moved on while the station was being built.
            guard isCurrent(seed) else {
                trace("RADIO_START dropped: seed is no longer current")
                stop()
                return
            }
            applyBrainPlan(brain)
            tiredKeys = tiredToday
            absorb(pool)
            for extra in extraPools {
                absorb(extra)
            }
            if !extraSeeds.isEmpty {
                countSeedConsensus([pool] + extraPools)
                for extra in extraSeeds {
                    songs[RadioKeys.key(extra)] = extra
                    noteGoodSong(RadioKeys.key(extra))
                }
            }
            await prefillFromCaches(session: session)
            guard session == generation, isActive else { return }
            installQueue()
            if useYouTube {
                startYouTubeSignal(seed: seed, builder: builder)
            }
            Task { await checkSeedAgainstArtist(session: session) }
            startListening(to: seed)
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

    // MARK: - Brain

    /// The brain's plan for a radio starting now.
    private static func brainPlan(at date: Date = Date()) async -> RadioBrainPlan {
        let model = await BrainModelStore.shared.model(now: date)
        let moment = BrainSignalPolicy.moment(of: date, calendar: .current)
        return RadioBrainPlan(profile: model.profile(slot: moment.slot, weekend: moment.weekend))
    }

    /// Applies the brain's plan before the first songs are picked. Never
    /// recorded as a control change: the brain must not teach itself.
    private func applyBrainPlan(_ plan: RadioBrainPlan) {
        brainPlan = plan
        if !tunedByListener {
            tuning = plan.tuning
            picker.tuning = plan.tuning
            applyEnergyTarget()
        }
        picker.opening = plan.opening
        picker.maxJump = plan.maxJump
        trace("RADIO_BRAIN \(plan.summary)")
    }

    // MARK: - Seeds

    private struct SeedProfile: Sendable {
        let key: String
        let artist: String
        let energy: RadioEnergyReading?
        let genre: RadioGenreAnswer?
        let language: String?
    }

    private static func seedProfiles(_ seeds: [SongItem]) async -> [SeedProfile] {
        await withTaskGroup(of: (Int, SeedProfile).self) { group in
            for (index, seed) in seeds.enumerated() {
                group.addTask {
                    async let energy = RadioEnergyProvider.shared.seedReading(for: seed)
                    async let genre = RadioGenreProvider.shared.genre(for: seed, lookup: .seed)
                    async let language = RadioLanguageProvider.shared.language(for: seed, allowNetwork: true)
                    let profile = SeedProfile(
                        key: RadioKeys.key(seed),
                        artist: RadioKeys.artistKey(seed),
                        energy: await energy,
                        genre: await genre,
                        language: await language
                    )
                    return (index, profile)
                }
            }
            var profiles: [(Int, SeedProfile)] = []
            for await profile in group {
                profiles.append(profile)
            }
            return profiles.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }

    private static func quickPools(for seeds: [SongItem], allowExplicit: Bool) async -> [RadioPool] {
        await withTaskGroup(of: RadioPool.self) { group in
            for seed in seeds {
                group.addTask {
                    await RadioPoolBuilder(seed: seed, allowExplicit: allowExplicit).build(quick: true)
                }
            }
            var pools: [RadioPool] = []
            for await pool in group {
                pools.append(pool)
            }
            return pools
        }
    }

    private func applySeedProfiles(_ profiles: [SeedProfile]) {
        for profile in profiles {
            if let genre = profile.genre {
                genreByKey[profile.key] = genre.family
                subgenreByKey[profile.key] = genre.subgenre
                countGenreSources(genre.sources)
            }
            if let language = profile.language { languageByKey[profile.key] = language }
            if let reading = profile.energy, reading.source.isSound == soundScale {
                record(EnergyMeasurement(
                    key: profile.key,
                    artist: profile.artist,
                    value: reading.value,
                    bpm: reading.bpm,
                    source: reading.source
                ))
            }
        }
        seedLookupDone = true
        if let main = profiles.first?.genre {
            seedIsOutlier = main.outlier
            seedGenreHeard = main.hearingAgrees
            seedArtistKnown = main.artistKnown
            stats.seedGenreVotes = main.summary
                + (main.outlier ? " (the song doesn't sound like its artist)" : "")
            stats.seedSound = main.audio
            stats.seedSoundDetails = main.audioDetails
        }
        // On the sound scale the seed's energy comes from hearing it (the
        // preview, then the song as it plays), never from its tempo.
        let energies = profiles.compactMap { profile -> Double? in
            guard let reading = profile.energy, reading.source.isSound == soundScale else { return nil }
            return reading.value
        }
        if energies.isEmpty {
            // No source knows the seeds: their measured neighbours stand in.
            adoptNeighbourEnergyIfNeeded()
            // A measurement round already ran and could not help yet.
            if seedEnergy == nil, energyTask == nil, lastEnergyRunAt != .distantPast {
                energyStatus = .unavailable
            }
        } else {
            seedEnergy = energies.reduce(0, +) / Double(energies.count)
            let measured = profiles.compactMap(\.energy)
                .filter { $0.source != .tags && $0.source.isSound == soundScale }
                .map(\.value)
            measuredSeedEnergy = measured.isEmpty ? nil : measured.reduce(0, +) / Double(measured.count)
            stats.energyOrigin = Set(profiles.compactMap { $0.energy?.source.rawValue }).sorted().joined(separator: "+")
            energyStatus = .ready
            applyEnergyTarget()
        }
        let seedGenre = RadioSeedSelection.consensus(
            profiles.map { $0.genre?.family },
            normalize: RadioGenrePolicy.normalize
        )
        // A late, vaguer seed answer never undoes a precise target the seed
        // artist's songs already gave.
        if let seedGenre, picker.targetGenre == nil || RadioGenrePolicy.family(seedGenre)?.isCoarse == false {
            picker.targetGenre = seedGenre
            let sources = profiles
                .filter { $0.genre?.family == seedGenre }
                .flatMap { $0.genre?.sources ?? [] }
            stats.genreOrigin = "seed (" + Array(Set(sources)).sorted().joined(separator: "+") + ")"
        }
        picker.targetLanguage = RadioSeedSelection.consensus(
            profiles.map(\.language),
            normalize: RadioLanguagePolicy.normalize
        )
        let energy = seedEnergy.map { String(format: "%.2f", $0) } ?? "?"
        trace(
            "RADIO_SEEDS energy=\(energy) genre=\(picker.targetGenre ?? "?") "
                + "language=\(picker.targetLanguage ?? "?") seeds=\(profiles.count)"
        )
    }

    /// Artists that several seeds' pools agree on are the heart of a
    /// playlist radio.
    private func countSeedConsensus(_ pools: [RadioPool]) {
        var hits: [String: Int] = [:]
        for pool in pools {
            for artist in Set(pool.candidates.map(\.artistKey)) where !artist.isEmpty {
                hits[artist, default: 0] += 1
            }
        }
        seedArtistHits = hits.filter { $0.value > 1 }
    }

    /// Ends the session. Called whenever a regular queue replaces the radio.
    func stop() {
        guard isActive || builder != nil else { return }
        RadioAudioListener.shared.stop()
        lastSession = diagnosticsInput(endedAt: Date())
        stats = Stats()
        generation &+= 1
        adjustmentID &+= 1
        isActive = false
        isPreparing = false
        isAutoplay = false
        openingKeys.removeAll()
        seedTitle = nil
        notice = nil
        energyStatus = .measuring
        seedLookupDone = false
        seedIsOutlier = false
        seedGenreHeard = false
        seedEnergyHeard = false
        subgenreByKey.removeAll()
        artistSubgenres.removeAll()
        artistSubgenresAsked.removeAll()
        seedArtistKnown = false
        artistCheckStarted = false
        outlierByArtistSongs = nil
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
        measuredSeedEnergy = nil
        energyByKey.removeAll()
        genreByKey.removeAll()
        languageByKey.removeAll()
        longTermMemory = RadioMemorySnapshot()
        extraSeedKeys.removeAll()
        seedArtistHits.removeAll()
        artistEnergy.removeAll()
        measuredKeys.removeAll()
        appleAskedKeys.removeAll()
        soundTriedKeys.removeAll()
        bpmByKey.removeAll()
        energySourceByKey.removeAll()
        energyDetailByKey.removeAll()
        soundByKey.removeAll()
        energyTask?.cancel()
        energyTask = nil
        lastEnergyRunAt = .distantPast
        refinedOpening = false
        tracksSinceAnchor = 0
        anchorKey = nil
        depthByKey.removeAll()
        goodSongs.removeAll()
        artistPlays.removeAll()
        lastNotedKey = nil
    }

    // MARK: - Events from NowPlaying

    /// A queue song started playing: keep the buffer topped up, and every
    /// ~25 songs re-anchor the station on a song that worked.
    func noteTrackStarted() {
        noteLongSessionTrack()
        ensureBuffer()
    }

    private func noteLongSessionTrack() {
        guard isActive, !isPreparing else { return }
        let nowPlaying = NowPlaying.shared
        guard nowPlaying.queueSongs.indices.contains(nowPlaying.queueIndex) else { return }
        let song = nowPlaying.queueSongs[nowPlaying.queueIndex]
        let key = RadioKeys.key(song)
        // Recovery can start the same song twice; count it once.
        guard key != lastNotedKey else { return }
        lastNotedKey = key
        stats.played += 1
        let now = Date()
        // A guest appearance counts as a play of that artist too.
        for artist in RadioKeys.artistKeys(song) {
            artistPlays.append(RadioArtistPlay(artist: artist, at: now))
        }
        artistPlays.removeAll { now.timeIntervalSince($0.at) > RadioLongSessionPolicy.artistCooldown }
        if BrainSignals.shared.learns {
            Task { await RadioMemoryStore.shared.recordPlay(key: key) }
        }
        tracksSinceAnchor += 1
        if RadioLongSessionPolicy.shouldReanchor(tracksSinceAnchor: tracksSinceAnchor) {
            reanchor()
        }
    }

    /// Grows the pool around the most recent good song that is still close
    /// to the seed (or the seed itself): new music, same vibe.
    private func reanchor() {
        tracksSinceAnchor = 0
        let good = goodSongs.map { (key: $0, depth: depthByKey[$0] ?? 0) }
        anchorKey = RadioLongSessionPolicy.nextAnchor(goodSongs: good)
        guard let anchor = anchorKey.flatMap({ song(forKey: $0) }) ?? seed else { return }
        let depth = anchorKey.flatMap { depthByKey[$0] } ?? 0
        stats.reanchors += 1
        trace("RADIO_LONG reanchor on=\(anchor.title) depth=\(depth)")
        startExpansion(around: anchor, depth: depth)
    }

    private func noteGoodSong(_ key: String) {
        goodSongs.removeAll { $0 == key }
        goodSongs.append(key)
        if goodSongs.count > 20 {
            goodSongs.removeFirst(goodSongs.count - 20)
        }
    }

    /// The listener skipped `song` after `seconds` of playback. Called
    /// before the queue advances, so the very next song is kept.
    func noteSkip(_ song: SongItem, at seconds: TimeInterval) {
        guard isActive, !isPreparing else { return }
        lastInteractionAt = Date()
        let early = seconds.isFinite && seconds < RadioFeedbackPolicy.earlySkipSeconds
        if early { stats.earlySkips += 1 } else { stats.lateSkips += 1 }
        let before = feedback
        let decision = feedback.skipped(
            key: RadioKeys.key(song),
            artist: RadioKeys.artistKey(song),
            at: seconds
        )
        // A browsing skip says as little about the artist as a late one.
        remember(
            artist: RadioKeys.artistKey(song),
            delta: early && !decision.browsing ? RadioMemoryPolicy.earlySkipDelta : RadioMemoryPolicy.lateSkipDelta
        )
        trace(
            "RADIO_FEEDBACK skip artist=\(RadioKeys.artistKey(song)) at=\(seconds.isFinite ? Int(seconds) : -1)s "
                + "rebuild=\(decision.rebuildUpcoming) recenter=\(decision.recenter) browsing=\(decision.browsing)"
        )
        apply(decision, before: before)
    }

    func noteLike(_ song: SongItem) {
        guard isActive, !isPreparing else { return }
        let before = feedback
        let decision = feedback.liked(key: RadioKeys.key(song), artist: RadioKeys.artistKey(song))
        stats.likes += 1
        songs[RadioKeys.key(song)] = songs[RadioKeys.key(song)] ?? song
        lastInteractionAt = Date()
        noteGoodSong(RadioKeys.key(song))
        remember(artist: RadioKeys.artistKey(song), delta: RadioMemoryPolicy.likeDelta)
        trace("RADIO_FEEDBACK like artist=\(RadioKeys.artistKey(song))")
        apply(decision, before: before)
    }

    func noteCompleted(_ song: SongItem) {
        guard isActive else { return }
        feedback.completed(key: RadioKeys.key(song))
        stats.completed += 1
        songs[RadioKeys.key(song)] = songs[RadioKeys.key(song)] ?? song
        noteGoodSong(RadioKeys.key(song))
        remember(artist: RadioKeys.artistKey(song), delta: RadioMemoryPolicy.completedDelta)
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
                    trace("RADIO_QUEUE_END recovered")
                    nowPlaying.playNext(automatic: true)
                    return
                }
            }
            guard session == generation else { return }
            trace("RADIO_QUEUE_END nothing left to play")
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
        lastInteractionAt = Date()
        tunedByListener = true
        if next.discovery != tuning.discovery {
            BrainSignals.shared.recordControl("discovery=\(next.discovery.rawValue)")
        }
        if next.variety != tuning.variety {
            BrainSignals.shared.recordControl("variety=\(next.variety.rawValue)")
        }
        if next.energy != tuning.energy {
            BrainSignals.shared.recordControl("energy=\(next.energy.rawValue)")
        }
        tuning = next
        picker.tuning = next
        applyEnergyTarget()
        trace(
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
            startExpansion(around: anchor, depth: depthByKey[key] ?? 0)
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
        stats.recenters += 1
        trace("RADIO_FEEDBACK recenter on=\(anchor.title)")

        let depth = depthByKey[RadioKeys.key(anchor)] ?? 0
        Task {
            let (pool, artists) = await builder.neighborhood(of: anchor, depth: depth)
            guard session == generation, isActive, adjustment == adjustmentID else { return }
            absorb(pool, depth: depth + 1)
            picker.focus = artists
            picker.focusRemaining = RadioBufferPolicy.targetAhead
            rebuildUpcoming()
        }
    }

    /// Restores the feedback and the upcoming songs from before the last
    /// re-centre.
    func undoLastAdjustment() {
        guard isActive, let snapshot = undoSnapshot else { return }
        lastInteractionAt = Date()
        undoSnapshot = nil
        adjustmentID &+= 1
        notice = nil
        noticeTask?.cancel()
        feedback = snapshot.feedback
        picker.focus = []
        picker.focusRemaining = 0
        rebuildUpcoming(restoring: snapshot.upcoming)
        trace("RADIO_FEEDBACK undo")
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
        picker.artistHistory = [RadioKeys.artistKeys(current)]
        picker.used = extraSeedKeys.union([RadioKeys.key(current)])
        picker.lastEnergy = energy(key: RadioKeys.key(current), artist: RadioKeys.artistKey(current))
        picker.lastGenre = genreByKey[RadioKeys.key(current)]
        picker.lastSound = soundByKey[RadioKeys.key(current)]
        picker.subgenreHistory = [floorMark(current)]
        let picks = pickSongs(RadioBufferPolicy.targetAhead)
        nowPlaying.adoptRadioQueue([current] + picks)
        openingKeys = Set(picks.prefix(picker.opening.songs).map(RadioKeys.key))
        // The next radio from this seed opens with other safe picks.
        if let seed, BrainSignals.shared.learns {
            let opening = picks.map(RadioKeys.key)
            let seedKey = RadioKeys.key(seed)
            Task { await RadioMemoryStore.shared.recordOpening(opening, seed: seedKey) }
        }
        trace("RADIO_QUEUE installed picks=\(picks.count) pool=\(candidates.count)")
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
    /// `replacingOffNext`: when the station's target just changed (salsa
    /// heard where reggaeton was assumed), the next song is re-picked too if
    /// it no longer fits and the current song has more than 30 s left, so no
    /// reggaeton sits between the salsa seed and its salsa queue.
    private func rebuildUpcoming(restoring saved: [SongItem]? = nil, replacingOffNext: Bool = false) {
        refreshArtistSongs()
        let nowPlaying = NowPlaying.shared
        guard nowPlaying.queueSongs.indices.contains(nowPlaying.queueIndex) else { return }
        let firstUpcoming = nowPlaying.queueIndex + 1
        let history = Array(nowPlaying.queueSongs[..<firstUpcoming])
        let upcoming = Array(nowPlaying.queueSongs[firstUpcoming...])
        var rebuilt = history
        var toRepick = Array(upcoming.dropFirst())
        if let next = upcoming.first {
            let remaining = nowPlaying.duration - nowPlaying.currentTime
            let key = RadioKeys.key(next)
            if replacingOffNext, ringByKey[key] != nil, nowPlaying.duration > 0, remaining > 30, isOff(next) {
                toRepick.insert(next, at: 0)
                trace("RADIO_QUEUE next song re-picked: \(next.title) no longer fits")
            } else {
                rebuilt.append(next)
            }
        }
        for song in toRepick {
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
        refreshArtistSongs()
        picker.artistHistory = queue.map(RadioKeys.artistKeys)
        picker.used.formUnion(queue.map(RadioKeys.key))
        picker.lastEnergy = queue.last.flatMap { energy(key: RadioKeys.key($0), artist: RadioKeys.artistKey($0)) }
        // The next pick follows on from the last queued song's genre and sound.
        let lastKey = queue.last.map(RadioKeys.key)
        picker.lastGenre = queue.last.flatMap { song in genre(key: RadioKeys.key(song), artist: RadioKeys.artistKey(song)) }
        picker.lastSound = lastKey.flatMap { soundByKey[$0] }
        picker.subgenreHistory = queue.map { song in floorMark(song) }
    }

    private func pickSongs(_ count: Int) -> [SongItem] {
        var generator = SystemRandomNumberGenerator()
        // Nobody has touched the radio for a while: background listening
        // wants stability, so discovery is capped at Mixed.
        let passive = RadioLongSessionPolicy.isPassive(lastInteraction: lastInteractionAt, now: Date())
        let chosen = tuning.discovery
        picker.tuning.discovery = RadioLongSessionPolicy.effectiveDiscovery(chosen, passive: passive)
        defer { picker.tuning.discovery = chosen }
        let picked = picker.pick(count, from: weightedPool(), using: &generator).compactMap { songs[$0.key] }
        // Other shelves don't offer these again today.
        let shelf: BrainShelf = isAutoplay ? .autoplay : .radio
        Task { await BrainFatigueStore.shared.record(picked, shelf: shelf) }
        return picked
    }

    /// The listener asked never to be recommended this artist or song.
    private func isBlocked(_ candidate: RadioCandidate) -> Bool {
        let blocks = BrainBlockStore.shared.blocks
        guard !blocks.isEmpty else { return false }
        if candidate.artistKeys.contains(where: { blocks.isArtistBlocked($0) }) { return true }
        guard !blocks.songs.isEmpty else { return false }
        let keys = songs[candidate.key].map(BrainFatigueStore.keys(for:)) ?? [candidate.key]
        return blocks.isSongBlocked(keys)
    }

    /// The listener blocked or unblocked something: re-pick the upcoming
    /// radio songs so nothing blocked waits in the queue.
    func blocksChanged() {
        guard isActive, !isPreparing else { return }
        trace("RADIO_BLOCKS \(BrainBlockStore.shared.blocks.summary)")
        rebuildUpcoming()
    }

    /// Songs another shelf offered today, or that played today, step back.
    private func fatigueWeight(for candidate: RadioCandidate) -> Double {
        guard !tiredKeys.isEmpty else { return 1 }
        let tired: Bool
        if let known = tiredByKey[candidate.key] {
            tired = known
        } else {
            let keys = songs[candidate.key].map(BrainFatigueStore.keys(for:)) ?? [candidate.key]
            tired = keys.contains { tiredKeys.contains($0) }
            tiredByKey[candidate.key] = tired
        }
        return tired ? BrainFatigueMemory.radioWeight : 1
    }

    /// The pool as feedback sees it: removed artists are gone, liked and
    /// skipped artists carry their session weight.
    private func weightedPool() -> [RadioCandidate] {
        refreshArtistSongs()
        let inOpening = picker.isOpening
        var all = candidates.compactMap { candidate -> RadioCandidate? in
            // An artist taken out of the session doesn't sneak back as a guest.
            guard !candidate.artistKeys.contains(where: feedback.isRemoved) else { return nil }
            // Blocks are law: never, not even as a guest.
            guard !isBlocked(candidate) else { return nil }
            var weighted = candidate
            weighted.weight = feedback.weight(for: candidate.artistKey)
                * longTermWeight(for: candidate, opening: inOpening)
                * fatigueWeight(for: candidate)
            weighted.energy = energy(key: candidate.key, artist: candidate.artistKey)
            weighted.energyMeasured = energyByKey[candidate.key] != nil
            weighted.genre = genre(key: candidate.key, artist: candidate.artistKey)
            weighted.subgenre = subgenre(key: candidate.key, artist: candidate.artistKey)
            weighted.language = languageByKey[candidate.key]
            weighted.sound = soundByKey[candidate.key]
            return weighted
        }
        // A seed that doesn't sound like its artist: songs of a clashing
        // genre (its artist's reggaeton around its salsa) stay out while
        // enough others are left; unknown genres stay.
        if seedIsOutlier, let target = picker.targetGenre {
            let fitting = all.filter { RadioGenrePolicy.matches($0.genre, target) != false }
            if picker.unusedCount(in: fitting) >= RadioBufferPolicy.targetAhead {
                all = fitting
            }
        }
        // Long-session rules are soft: they never starve the queue.
        let leashed = all.filter { RadioLongSessionPolicy.isWithinLeash(vibe: $0.vibe) }
        let base = picker.unusedCount(in: leashed) >= RadioBufferPolicy.targetAhead ? leashed : all
        let resting = RadioLongSessionPolicy.restingArtists(
            plays: artistPlays,
            sessionStart: sessionStartedAt,
            now: Date()
        )
        guard !resting.isEmpty else { return base }
        let rested = base.filter { candidate in !candidate.artistKeys.contains(where: resting.contains) }
        return picker.unusedCount(in: rested) >= RadioBufferPolicy.targetAhead ? rested : base
    }

    /// Earlier sessions (faded), songs already played this week, and for a
    /// playlist radio how many seeds agree on the artist.
    /// `opening`: the rotating-opening memory only reshuffles the first
    /// songs; later in the session those songs are as welcome as any other,
    /// or restarting a radio a few times would push its best songs away.
    private func longTermWeight(for candidate: RadioCandidate, opening: Bool) -> Double {
        let now = Date()
        let artist = RadioMemoryPolicy.artistWeight(longTermMemory.artists[candidate.artistKey], now: now)
        let overplay = RadioMemoryPolicy.overplayFactor(plays: longTermMemory.plays[candidate.key], now: now)
        let opened = seed.flatMap { longTermMemory.openings[RadioKeys.key($0)]?[candidate.key] }
        let rotation = opening ? RadioMemoryPolicy.openingFactor(openedAt: opened, now: now) : 1
        let consensus = 1 + 0.08 * Double(max((seedArtistHits[candidate.artistKey] ?? 1) - 1, 0))
        return artist * overplay * rotation * consensus
    }

    private func remember(artist: String, delta: Double) {
        guard BrainSignals.shared.learns else { return }
        Task { await RadioMemoryStore.shared.record(artist: artist, delta: delta) }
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
        if measurement.askedApple {
            appleAskedKeys.insert(measurement.key)
        }
        if measurement.triedSound {
            soundTriedKeys.insert(measurement.key)
        }
        if let bpm = measurement.bpm {
            bpmByKey[measurement.key] = bpm
        }
        if measurement.value != nil, let source = measurement.source {
            energySourceByKey[measurement.key] = source
        }
        if let detail = measurement.detail {
            energyDetailByKey[measurement.key] = detail
        }
        if let sound = measurement.sound {
            soundByKey[measurement.key] = sound
        }
        if let genre = measurement.genre {
            genreByKey[measurement.key] = genre
            subgenreByKey[measurement.key] = measurement.subgenre
            countGenreSources(measurement.genreSources)
        }
        if let language = measurement.language {
            languageByKey[measurement.key] = language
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
    /// Upcoming songs that always get Apple's genre (rate limited).
    private static let appleQueueSongs = 5
    /// Songs dropped for energy in one measuring round, at most.
    private static let energyDropsPerRound = 3

    private func measureEnergyIfNeeded() {
        guard isActive, !isPreparing, energyTask == nil,
              Date().timeIntervalSince(lastEnergyRunAt) >= 15 else { return }
        let onCellular = NetworkStatus.shared.isCellular
        let queueKeys = soundQueueKeys()
        let nextKeys = upcomingKeys(Self.appleQueueSongs)
        let backlog = energyBacklog(limit: 18, queueKeys: queueKeys, onCellular: onCellular)
        guard !backlog.isEmpty else { return }
        lastEnergyRunAt = Date()
        let session = generation
        let onSoundScale = soundScale
        energyTask = Task {
            var start = 0
            while start < backlog.count {
                let chunk = Array(backlog[start..<min(start + 3, backlog.count)])
                // Apple's catalogue is rate limited: only the first songs of
                // each run may look a genre up; the rest read the cache.
                let firstChunk = start < Self.genreLookupsPerRun
                start += 3
                let results = await withTaskGroup(of: EnergyMeasurement.self) { group in
                    for song in chunk {
                        // The queue's previews always; the rest of the pool
                        // only off cellular data (about 0.5 MB each).
                        let hearSound = onSoundScale && (queueKeys.contains(RadioKeys.key(song)) || !onCellular)
                        // The next songs always get Apple's genre: Deezer
                        // files most Latin albums as "Latin Music", which
                        // can't tell reggaeton from bachata.
                        let isNext = nextKeys.contains(RadioKeys.key(song))
                        let genreLookups = firstChunk || isNext
                        group.addTask {
                            var reading: RadioEnergyReading?
                            if !onSoundScale {
                                // A preview reading cached by an earlier station
                                // is on the other scale.
                                let tempo = await RadioEnergyProvider.shared.reading(for: song)
                                reading = tempo?.source.isSound == true ? nil : tempo
                            } else if hearSound {
                                reading = await RadioEnergyProvider.shared.soundReading(for: song)
                            }
                            var heard: RadioStyleHearing?
                            if hearSound {
                                heard = await RadioAudioStyle.shared.cached(song)
                            }
                            // Deezer for every song; Apple only within the budget.
                            let genre = await RadioGenreProvider.shared.genre(
                                for: song,
                                lookup: isNext ? .upcoming : (genreLookups ? .standard : .light)
                            )
                            let language = await RadioLanguageProvider.shared.language(
                                for: song,
                                allowNetwork: genreLookups
                            )
                            return EnergyMeasurement(
                                key: RadioKeys.key(song),
                                artist: RadioKeys.artistKey(song),
                                value: reading?.value,
                                bpm: reading?.bpm,
                                source: reading?.source,
                                detail: reading?.detail,
                                sound: heard.flatMap { RadioStylePolicy.soundProfile(of: $0) },
                                triedSound: hearSound,
                                genre: genre?.family,
                                subgenre: genre?.subgenre,
                                genreSources: genre?.sources ?? [],
                                language: language,
                                askedApple: isNext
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
            adoptNeighbourEnergyIfNeeded()
            if seedLookupDone, seedEnergy == nil {
                energyStatus = .unavailable
            }
            adoptNeighbourGenreIfNeeded()
            refineOpeningIfNeeded()
            dropClashingUpcoming()
            await lookUpArtistSubgenres(session: session)
            // Songs that entered the queue meanwhile (a rebuild, the heard
            // style's songs) are measured in the next round, without
            // waiting for the next song.
            try? await Task.sleep(for: .seconds(15))
            guard session == generation, isActive else { return }
            measureEnergyIfNeeded()
        }
    }

    /// When the seed's own genre is unknown or only an umbrella ("latin"),
    /// the genre its artist's songs share becomes the target, so other
    /// genres don't slip in unchecked.
    private func adoptNeighbourGenreIfNeeded() {
        guard isActive, let seed else { return }
        let current = picker.targetGenre
        guard current == nil || RadioGenrePolicy.family(current)?.isCoarse == true else { return }
        let seedArtist = RadioKeys.artistKey(seed)
        let genres = candidates
            .filter { $0.ring == .anchor || $0.artistKey == seedArtist }
            .map { genreByKey[$0.key] }
        guard let genre = RadioGenrePolicy.adoptedTarget(
            current: current,
            neighbours: RadioGenrePolicy.consensus(genres)
        ) else { return }
        picker.targetGenre = genre
        stats.genreOrigin = "seed artist's songs"
        trace("RADIO_GENRE target=\(genre) source=seed artist's songs")
        picker.targetSubgenre = nil
        refreshTargetSubgenre()
        rebuildUpcoming()
    }

    private func countGenreSources(_ sources: [String]) {
        for source in sources {
            stats.genreSources[source, default: 0] += 1
        }
    }

    /// When no source knows the seed's energy, the median of its measured
    /// anchor and near songs stands in, so the Energy control still works.
    private func adoptNeighbourEnergyIfNeeded() {
        guard isActive, seedEnergy == nil else { return }
        let neighbours = energyByKey.compactMap { key, value -> Double? in
            guard let ring = ringByKey[key], ring != .discovery else { return nil }
            return value
        }
        guard let estimate = RadioEnergyPolicy.neighbourEstimate(neighbours) else { return }
        seedEnergy = estimate
        stats.energyOrigin = "neighbours (\(neighbours.count) songs)"
        energyStatus = .ready
        applyEnergyTarget()
        let value = String(format: "%.2f", estimate)
        trace("RADIO_ENERGY seed=\(value) source=neighbours count=\(neighbours.count)")
    }

    /// The opening songs were picked before any energy was known. Once the
    /// first measurements land, re-pick the upcoming songs a single time if
    /// one of them turned out far from the seed (a reggaeton album mate after
    /// a salsa seed, for example).
    private func refineOpeningIfNeeded() {
        refreshArtistSongs()
        guard !refinedOpening,
              picker.targetEnergy != nil || picker.targetGenre != nil || picker.targetLanguage != nil else { return }
        refinedOpening = true
        let upcoming = NowPlaying.shared.upcomingSongs(prefixLimit: 11)
        guard upcoming.contains(where: { isOff($0) }) else { return }
        trace("RADIO_ENERGY refining the opening songs")
        rebuildUpcoming(replacingOffNext: true)
    }

    /// A queued song that no longer fits the station's targets: energy past
    /// the tolerance, or a known genre or language that clashes.
    private func isOff(_ song: SongItem) -> Bool {
        let key = RadioKeys.key(song)
        let value = energy(key: key, artist: RadioKeys.artistKey(song))
        let genreMatch = RadioGenrePolicy.matches(
            queuedGenre(key: key, artist: RadioKeys.artistKey(song)),
            picker.targetGenre
        )
        // A song of the station's own genre only counts as off when its
        // energy is far from the target: energy readings are the noisier
        // signal (a slower bachata on a bachata station stays).
        let gap = value.flatMap { measured in picker.targetEnergy.map { abs(measured - $0) } }
        let energyOff = energyLimit(inGenre: genreMatch == true).map { (gap ?? 0) > $0 } ?? false
        let genreOff = genreMatch == false
        let languageOff = RadioLanguagePolicy.matches(languageByKey[key], picker.targetLanguage) == false
        return energyOff || genreOff || languageOff
    }

    /// A measured energy far from the target: beyond twice the tolerance
    /// (0.30), or beyond the widened tolerance for the station's own genre.
    /// Artist estimates never count: they are averages.
    private func isFarInEnergy(_ key: String) -> Bool {
        guard let measured = energyByKey[key], let target = picker.targetEnergy else { return false }
        let inGenre = RadioGenrePolicy.matches(genreByKey[key], picker.targetGenre) == true
        guard let limit = energyLimit(inGenre: inGenre) else { return false }
        let inSubgenre = inGenre && picker.targetSubgenre != nil
            && songs[key].flatMap { subgenre(key: key, artist: RadioKeys.artistKey($0)) } == picker.targetSubgenre
        let allowed = RadioEnergyPolicy.queueDropLimit(genreLimit: limit, inSubgenre: inSubgenre)
        return abs(measured - target) > allowed + 0.000_001
    }

    /// How far a song's energy may be from the target before it counts as
    /// off: 0.15, or for the station's own genre at least 0.30 (the widened
    /// tolerance when larger). Nil when even the widest tolerance leaves
    /// the station's genre outside: then the target doesn't fit the genre
    /// (an extreme seed, or a misreading), and its songs are never dropped
    /// or re-picked for energy (Tesoro Perdido: 16 bachatas dropped against
    /// a target of 0.16).
    private func energyLimit(inGenre: Bool) -> Double? {
        guard inGenre else { return RadioEnergyPolicy.tolerance }
        let ceiling = RadioEnergyPolicy.genreToleranceCeiling - 0.000_001
        if picker.genreEnergyTolerance >= ceiling, (picker.genreOutsideShare ?? 0) > RadioEnergyPolicy.genreOutsideShare {
            return nil
        }
        return max(RadioEnergyPolicy.tolerance * 2, picker.genreEnergyTolerance)
    }

    /// What the subgenre floor remembers of a queued song: its subgenre, or
    /// its family when that is known and not the station's.
    private func floorMark(_ song: SongItem) -> String? {
        let key = RadioKeys.key(song)
        let artist = RadioKeys.artistKey(song)
        return RadioPicker.floorMark(
            subgenre: subgenre(key: key, artist: artist),
            genre: genre(key: key, artist: artist),
            targetGenre: picker.targetGenre
        )
    }

    /// A song's genre for the station's rules: its own, else, when no source
    /// knows it or only says "Latin Music", the family of its artist's
    /// subgenre (KAROL G's reggaeton keeps her song out of a salsa station
    /// even before Apple answers).
    /// Else, the genre most of the pool's other songs by its artists have
    /// (Don Omar's "Danza Kuduro" after two of his reggaetons were found).
    private func genre(key: String, artist: String) -> String? {
        let own = genreByKey[key]
        if let family = RadioGenreFamilies.classify(own), !family.isCoarse { return own }
        return tagFamily(key: key, artist: artist) ?? songsFamily(key: key, artist: artist) ?? own
    }

    private func hasPreciseGenre(_ key: String) -> Bool {
        RadioGenreFamilies.classify(genreByKey[key]).map { !$0.isCoarse } ?? false
    }

    /// A queued song's genre when deciding whether it leaves the queue: its
    /// artist's tags or other songs keep a song out of the picks, but a
    /// song already queued only leaves on them once Apple was asked about
    /// the song itself (Manuel Turizo's "La Bachata" left Rechazame on his
    /// reggaeton tags).
    private func queuedGenre(key: String, artist: String) -> String? {
        guard !hasPreciseGenre(key), !appleAskedKeys.contains(key) else { return genre(key: key, artist: artist) }
        return genreByKey[key]
    }

    /// The family of the artist's subgenre from MusicBrainz's tags.
    private func tagFamily(key: String, artist: String) -> String? {
        guard let tags = artistSubgenres[artist] else { return nil }
        return RadioSubgenres.family(of: RadioSubgenres.fromArtist(tags, songFamily: genreByKey[key]))
    }

    /// The family most of the pool's other songs by the song's artists have.
    /// "Latin Music" still narrows it: the guess has to be a Latin family.
    private func songsFamily(key: String, artist: String) -> String? {
        var known: [String: String] = [:]
        for artistKey in artistKeysByKey[key] ?? [artist] {
            for (song, family) in knownSongsByArtist[artistKey] ?? [:] where song != key {
                known[song] = family
            }
        }
        guard let found = RadioGenreFamilies.fromArtistSongs(Array(known.values)) else { return nil }
        if let coarse = RadioGenreFamilies.classify(genreByKey[key]), coarse.isCoarse,
           RadioGenreFamilies.classify(found)?.group != coarse.group {
            return nil
        }
        return found
    }

    private func refreshArtistSongs() {
        var byArtist: [String: [String: String]] = [:]
        var artists: [String: [String]] = [:]
        for candidate in candidates {
            artists[candidate.key] = candidate.artistKeys
            guard let family = RadioGenreFamilies.classify(genreByKey[candidate.key]), !family.isCoarse else {
                continue
            }
            for artist in candidate.artistKeys {
                byArtist[artist, default: [:]][candidate.key] = family.id
            }
        }
        knownSongsByArtist = byArtist
        artistKeysByKey = artists
    }

    /// A song's subgenre: what its genre sources named, else what its heard
    /// sound points to inside its family (salsa), else its artist's
    /// MusicBrainz tags when they fit its family (Prince Royce's bachata).
    private func subgenre(key: String, artist: String) -> String? {
        let family = genreByKey[key]
        return RadioSubgenres.choose(
            named: subgenreByKey[key],
            heard: RadioSubgenres.subgenre(fromSound: soundByKey[key], family: family),
            artist: artistSubgenres[artist].flatMap { RadioSubgenres.fromArtist($0, songFamily: family) }
        )
    }

    /// The station's subgenre: the seed's, when it belongs to the target
    /// genre. Otherwise the family decides alone. A change re-picks the
    /// songs after the next one.
    private func refreshTargetSubgenre() {
        guard let seed else { return }
        let found = subgenre(key: RadioKeys.key(seed), artist: RadioKeys.artistKey(seed))
        let next = RadioSubgenres.family(of: found) == picker.targetGenre ? found : nil
        guard next != picker.targetSubgenre else { return }
        picker.targetSubgenre = next
        trace("RADIO_GENRE subgenre=\(next ?? "none") target=\(picker.targetGenre ?? "?")")
        if !isPreparing, !openingKeys.isEmpty {
            rebuildUpcoming()
        }
    }

    /// What earlier radios already learned about the pool's songs and
    /// artists (genres in the genre cache, tags in MusicBrainz's cache), so
    /// the first picks aren't blind: no network, a few milliseconds a song.
    /// Dile al Amor's opening had "Here Comes The Sun" and "El Taxi" until
    /// the first measuring round.
    private func prefillFromCaches(session: Int) async {
        for candidate in candidates where genreByKey[candidate.key] == nil {
            guard let song = songs[candidate.key] else { continue }
            let answer = await RadioGenreProvider.shared.genre(for: song, lookup: .cacheOnly)
            guard session == generation, isActive else { return }
            if let answer {
                genreByKey[candidate.key] = answer.family
                subgenreByKey[candidate.key] = answer.subgenre
            }
        }
        var artists = Set<String>()
        for candidate in candidates where artistSubgenres[candidate.artistKey] == nil {
            guard !candidate.artistKey.isEmpty, artists.insert(candidate.artistKey).inserted,
                  let name = songs[candidate.key]?.artists.first?.name else { continue }
            let tags = await RadioGenreProvider.shared.cachedArtistSubgenres(named: name)
            guard session == generation, isActive else { return }
            if let tags {
                artistSubgenres[candidate.artistKey] = tags
                artistSubgenresAsked.insert(candidate.artistKey)
            }
        }
    }

    /// Artists whose MusicBrainz tags are read per measuring round.
    private static let artistTagLookupsPerRound = 3

    /// MusicBrainz tags of a few more artists per measuring round (two
    /// requests each at one per second, cached for a day): the seed's
    /// first, then the queue's, then the pool's closest. Their subgenres
    /// stand in for songs no source names one for.
    private func lookUpArtistSubgenres(session: Int) async {
        var wanted: [SongItem] = []
        var queued = Set<String>()
        func want(_ song: SongItem?) {
            guard let song else { return }
            let artist = RadioKeys.artistKey(song)
            guard !artist.isEmpty, !artistSubgenresAsked.contains(artist), queued.insert(artist).inserted else { return }
            wanted.append(song)
        }
        want(seed)
        let nowPlaying = NowPlaying.shared
        if nowPlaying.queueSongs.indices.contains(nowPlaying.queueIndex) {
            let queue = Array(nowPlaying.queueSongs.dropFirst(nowPlaying.queueIndex).prefix(9))
            // Songs with no precise genre first: their artist's tags may be
            // all the station knows about them.
            let vague = queue.filter { !hasPreciseGenre(RadioKeys.key($0)) }
            (vague + queue).forEach { want($0) }
        }
        for candidate in candidates.sorted(by: { $0.vibe > $1.vibe }) where wanted.count < Self.artistTagLookupsPerRound {
            want(songs[candidate.key])
        }
        for song in wanted.prefix(Self.artistTagLookupsPerRound) {
            let artist = RadioKeys.artistKey(song)
            artistSubgenresAsked.insert(artist)
            guard let name = song.artists.first?.name, !name.isEmpty else { continue }
            let tags = await RadioGenreProvider.shared.artistSubgenres(named: name)
            guard session == generation, isActive else { return }
            if let tags {
                artistSubgenres[artist] = tags
            } else {
                // Unreachable: ask again in a later round.
                artistSubgenresAsked.remove(artist)
            }
        }
        refreshTargetSubgenre()
    }

    /// Keys of the next `count` songs after the one playing.
    private func upcomingKeys(_ count: Int) -> Set<String> {
        let nowPlaying = NowPlaying.shared
        guard nowPlaying.queueSongs.indices.contains(nowPlaying.queueIndex) else { return [] }
        return Set(nowPlaying.queueSongs.dropFirst(nowPlaying.queueIndex + 1).prefix(count).map(RadioKeys.key))
    }

    /// Radio picks found to be a genre jump from the station's once measured
    /// (a reggaeton filed as "Latin Music" until Apple answered), or whose
    /// measured energy is far from the target (a 0.54 song on a 0.14 ballad
    /// station), leave the queue, and the buffer refills at the end. The next song only with
    /// more than 30 s left of the current one, as when the target changes.
    /// Songs the listener added always stay. A radio pick that moves up
    /// next to a song of its own artist once others leave goes too (a Bad
    /// Bunny guest one song after the seed): the artist rule still holds.
    private func dropClashingUpcoming() {
        refreshArtistSongs()
        let nowPlaying = NowPlaying.shared
        guard nowPlaying.queueSongs.indices.contains(nowPlaying.queueIndex) else { return }
        let firstUpcoming = nowPlaying.queueIndex + 1
        let remaining = nowPlaying.duration - nowPlaying.currentTime
        let nextReplaceable = nowPlaying.duration > 0 && remaining > 30
        let rule = tuning.variety.rule
        var kept = Array(nowPlaying.queueSongs[..<firstUpcoming])
        var history = kept.map(RadioKeys.artistKeys)
        var dropped: [String] = []
        var farOff: [String] = []
        var crowded: [String] = []
        for (offset, song) in nowPlaying.queueSongs[firstUpcoming...].enumerated() {
            let key = RadioKeys.key(song)
            let artists = RadioKeys.artistKeys(song)
            let replaceable = ringByKey[key] != nil && (offset > 0 || nextReplaceable)
            let jump = RadioGenreFamilies.stationStep(
                from: picker.targetGenre,
                to: queuedGenre(key: key, artist: RadioKeys.artistKey(song))
            ) >= 2
            // A few per round: many songs far off at once say more about the
            // target than about the songs.
            let energyOff = !jump && farOff.count < Self.energyDropsPerRound && isFarInEnergy(key)
            let tooClose = !(dropped.isEmpty && farOff.isEmpty) && !rule.allows(artists, after: history)
            guard replaceable, jump || energyOff || tooClose, let ring = ringByKey[key] else {
                kept.append(song)
                history.append(artists)
                continue
            }
            // Its ring slot frees up; the song itself is not picked again.
            picker.release(key, ring: ring)
            picker.used.insert(key)
            if jump {
                dropped.append(song.title + " (" + genreNote(key: key, artist: RadioKeys.artistKey(song)) + ")")
            } else if energyOff {
                farOff.append(song.title + " " + String(format: "%.2f", energyByKey[key] ?? 0))
            } else {
                crowded.append(song.title)
            }
        }
        guard !dropped.isEmpty || !farOff.isEmpty else { return }
        if !dropped.isEmpty {
            trace("RADIO_QUEUE dropped once measured: " + dropped.joined(separator: ", "))
        }
        if !farOff.isEmpty {
            trace("RADIO_QUEUE dropped once measured (energy): " + farOff.joined(separator: ", "))
        }
        if !crowded.isEmpty {
            trace("RADIO_QUEUE dropped to keep artists apart: " + crowded.joined(separator: ", "))
        }
        stats.droppedOnceMeasured += dropped.count
        stats.droppedForEnergy += farOff.count
        nowPlaying.queueSongs = kept
        nowPlaying.queueDidChange()
        nowPlaying.persistQueueState()
        ensureBuffer()
    }

    /// The song playing and the next 8: on the sound scale their previews
    /// are heard even on cellular data.
    private func soundQueueKeys() -> Set<String> {
        let nowPlaying = NowPlaying.shared
        guard soundScale, nowPlaying.queueSongs.indices.contains(nowPlaying.queueIndex) else { return [] }
        return Set(nowPlaying.queueSongs.dropFirst(nowPlaying.queueIndex).prefix(9).map(RadioKeys.key))
    }

    private func energyBacklog(limit: Int, queueKeys: Set<String> = [], onCellular: Bool = false) -> [SongItem] {
        var result: [SongItem] = []
        // A song is done once measured; on the sound scale, once its sound
        // was asked for, or measured without it while it can't be (cellular,
        // outside the queue). It comes back when it enters the queue.
        var seen = measuredKeys.filter { key in
            !soundScale || soundTriedKeys.contains(key) || (onCellular && !queueKeys.contains(key))
        }
        let nowPlaying = NowPlaying.shared
        // A song measured while far from the queue only read Deezer: once
        // among the next songs with no precise genre, it comes back for
        // Apple's answer.
        let nextKeys = upcomingKeys(Self.appleQueueSongs)
        if nowPlaying.queueSongs.indices.contains(nowPlaying.queueIndex) {
            for song in nowPlaying.queueSongs.dropFirst(nowPlaying.queueIndex).prefix(11) {
                let key = RadioKeys.key(song)
                let forApple = nextKeys.contains(key) && !appleAskedKeys.contains(key) && !hasPreciseGenre(key)
                guard seen.insert(key).inserted || forApple else { continue }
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
        startExpansion(around: anchor, depth: depthByKey[RadioKeys.key(anchor)] ?? 0)
    }

    private func startExpansion(around anchor: SongItem, depth: Int) {
        guard isActive, !isPreparing, expansionTask == nil, let builder else { return }
        lastExpansionAt = Date()
        stats.expansions += 1
        let session = generation
        expansionTask = Task {
            let pool = await builder.expand(around: anchor, depth: depth)
            guard session == generation, isActive else { return }
            expansionTask = nil
            absorb(pool, depth: depth + 1)
            if !pool.isEmpty {
                ensureBuffer()
            }
        }
    }

    /// The song the pool grows around: the long-session anchor, else the last
    /// one the listener liked or finished, else the one playing now.
    private func expansionAnchor() -> SongItem? {
        if let key = anchorKey, let anchor = song(forKey: key) {
            return anchor
        }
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

    /// `depth`: hops from the seed of the songs this pool brings.
    private func absorb(_ pool: RadioPool, depth: Int = 0) {
        for candidate in pool.candidates where songs[candidate.key] == nil {
            candidates.append(candidate)
            ringByKey[candidate.key] = candidate.ring
            depthByKey[candidate.key] = depth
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
        // A later run (the seed found to be an outlier, new artists allowed)
        // replaces an earlier one still waiting for YouTube.
        youTubeRun += 1
        let run = youTubeRun
        stats.youTube = .waiting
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
            // It played from another source (an add-on, a higher quality):
            // look its YouTube carrier up only for the co-listening signal.
            if videoID == nil, SpotifyCatalogID.isSpotify(seed.videoId),
               let carrier = await SpotifyAudioResolver.shared.resolve(seed),
               MusicPlaybackIdentity.isYouTube(carrier.videoId) {
                videoID = carrier.videoId
            }
            guard session == generation, isActive else { return }
            guard let videoID else {
                guard run == youTubeRun else { return }
                stats.youTube = .noVideo
                trace("RADIO_YOUTUBE skipped: the seed has no YouTube id")
                return
            }
            // Whether the seed sounds like its artist is known from its genre
            // lookup; give it a few seconds (MusicBrainz is slow).
            for _ in 0..<16 where !seedLookupDone {
                guard session == generation, isActive else { return }
                try? await Task.sleep(for: .milliseconds(500))
            }
            let opened = seedIsOutlier
            let pool = await builder.youTubeNeighbours(videoID: videoID, allowNewArtists: opened)
            guard session == generation, isActive, run == youTubeRun else { return }
            stats.youTube = .done(
                matched: pool.coListenedKeys.count,
                added: pool.candidates.count,
                heldBack: pool.heldBackCoListened,
                opened: opened
            )
            trace(
                "RADIO_YOUTUBE marked=\(pool.coListenedKeys.count) added=\(pool.candidates.count) "
                    + "heldBack=\(pool.heldBackCoListened) newArtists=\(opened)"
            )
            guard !pool.isEmpty || !pool.coListenedKeys.isEmpty else { return }
            absorb(pool)
            await prefillFromCaches(session: session)
            guard session == generation, isActive else { return }
            rebuildUpcoming()
        }
    }

    // MARK: - Hearing the seed as it plays

    /// With ApoloEngine playing music and the style model installed, the
    /// seed is heard as it really plays (any format, no extra data) instead
    /// of only Deezer's 30 s preview. The station starts as usual and is
    /// refined when the hearing arrives: after 35 s, and again with up to
    /// 95 s (or when the song ends, if it had at least 15 s).
    private func startListening(to seed: SongItem) {
        let settings = SettingsStore.shared
        guard settings.radioAudioStyle else { return }
        guard settings.apoloBetaEnabled else {
            stats.liveListening = "off (needs ApoloEngine Beta for music)"
            return
        }
        let session = generation
        stats.liveListening = "waiting for the seed to play"
        Task {
            guard await RadioStyleModel.shared.isInstalled else {
                stats.liveListening = "off (model not downloaded)"
                return
            }
            var playing = false
            for _ in 0..<30 {
                guard session == generation, isActive else { return }
                if isCurrent(seed) {
                    playing = true
                    break
                }
                try? await Task.sleep(for: .milliseconds(500))
            }
            guard playing else {
                stats.liveListening = "skipped (the seed isn't playing)"
                return
            }
            let listener = RadioAudioListener.shared
            listener.listen()
            stats.liveListening = "listening"
            trace("RADIO_STYLE_LIVE listening")
            await followListening(seed: seed, listener: listener, session: session)
            if session == generation {
                listener.stop()
            }
        }
    }

    /// Polls the listener every 2 s for up to 10 minutes (pauses included).
    private func followListening(seed: SongItem, listener: RadioAudioListener, session: Int) async {
        var heard = 0
        for _ in 0..<300 {
            try? await Task.sleep(for: .seconds(2))
            guard session == generation, isActive else { return }
            let progress = listener.progress
            let finished = progress.full || progress.ended
            let first = heard == 0 && progress.seconds >= 35
            let last = finished && progress.seconds >= max(RadioStyleFrontEnd.minimumSeconds, heard + 20)
            if first || last {
                heard = progress.seconds
                await heardWhilePlaying(
                    seed: seed,
                    signal: listener.snapshot(),
                    seconds: heard,
                    partial: !finished,
                    session: session
                )
            }
            if finished {
                if heard == 0 {
                    stats.liveListening = "skipped (the seed played less than 15 s)"
                }
                return
            }
        }
    }

    private func heardWhilePlaying(
        seed: SongItem,
        signal: [Float],
        seconds: Int,
        partial: Bool,
        session: Int
    ) async {
        guard session == generation, isActive else { return }
        let source = "the song as it played, \(seconds) s"
        let hearing: RadioStyleHearing?
        do {
            hearing = try await RadioAudioStyle.shared.analyze(signal: signal, source: source)
        } catch {
            stats.liveListening = "failed: \(RadioStyleErrorText.describe(error))"
            return
        }
        guard let hearing else { return }
        // The first ~35 s may be an intro in another style (BAILE
        // INoLVIDABLE's trap intro before its salsa). When the station
        // already heard the seed (its preview, or the whole song in an
        // earlier radio), a partial hearing changes nothing and is not
        // remembered: the rest of the song decides.
        if partial, seedGenreHeard {
            await peekWhilePlaying(seed: seed, hearing: hearing, seconds: seconds, session: session)
            return
        }
        // A partial hearing never replaces a remembered one: an intro would
        // stand for the whole song in the next radio from it.
        var remembers = !partial
        if !remembers {
            remembers = await RadioAudioStyle.shared.cached(seed) == nil
        }
        if remembers {
            await RadioAudioStyle.shared.remember(hearing, for: seed)
        }
        guard let answer = await RadioGenreProvider.shared.hear(seed, hearing: hearing),
              session == generation, isActive else { return }

        let previous = picker.targetGenre
        let wasOutlier = seedIsOutlier
        // Hearing something that clashes with what the station assumed
        // (latin-urban → tropical) means the seed doesn't sound like its
        // artist, even when MusicBrainz had no tags to compare with. The
        // genre the artist's own songs clashed with, heard again, keeps
        // that verdict.
        seedIsOutlier = answer.outlier || RadioGenreFamilies.contradicts(previous, answer.family)
            || outlierByArtistSongs == answer.family
        genreByKey[RadioKeys.key(seed)] = answer.family
        subgenreByKey[RadioKeys.key(seed)] = answer.subgenre
        stats.seedGenreVotes = answer.summary
            + (seedIsOutlier ? " (the song doesn't sound like its artist)" : "")
        stats.seedSound = answer.audio
        stats.seedSoundDetails = answer.audioDetails
        let units = await RadioStyleModel.shared.lastUnits
        stats.liveListening = "heard \(seconds) s (\(units))"
        trace(
            "RADIO_STYLE_LIVE seconds=\(seconds) heard=\(answer.audio ?? "?") "
                + "genre=\(answer.family) outlier=\(seedIsOutlier)"
        )
        if previous != answer.family {
            picker.targetGenre = answer.family
            stats.genreOrigin = "seed (" + answer.sources.sorted().joined(separator: "+") + ", heard while playing)"
            rebuildUpcoming(replacingOffNext: true)
        }
        seedGenreHeard = seedGenreHeard || answer.hearingAgrees
        seedArtistKnown = seedArtistKnown || answer.artistKnown
        // An intro is no measure of the song (Tesoro Perdido's soft guitar
        // intro read 0.16 against 0.56 for its preview): the first ~35 s only
        // set the energy when nothing heard the seed yet.
        if !partial || !seedEnergyHeard {
            adoptHeardEnergy(hearing)
        }
        refreshTargetSubgenre()
        if seedIsOutlier, !wasOutlier {
            if SettingsStore.shared.radioYouTubeSignal, let builder {
                startYouTubeSignal(seed: seed, builder: builder)
            }
            await fillStyle(hearing: hearing, family: answer.family, session: session)
        } else if seedIsOutlier, previous != answer.family {
            // Already an outlier, now heard as another genre: that genre's
            // songs join, or the rebuilt queue has nothing of it to pick.
            await fillStyle(hearing: hearing, family: answer.family, session: session)
        } else if !seedIsOutlier {
            await checkSeedAgainstArtist(session: session)
        }
    }

    /// A partial hearing of a seed the station already heard: reported, and
    /// only that.
    private func peekWhilePlaying(seed: SongItem, hearing: RadioStyleHearing, seconds: Int, session: Int) async {
        guard let peek = await RadioGenreProvider.shared.hear(seed, hearing: hearing, remember: false),
              session == generation, isActive else { return }
        let target = picker.targetGenre ?? "?"
        let units = await RadioStyleModel.shared.lastUnits
        stats.liveListening = peek.family == target
            ? "heard \(seconds) s so far, agrees (\(target)) (\(units))"
            : "heard \(seconds) s so far, sounds like \(peek.family): keeping \(target) "
                + "until more of the song is heard (\(units))"
        trace(
            "RADIO_STYLE_LIVE seconds=\(seconds) heard=\(peek.audio ?? "?") "
                + "genre=\(peek.family) kept=\(target) partial=true"
        )
    }

    /// When MusicBrainz knows nothing about the seed's artist, the artist's
    /// own songs in the pool stand in: a salsa seed by an artist whose songs
    /// here are reggaeton doesn't sound like its artist either, so songs of
    /// its style join and its YouTube mix may bring new artists. Asked once
    /// both the seed's genre and the pool are known.
    private func checkSeedAgainstArtist(session: Int) async {
        guard session == generation, isActive, seedLookupDone, !seedIsOutlier, !seedArtistKnown,
              !artistCheckStarted, let seed, !candidates.isEmpty,
              let target = RadioGenreFamilies.classify(picker.targetGenre), !target.isCoarse else { return }
        artistCheckStarted = true
        let seedKey = RadioKeys.key(seed)
        let artist = RadioKeys.artistKey(seed)
        let theirs = candidates
            .filter { $0.artistKey == artist && $0.key != seedKey }
            .sorted { $0.vibe > $1.vibe }
            .prefix(6)
        var families: [String] = []
        for candidate in theirs {
            if let known = RadioGenreFamilies.classify(genreByKey[candidate.key]), !known.isCoarse {
                families.append(known.id)
                continue
            }
            guard let song = songs[candidate.key] else { continue }
            let genre = await RadioGenreProvider.shared.genre(for: song, lookup: .standard)
            guard session == generation, isActive else { return }
            guard let genre else { continue }
            genreByKey[candidate.key] = genre.family
            countGenreSources(genre.sources)
            if let found = RadioGenreFamilies.classify(genre.family), !found.isCoarse {
                families.append(found.id)
            }
        }
        guard !seedIsOutlier else { return }
        let verdict = RadioGenreFamilies.soundsUnlikeArtist(target.id, artistSongs: families)
        let answer = verdict.map { $0 ? "yes" : "no" } ?? "too few known"
        trace(
            "RADIO_GENRE artist check: seed=\(target.id) theirs=\(families.joined(separator: ",")) "
                + "unlike=\(answer)"
        )
        guard verdict == true else { return }
        seedIsOutlier = true
        outlierByArtistSongs = target.id
        let far = families.filter { family in
            RadioGenreFamilies.classify(family).map { RadioGenreFamilies.distance(target, $0) >= 2 } ?? false
        }
        stats.seedGenreVotes = (stats.seedGenreVotes ?? "")
            + " (the song doesn't sound like its artist: \(far.count) of \(families.count) "
            + "of their songs here are \(far.first ?? "another genre"))"
        if SettingsStore.shared.radioYouTubeSignal, let builder {
            startYouTubeSignal(seed: seed, builder: builder)
        }
        if let hearing = await RadioAudioStyle.shared.cached(seed) {
            guard session == generation, isActive else { return }
            await fillStyle(hearing: hearing, family: target.id, session: session)
        }
    }

    /// What Deezer's preview of the seed told (moods, and whether it sounds
    /// like its artist), once the seed lookup is done.
    private func adoptPreviewHearing(of seed: SongItem, session: Int) async {
        guard let hearing = await RadioAudioStyle.shared.cached(seed),
              session == generation, isActive else { return }
        adoptHeardEnergy(hearing)
        if seedIsOutlier, let family = picker.targetGenre {
            await fillStyle(hearing: hearing, family: family, session: session)
        }
    }

    /// The seed's danceability and moods, heard by the model, become its
    /// energy when nothing measured it (tags and neighbours are guesses);
    /// next to a measured tempo, the two are averaged.
    private func adoptHeardEnergy(_ hearing: RadioStyleHearing) {
        // Moods of the parts that sound like the station's genre when the
        // song changes style (BAILE INoLVIDABLE's salsa after a trap intro),
        // plus the sound measures (tempo, hits, loudness, brightness).
        guard let heard = RadioStylePolicy.songEnergy(of: hearing, family: picker.targetGenre) else { return }
        seedEnergyHeard = true
        // A tempo measurement is on another scale: only averaged in when the
        // station isn't on the sound scale.
        let measured = soundScale ? nil : measuredSeedEnergy
        let value = measured.map { ($0 + heard.value) / 2 } ?? heard.value
        seedEnergy = value
        if let seed {
            let key = RadioKeys.key(seed)
            energyByKey[key] = heard.value
            energySourceByKey[key] = .audio
            if let bpm = hearing.sound?.bpm { bpmByKey[key] = bpm }
            if let profile = RadioStylePolicy.soundProfile(of: hearing) { soundByKey[key] = profile }
        }
        var what = hearing.sound == nil ? "moods" : "moods and sound"
        if let part = heard.part { what += ", the \(part) part" }
        stats.energyOrigin = measured == nil ? "audio (\(what))" : "measured + audio"
        energyStatus = .ready
        applyEnergyTarget()
        let text = String(format: "%.2f", value)
        trace("RADIO_ENERGY seed=\(text) source=audio heard=\(String(format: "%.2f", heard.value))")
    }

    /// When the seed doesn't sound like its artist, its artist's neighbours
    /// are the wrong company: songs of the heard style join as near, unless
    /// the pool already has enough of that genre.
    private func fillStyle(hearing: RadioStyleHearing, family: String, session: Int) async {
        guard let builder else { return }
        let have = candidates.filter { candidate in
            RadioGenrePolicy.family(genreByKey[candidate.key])?.id == family
        }.count
        guard have < RadioStylePolicy.fillBelow else {
            stats.styleFill = "not needed (\(have) \(family) songs already)"
            return
        }
        // A heard style of the station's genre, or the genre itself when
        // the catalogues overruled what the model heard.
        guard let style = RadioStylePolicy.fillStyle(for: hearing, family: family) else {
            stats.styleFill = "no style to look for (\(family))"
            return
        }
        stats.styleFill = "looking for \(style) songs"
        let pool = await builder.styleNeighbours(style: style)
        guard session == generation, isActive else { return }
        absorb(pool)
        for key in pool.songs.keys {
            genreByKey[key] = family
        }
        let further = pool.candidates.filter { $0.ring == .discovery }.count
        stats.styleFill = "\(pool.candidates.count) \(style) songs from a Deezer playlist (\(further) as discovery)"
        trace("RADIO_STYLE_FILL style=\(style) added=\(pool.candidates.count) discovery=\(further) had=\(have)")
        if !pool.candidates.isEmpty {
            rebuildUpcoming(replacingOffNext: true)
        }
    }

    private func youTubeVideoID(for seed: SongItem) -> String? {
        if MusicPlaybackIdentity.isYouTube(seed.videoId) { return seed.videoId }
        // A Spotify seed played through its YouTube carrier.
        if let carrier = SpotifyAudioResolver.shared.cached(seed.videoId),
           MusicPlaybackIdentity.isYouTube(carrier.videoId) {
            return carrier.videoId
        }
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
