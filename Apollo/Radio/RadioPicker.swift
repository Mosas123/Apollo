import Foundation

/// The station's only artist rule: a minimum distance between two tracks of
/// the same artist and a cap inside a sliding window.
struct RadioArtistRule: Equatable, Sendable {
    /// Minimum number of other tracks between two by the same artist.
    let minGap: Int
    let windowSize: Int
    let maxPerWindow: Int

    /// `history` holds every credited act of each queued song, oldest first.
    /// A song passes only if each of its acts does: a guest appearance
    /// counts like a song of that artist.
    func allows(_ artists: [String], after history: [[String]]) -> Bool {
        artists.allSatisfy { allowsAct($0, after: history) }
    }

    /// One act against a history of single artists.
    func allows(_ artist: String, after history: [String]) -> Bool {
        allowsAct(artist, after: history.map { [$0] })
    }

    private func allowsAct(_ artist: String, after history: [[String]]) -> Bool {
        guard !artist.isEmpty else { return true }
        if let last = history.lastIndex(where: { $0.contains(artist) }), history.count - 1 - last < minGap {
            return false
        }
        var count = 0
        for previous in history.suffix(max(windowSize - 1, 0)) where previous.contains(artist) {
            count += 1
        }
        return count < maxPerWindow
    }

    /// Progressively looser versions, used only when the strict rule leaves
    /// nothing to play. The last one still never repeats an artist
    /// back-to-back.
    var relaxations: [RadioArtistRule] {
        [
            self,
            RadioArtistRule(minGap: max(minGap / 2, 1), windowSize: windowSize, maxPerWindow: Int.max),
            RadioArtistRule(minGap: 1, windowSize: windowSize, maxPerWindow: Int.max)
        ]
    }
}

/// How careful the first songs of a radio are. The brain asks for a safer
/// opening when the listener often skips the first songs.
struct RadioOpening: Equatable, Sendable {
    /// Songs that come only from the anchor and near rings.
    let songs: Int
    /// How many of the best-ranked songs each opening pick rotates among.
    let choices: Int

    static let normal = RadioOpening(songs: RadioPicker.leadInCount, choices: 3)
    static let safer = RadioOpening(songs: 7, choices: 3)
    static let verySafe = RadioOpening(songs: 8, choices: 2)
}

/// Chooses the next songs from the pool. Pure and network-free: refills are
/// instant and the rules can be tested deterministically.
struct RadioPicker: Sendable {
    /// The first songs decide whether the station "gets" the listener: they
    /// come only from the anchor and near rings, best vibe first.
    static let leadInCount = 5
    /// Score bonus for songs listeners play together with the seed.
    static let coListenedBonus = 0.08

    var tuning: RadioTuning
    /// The opening: normal unless the brain asks for a safer one.
    var opening = RadioOpening.normal
    /// Fluency: the largest energy jump between two songs in a row. Lower
    /// for listeners who skip after big jumps.
    var maxJump = RadioEnergyPolicy.maxJump
    /// Credited acts of each song in the session queue, oldest first
    /// (played + upcoming).
    var artistHistory: [[String]] = []
    /// Every key queued in this session. Never picked again.
    var used: Set<String> = []
    /// Picks per ring so far; drives the ring mix.
    var ringCounts: [Int] = [0, 0, 0]
    /// Re-centring: artists preferred for the next `focusRemaining` picks.
    var focus: Set<String> = []
    var focusRemaining = 0
    /// Energy the listener wants (the seed's, moved by the Energy control).
    var targetEnergy: Double?
    /// Energy of the last queued song, for the fluency rule.
    var lastEnergy: Double?
    /// Genre of the last queued song: the next one stays within
    /// `maxGenreStep` of it while something else is left (no salsa straight
    /// to reggaeton).
    var lastGenre: String?
    /// What the last queued song sounded like (its styles), for the
    /// sound-match bonus.
    var lastSound: [String: Double]?
    static let maxGenreStep = 1
    /// Energy tolerance for songs of the station's own genre, worked out per
    /// batch of picks (`RadioEnergyPolicy.genreTolerance`), and the share of
    /// its measured songs that were outside the normal tolerance (report).
    private(set) var genreEnergyTolerance = RadioEnergyPolicy.tolerance
    private(set) var genreOutsideShare: Double?
    /// At the last pick: songs the artist rule allowed, and how many of
    /// them the genre-step rule kept out (0 when it had to relax). Report.
    private(set) var lastAllowed = 0
    private(set) var lastKeptOutByGenre = 0
    /// Score for sounding like the previous song: ± half of this.
    static let soundMatchWeight = 0.16
    /// The seed song's own genre.
    var targetGenre: String?
    /// The seed song's subgenre inside `targetGenre` ("bachata"), when known.
    var targetSubgenre: String?
    /// Subgenres of the songs in the session queue, oldest first (nil when
    /// unknown), for the subgenre floor.
    var subgenreHistory: [String?] = []
    /// Score for a song of the station's subgenre: a nudge, the rings and
    /// the genre rules do the hard part.
    static let subgenreBonus = 0.1
    /// How many recent songs the subgenre floor looks at.
    static let subgenreWindow = 8
    /// The seed song's sung language.
    var targetLanguage: String?

    init(tuning: RadioTuning = RadioTuning()) {
        self.tuning = tuning
    }

    mutating func next<R: RandomNumberGenerator>(
        from pool: [RadioCandidate],
        using generator: inout R
    ) -> RadioCandidate? {
        if focusRemaining > 0, !focus.isEmpty {
            let focused = pool.filter { focus.contains($0.artistKey) }
            // The focus never overrides the variety rule beyond its first
            // relaxation: a re-centred queue must not become one artist.
            let rules = Array(tuning.variety.rule.relaxations.prefix(2))
            if let pick = pickOne(from: focused, rules: rules, leadIn: false, using: &generator) {
                focusRemaining -= 1
                return pick
            }
        }
        let leadIn = isOpening
        return pickOne(from: pool, rules: tuning.variety.rule.relaxations, leadIn: leadIn, using: &generator)
    }

    /// Still picking the opening songs.
    var isOpening: Bool { ringCounts.reduce(0, +) < opening.songs }

    /// The song's own data agrees with the seed: at least one known signal
    /// (energy within tolerance, same genre) and none against it.
    func isConfirmed(_ candidate: RadioCandidate) -> Bool {
        let genreAgrees = RadioGenrePolicy.matches(candidate.genre, targetGenre)
        var energyAgrees: Bool?
        if let energy = candidate.energy, let targetEnergy {
            let limit = genreAgrees == true ? genreEnergyTolerance : RadioEnergyPolicy.tolerance
            energyAgrees = abs(energy - targetEnergy) <= limit + 0.000_001
        }
        // Language never confirms (too many songs share it), it only objects.
        let languageAgrees = RadioLanguagePolicy.matches(candidate.language, targetLanguage)
        if energyAgrees == false || genreAgrees == false || languageAgrees == false { return false }
        return energyAgrees == true || genreAgrees == true || candidate.coListened
    }

    /// A queued song was removed before it played: it may come back later.
    mutating func release(_ key: String, ring: RadioRing) {
        guard used.remove(key) != nil else { return }
        ringCounts[ring.rawValue] = max(ringCounts[ring.rawValue] - 1, 0)
    }

    private mutating func pickOne<R: RandomNumberGenerator>(
        from pool: [RadioCandidate],
        rules: [RadioArtistRule],
        leadIn: Bool,
        using generator: inout R
    ) -> RadioCandidate? {
        for rule in rules {
            let allowed = pool.filter {
                !used.contains($0.key) && rule.allows($0.artistKeys, after: artistHistory)
            }
            // The station's own genres while any are left: a song a jump
            // away from the station's genre is only a last resort.
            let onStation = allowed.filter {
                RadioGenreFamilies.stationStep(from: targetGenre, to: $0.genre) < 2
            }
            let base = onStation.isEmpty ? allowed : onStation
            // Fluency is soft: it only applies while something smooth is
            // left. A genre jump weighs more than an energy jump.
            let gentle = base.filter {
                RadioGenreFamilies.step(from: lastGenre, to: $0.genre) <= Self.maxGenreStep
            }
            lastAllowed = allowed.count
            lastKeptOutByGenre = gentle.isEmpty ? 0 : allowed.count - gentle.count
            let smooth = gentle.filter {
                RadioEnergyPolicy.allowsJump(from: lastEnergy, to: $0.energy, limit: maxJump)
            }
            let even = base.filter {
                RadioEnergyPolicy.allowsJump(from: lastEnergy, to: $0.energy, limit: maxJump)
            }
            let eligible = keepingSubgenre([smooth, gentle, even].first { !$0.isEmpty } ?? base)
            if leadIn {
                // Safest first: no discovery yet, and no ring quota. Songs whose
                // own energy is known to match the target come first: an
                // artist or an album can mix very different genres.
                let safe = eligible.filter { $0.ring != .discovery }
                let confirmed = safe.filter { isConfirmed($0) }
                let ranked = (confirmed.isEmpty ? safe : confirmed).sorted { score($0) > score($1) }
                if let pick = ranked.prefix(opening.choices).randomElement(using: &generator) {
                    commit(pick)
                    return pick
                }
            }
            guard let ring = chooseRing(available: Set(eligible.map(\.ring))) else { continue }
            let ranked = eligible
                .filter { $0.ring == ring }
                .sorted { score($0) > score($1) }
            // Rotate among the best few so two sessions from the same seed
            // do not replay the exact same queue.
            guard let pick = ranked.prefix(3).randomElement(using: &generator) else { continue }
            commit(pick)
            return pick
        }
        return nil
    }

    mutating func pick<R: RandomNumberGenerator>(
        _ count: Int,
        from pool: [RadioCandidate],
        using generator: inout R
    ) -> [RadioCandidate] {
        resolveGenreTolerance(in: pool)
        var result: [RadioCandidate] = []
        while result.count < count, let candidate = next(from: pool, using: &generator) {
            result.append(candidate)
        }
        return result
    }

    /// Candidates that have not been queued yet, whatever the artist rule.
    func unusedCount(in pool: [RadioCandidate]) -> Int {
        var count = 0
        for candidate in pool where !used.contains(candidate.key) {
            count += 1
        }
        return count
    }

    /// While the last 8 songs already hold as many songs known not to be of
    /// the station's subgenre as the Variety control allows (1 focused, 3
    /// balanced, 5 varied), the next one is of the station's subgenre or
    /// unknown, if any such song is left. Another subgenre counts, and so
    /// does another known family (Juanes's Latin pop on a bachata station).
    /// Unknown never counts against it.
    func keepingSubgenre(_ songs: [RadioCandidate]) -> [RadioCandidate] {
        guard let targetSubgenre else { return songs }
        let others = subgenreHistory.suffix(Self.subgenreWindow).filter { known in
            known != nil && known != targetSubgenre
        }.count
        guard others >= tuning.variety.otherSubgenres else { return songs }
        let fitting = songs.filter { song in
            let mark = Self.floorMark(subgenre: song.subgenre, genre: song.genre, targetGenre: targetGenre)
            return mark == nil || mark == targetSubgenre
        }
        return fitting.isEmpty ? songs : fitting
    }

    /// What the subgenre floor counts for a song: its subgenre, else its
    /// family when that is known and not the station's ("family:latin-pop"),
    /// else nil (unknown).
    static func floorMark(subgenre: String?, genre: String?, targetGenre: String?) -> String? {
        if let subgenre { return subgenre }
        guard let genre, RadioGenrePolicy.matches(genre, targetGenre) == false else { return nil }
        return "family:" + (RadioGenrePolicy.family(genre)?.id ?? genre)
    }

    /// The station's genre among the songs still to pick, measured energies
    /// only (an artist's estimate is an average and hides the spread).
    mutating func resolveGenreTolerance(in pool: [RadioCandidate]) {
        let energies = pool.compactMap { candidate -> Double? in
            guard !used.contains(candidate.key), candidate.energyMeasured,
                  RadioGenrePolicy.matches(candidate.genre, targetGenre) == true else { return nil }
            return candidate.energy
        }
        genreEnergyTolerance = RadioEnergyPolicy.genreTolerance(energies: energies, target: targetEnergy)
        guard let targetEnergy, energies.count >= RadioEnergyPolicy.genreToleranceSample else {
            genreOutsideShare = nil
            return
        }
        let outside = energies.filter { abs($0 - targetEnergy) > RadioEnergyPolicy.tolerance + 0.000_001 }.count
        genreOutsideShare = Double(outside) / Double(energies.count)
    }

    func score(_ candidate: RadioCandidate) -> Double {
        let popularity = (candidate.popularity - 0.5) * 2 * tuning.discovery.popularityBias
        let inGenre = RadioGenrePolicy.matches(candidate.genre, targetGenre) == true
        let energy = RadioEnergyPolicy.penalty(
            energy: candidate.energy,
            target: targetEnergy,
            tolerance: inGenre ? genreEnergyTolerance : RadioEnergyPolicy.tolerance
        )
        let genre = RadioGenrePolicy.adjustment(genre: candidate.genre, target: targetGenre)
            + (candidate.subgenre != nil && candidate.subgenre == targetSubgenre ? Self.subgenreBonus : 0)
        let together = candidate.coListened ? Self.coListenedBonus : 0
        let language = RadioLanguagePolicy.adjustment(language: candidate.language, target: targetLanguage)
        let sound = RadioSoundMatch.bonus(previous: lastSound, next: candidate.sound, weight: Self.soundMatchWeight)
        return candidate.vibe * candidate.weight + popularity - energy + genre + together + language + sound
    }

    /// The ring furthest behind its target share among rings that still have
    /// something eligible.
    func chooseRing(available: Set<RadioRing>) -> RadioRing? {
        let shares = tuning.discovery.ringShares
        let total = Double(ringCounts.reduce(0, +) + 1)
        return RadioRing.allCases
            .filter { available.contains($0) }
            .max { lhs, rhs in
                let left = shares[lhs.rawValue] * total - Double(ringCounts[lhs.rawValue])
                let right = shares[rhs.rawValue] * total - Double(ringCounts[rhs.rawValue])
                if left == right { return lhs.rawValue > rhs.rawValue }
                return left < right
            }
    }

    private mutating func commit(_ candidate: RadioCandidate) {
        used.insert(candidate.key)
        artistHistory.append(candidate.artistKeys)
        ringCounts[candidate.ring.rawValue] += 1
        if let energy = candidate.energy {
            lastEnergy = energy
        }
        if let genre = candidate.genre {
            lastGenre = genre
        }
        lastSound = candidate.sound
        subgenreHistory.append(
            Self.floorMark(subgenre: candidate.subgenre, genre: candidate.genre, targetGenre: targetGenre)
        )
    }
}

/// How much two songs sound alike from what the audio model heard: the
/// cosine of their style scores (salsa and son montuno close, salsa and
/// reggaeton far). Pure.
enum RadioSoundMatch {
    static func similarity(_ lhs: [String: Double], _ rhs: [String: Double]) -> Double? {
        guard !lhs.isEmpty, !rhs.isEmpty else { return nil }
        var dot: Double = 0
        for (style, score) in lhs {
            dot += score * (rhs[style] ?? 0)
        }
        let left = lhs.values.reduce(0) { $0 + $1 * $1 }.squareRoot()
        let right = rhs.values.reduce(0) { $0 + $1 * $1 }.squareRoot()
        guard left > 0, right > 0 else { return nil }
        return dot / (left * right)
    }

    /// Up to `weight / 2` for sounding alike, as much against for sounding
    /// apart; 0 when either song wasn't heard.
    static func bonus(previous: [String: Double]?, next: [String: Double]?, weight: Double) -> Double {
        guard let previous, let next, let match = similarity(previous, next) else { return 0 }
        return weight * (match - 0.5)
    }
}

/// Sizes of the invisible buffer that keeps a radio from ever running dry.
enum RadioBufferPolicy {
    static let minimumAhead = 5
    static let targetAhead = 8
    /// Below this many unused candidates the pool grows in the background.
    static let expandBelowUnused = 40
    /// Minimum seconds between two background expansions.
    static let expansionCooldown: TimeInterval = 20
    /// Shorter cooldown when the queue is about to run dry.
    static let urgentCooldown: TimeInterval = 3

    static func picksNeeded(ahead: Int) -> Int {
        ahead < minimumAhead ? targetAhead - max(ahead, 0) : 0
    }

    static func shouldExpand(unused: Int, ahead: Int, secondsSinceLastExpansion: TimeInterval) -> Bool {
        if ahead < minimumAhead, unused == 0 {
            return secondsSinceLastExpansion >= urgentCooldown
        }
        return unused < expandBelowUnused && secondsSinceLastExpansion >= expansionCooldown
    }
}
