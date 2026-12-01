import Foundation

/// One of the radio's recent decisions, for the diagnostics screen.
struct RadioDiagnosticEvent: Equatable, Sendable {
    /// Seconds since the session started.
    let second: Int
    let message: String
}

/// What YouTube Music's co-listening signal did for this session.
enum RadioYouTubeState: Equatable, Sendable {
    case off
    case waiting
    /// The seed has no playable YouTube version (e.g. it plays from an add-on).
    case noVideo
    /// `matched` songs were marked "listened together"; `added` were new;
    /// `heldBack` were left out because no other source links their artist;
    /// `opened`: the seed doesn't sound like its artist, so new artists could
    /// come in.
    case done(matched: Int, added: Int, heldBack: Int = 0, opened: Bool = false)
}

/// Raw numbers of a radio session, collected by `RadioSession`.
struct RadioDiagnosticsInput: Sendable {
    var isActive = false
    var seedTitle: String?
    var seedArtist: String?
    var extraSeeds = 0
    var startedAt = Date()
    var endedAt: Date?
    var now = Date()
    var passive = false
    var tuning = RadioTuning()
    /// What the brain suggested for this radio, in plain English.
    var brainPlan: String?

    /// Candidates per ring (anchor, near, discovery) and how many are unused.
    var poolByRing = [0, 0, 0]
    var unused = 0
    var expansions = 0
    var youTube = RadioYouTubeState.off

    /// Picks per ring so far.
    var picksByRing = [0, 0, 0]
    /// Credited acts of every queue song from the radio's start, in order.
    var queueArtists: [[String]] = []
    var played = 0
    /// Pool songs stepping back because they opened a recent radio from
    /// the same seed.
    var heldBack = 0

    var likes = 0
    var earlySkips = 0
    var lateSkips = 0
    var completed = 0
    var recenters = 0
    var reanchors = 0
    var removedArtists: [String] = []
    /// Energy tolerance for songs of the station's genre at the last batch
    /// of picks, and the share of its measured songs outside the normal one.
    var genreEnergyTolerance = RadioEnergyPolicy.tolerance
    var genreOutsideShare: Double?
    /// Artists whose weight likes and skips moved away from 1 (×0.6, ×1.3).
    var artistWeights: [String: Double] = [:]
    /// The last pick: songs the artist rule allowed, and how many genre
    /// jumps the step rule kept out of them.
    var lastAllowed = 0
    var lastKeptOutByGenre = 0
    /// The station's subgenre, how many pool songs have a known one, how
    /// many artists' tags were read, and the upcoming songs' subgenres.
    var targetSubgenre: String?
    var subgenresKnown = 0
    var artistsTagged = 0
    var upcomingSubgenres: [String?] = []
    /// Pool songs by what is known of their genre.
    var poolPreciseGenres = 0
    var poolUmbrellaGenres = 0
    var poolUnknownGenres = 0

    var energyStatus = RadioEnergyStatus.measuring
    /// Where the reference energy came from: a source name, "neighbours"…
    var energyOrigin: String?
    var referenceEnergy: Double?
    var targetEnergy: Double?
    var measured = 0
    var upcomingWithEnergy = 0
    var upcoming = 0
    /// The genre of the song playing and of each upcoming one, in order
    /// (nil when unknown), and how many of them have a heard sound profile.
    var queueGenres: [String?] = []
    var queueSoundProfiles = 0
    /// Which scale the station's energies are on ("sound (…)", "tempo (Deezer)").
    var energyScale: String?
    /// The next songs with their energy, tempo and source.
    var upcomingSound: [String] = []

    var targetGenre: String?
    /// "seed (apple+deezer)", "seed artist's songs"…
    var genreOrigin: String?
    /// What every genre source said about the seed (and whether the song
    /// sounds like its artist).
    var seedGenreVotes: String?
    /// What the audio model heard in the seed ("Salsa 0.62 · Son 0.18"), or
    /// why it didn't listen ("off", "model not downloaded", "no preview").
    var seedSound: String?
    /// Its top 5 styles, the strongest per third and which preview.
    var seedSoundDetails: String?
    /// Songs of the heard style added when the seed doesn't sound like its artist.
    var styleFill: String?
    /// Radio picks that left the queue once measured: a genre jump, or an
    /// energy far from the target.
    var droppedOnceMeasured = 0
    var droppedForEnergy = 0
    /// Hearing the seed as it plays through ApoloEngine ("listening",
    /// "heard 95 s", "off (needs ApoloEngine Beta for music)").
    var liveListening: String?
    /// Songs each genre source helped to classify.
    var genreSources: [String: Int] = [:]
    var targetLanguage: String?
    var genresKnown = 0
    var languagesKnown = 0
    var rememberedArtists = 0

    var events: [RadioDiagnosticEvent] = []
}

/// A readable picture of a radio session: shown in Settings and copied as a
/// plain-text report the listener can paste into a bug report. Pure.
struct RadioDiagnostics: Equatable, Sendable {
    struct Section: Equatable, Sendable {
        let title: String
        let lines: [String]
    }

    /// Most recent events kept by the session.
    static let eventLimit = 40

    let sections: [Section]

    var report: String {
        var text = "Apollo radio report"
        for section in sections {
            text += "\n\n[\(section.title)]\n" + section.lines.joined(separator: "\n")
        }
        return text
    }

    static let empty = RadioDiagnostics(sections: [])

    init(sections: [Section]) {
        self.sections = sections
    }

    // swiftlint:disable:next function_body_length
    init(_ input: RadioDiagnosticsInput) {
        let ringNames = ["anchor", "near", "discovery"]
        var sections: [Section] = []

        let end = input.endedAt ?? input.now
        let minutes = max(Int(end.timeIntervalSince(input.startedAt) / 60), 0)
        var seed = input.seedTitle ?? "?"
        if let artist = input.seedArtist, !artist.isEmpty { seed += " — \(artist)" }
        if input.extraSeeds > 0 { seed += " (+\(input.extraSeeds) seeds)" }
        let state: String
        if input.isActive {
            state = "active · \(minutes) min · " + (input.passive ? "passive listening" : "listener active")
        } else if let ended = input.endedAt {
            let ago = max(Int(input.now.timeIntervalSince(ended) / 60), 0)
            state = "ended \(ago) min ago · lasted \(minutes) min"
        } else {
            state = "not started"
        }
        let tuning = input.tuning
        let controls = "Controls: discovery=\(tuning.discovery.rawValue) variety=\(tuning.variety.rawValue) "
            + "energy=\(tuning.energy.rawValue)"
        var session = ["Seed: \(seed)", "State: \(state)", controls]
        if let plan = input.brainPlan {
            session.append("Brain: \(plan)")
        }
        sections.append(Section(title: "Session", lines: session))

        let poolTotal = input.poolByRing.reduce(0, +)
        let poolRings = Self.perRing(input.poolByRing, names: ringNames)
        let youTube = Self.describe(input.youTube)
        var poolLines = [
            "Candidates: \(poolTotal) (\(poolRings))",
            "Unused: \(input.unused) · background refills: \(input.expansions)",
            "YouTube co-listening: \(youTube)"
        ]
        if let styleFill = input.styleFill {
            poolLines.append("Songs of the heard style: \(styleFill)")
        }
        sections.append(Section(title: "Pool", lines: poolLines))

        let picked = input.picksByRing.reduce(0, +)
        let pickedRings = Self.perRing(input.picksByRing, names: ringNames)
        let mix = Self.percentages(input.picksByRing)
        let targetShares: [String] = tuning.discovery.ringShares.map { share in
            "\(Int((share * 100).rounded()))%"
        }
        let target = targetShares.joined(separator: " / ")
        let rule = tuning.variety.rule
        let gap = Self.smallestArtistGap(input.queueArtists).map(String.init) ?? "no repeats yet"
        let guests = input.queueArtists.filter { $0.count > 1 }.count
        let ruleText = "rule: \(rule.minGap), max \(rule.maxPerWindow) per \(rule.windowSize)"
        sections.append(Section(title: "Queue", lines: [
            "Picked: \(picked) (\(pickedRings)) · played: \(input.played)",
            "Mix: \(mix) · target: \(target)",
            "Smallest gap between songs sharing an artist: \(gap) (\(ruleText))",
            "Songs with guest artists: \(guests)",
            Self.transitions(input),
            "Held back (opened a recent radio from this seed): \(input.heldBack)",
            "Dropped once measured: \(input.droppedOnceMeasured) genre jumps · \(input.droppedForEnergy) far in energy",
            "Genre jumps kept out at the last pick: \(input.lastKeptOutByGenre) of \(input.lastAllowed) songs",
            Self.subgenreMatch(input)
        ]))

        var feedback = [
            "Likes \(input.likes) · early skips \(input.earlySkips) · late skips \(input.lateSkips) · finished \(input.completed)",
            "Re-centres \(input.recenters) · re-anchors \(input.reanchors)"
        ]
        if !input.removedArtists.isEmpty {
            feedback.append("Removed artists: " + input.removedArtists.sorted().joined(separator: ", "))
        }
        if let weights = Self.artistWeights(input.artistWeights) {
            feedback.append("Artist weights: " + weights)
        }
        sections.append(Section(title: "Feedback", lines: feedback))

        let status: String
        switch input.energyStatus {
        case .measuring: status = "measuring"
        case .ready: status = "ready"
        case .unavailable: status = "no data yet"
        }
        var reference = "Status: \(status)"
        if let value = input.referenceEnergy {
            let origin = input.energyOrigin ?? "?"
            reference += " · reference \(Self.format(value)) from \(origin)"
        }
        if let energyTarget = input.targetEnergy {
            reference += " · target \(Self.format(energyTarget))"
        }
        var energyLines = [
            reference,
            "Measured songs: \(input.measured) · upcoming with energy: \(input.upcomingWithEnergy)/\(input.upcoming)"
        ]
        if let scale = input.energyScale {
            energyLines.append("Scale: \(scale)")
        }
        if let line = Self.genreToleranceLine(input) {
            energyLines.append(line)
        }
        for (index, line) in input.upcomingSound.enumerated() {
            energyLines.append("\(index + 1). \(line)")
        }
        sections.append(Section(title: "Energy", lines: energyLines))

        var genre = "Target genre: \(input.targetGenre ?? "unknown")"
        if input.targetGenre != nil, let origin = input.genreOrigin {
            genre += " from \(origin)"
        }
        genre += " (known for \(input.genresKnown) songs)"
        var genreLines = [
            genre,
            Self.subgenreLine(input),
            "Seed genre votes: \(input.seedGenreVotes ?? "not asked yet")",
            "Seed sound (audio model): \(Self.describeSound(input.seedSound))"
        ]
        if let details = input.seedSoundDetails {
            genreLines.append("Seed sound details: \(details)")
        }
        if let live = input.liveListening {
            genreLines.append("Hearing the seed as it plays: \(live)")
        }
        genreLines.append("Genre sources: \(Self.counts(input.genreSources))")
        genreLines.append(
            "Pool genres: \(input.poolPreciseGenres) precise · \(input.poolUmbrellaGenres) umbrella only "
                + "(\"Latin Music\") · \(input.poolUnknownGenres) unknown"
        )
        genreLines.append(
            "Target language: \(input.targetLanguage ?? "unknown") (known for \(input.languagesKnown) songs)"
        )
        genreLines.append("Artists remembered from earlier radios: \(input.rememberedArtists)")
        sections.append(Section(title: "Genre & language", lines: genreLines))

        let events: [String] = input.events.suffix(Self.eventLimit).map { event in
            let time = String(format: "+%02ld:%02ld", event.second / 60, event.second % 60)
            return "\(time) \(event.message)"
        }
        sections.append(Section(title: "Recent events", lines: events.isEmpty ? ["none"] : events))

        self.sections = sections
    }

    /// "Tolerance for the station's genre: 0.15 → 0.27 (56% of its measured
    /// songs outside 0.15)", only when it was widened.
    static func genreToleranceLine(_ input: RadioDiagnosticsInput) -> String? {
        let base = RadioEnergyPolicy.tolerance
        guard input.genreEnergyTolerance > base + 0.000_001 else { return nil }
        let share = input.genreOutsideShare.map { value in
            " (\(Int((value * 100).rounded()))% of its measured songs outside \(format(base)))"
        }
        let widened = "\(format(base)) → \(format(input.genreEnergyTolerance))"
        return "Tolerance for the station's genre: " + widened + (share ?? "")
    }

    /// "Target subgenre: bachata (falls back to tropical) · known for 34
    /// pool songs · 12 artists' tags read".
    static func subgenreLine(_ input: RadioDiagnosticsInput) -> String {
        let known = "known for \(input.subgenresKnown) pool songs · \(input.artistsTagged) artists' tags read"
        guard let target = input.targetSubgenre else {
            return "Target subgenre: none (the family decides) · " + known
        }
        return "Target subgenre: \(target) (falls back to \(input.targetGenre ?? "the family")) · " + known
    }

    /// "Subgenre match: 6 of 7 upcoming with a known subgenre (1 unknown)".
    static func subgenreMatch(_ input: RadioDiagnosticsInput) -> String {
        let known = input.upcomingSubgenres.compactMap { $0 }
        let unknown = input.upcomingSubgenres.count - known.count
        guard let target = input.targetSubgenre else {
            return "Subgenre match: no target subgenre (\(known.count) upcoming with one known)"
        }
        let matching = known.filter { $0 == target }.count
        return "Subgenre match: \(matching) of \(known.count) upcoming with a known subgenre (\(unknown) unknown)"
    }

    /// "bad bunny ×0.36 · aventura ×1.30": the four weights furthest from 1;
    /// nil when every artist is still at 1.
    static func artistWeights(_ weights: [String: Double]) -> String? {
        let moved = weights.filter { abs($0.value - 1) >= 0.01 }
        guard !moved.isEmpty else { return nil }
        return moved
            .sorted { abs(log($0.value)) > abs(log($1.value)) || ($0.value == $1.value && $0.key < $1.key) }
            .prefix(4)
            .map { "\($0.key) ×" + String(format: "%.2f", $0.value) }
            .joined(separator: " · ")
    }

    /// "deezer 12 · apple 3", most used first; "none" when empty.
    static func counts(_ values: [String: Int]) -> String {
        let used = values.filter { $0.value > 0 }
        guard !used.isEmpty else { return "none" }
        return used
            .sorted { $0.value > $1.value || ($0.value == $1.value && $0.key < $1.key) }
            .map { "\($0.key) \($0.value)" }
            .joined(separator: " · ")
    }

    /// Fewest songs between two queue songs that share a credited artist.
    /// Nil when no artist has come back yet.
    /// "Genre jumps between songs in a row: 0 of 6 known pairs · sound
    /// profiles: 7/9": a jump is two steps (salsa straight to reggaeton).
    static func transitions(_ input: RadioDiagnosticsInput) -> String {
        var known = 0
        var jumps = 0
        for (previous, next) in zip(input.queueGenres, input.queueGenres.dropFirst()) {
            guard let previous, let next,
                  RadioGenreFamilies.classify(previous) != nil,
                  RadioGenreFamilies.classify(next) != nil else { continue }
            known += 1
            if RadioGenreFamilies.step(from: previous, to: next) > 1 { jumps += 1 }
        }
        return "Genre jumps between songs in a row: \(jumps) of \(known) known pairs"
            + " · sound profiles: \(input.queueSoundProfiles)/\(input.queueGenres.count)"
    }

    static func smallestArtistGap(_ queue: [[String]]) -> Int? {
        var lastSeen: [String: Int] = [:]
        var smallest: Int?
        for (index, artists) in queue.enumerated() {
            for artist in Set(artists) where !artist.isEmpty {
                if let previous = lastSeen[artist] {
                    let gap = index - previous - 1
                    smallest = min(smallest ?? gap, gap)
                }
                lastSeen[artist] = index
            }
        }
        return smallest
    }

    static func percentages(_ counts: [Int]) -> String {
        let total = counts.reduce(0, +)
        guard total > 0 else { return counts.map { _ in "–" }.joined(separator: " / ") }
        return counts
            .map { "\(Int((Double($0) * 100 / Double(total)).rounded()))%" }
            .joined(separator: " / ")
    }

    private static func perRing(_ counts: [Int], names: [String]) -> String {
        zip(names, counts).map { "\($0) \($1)" }.joined(separator: " · ")
    }

    static func describeSound(_ sound: String?) -> String {
        guard let sound else { return "not asked yet" }
        return sound == "off" ? "off (Settings → Player → Radio → Song style from audio)" : sound
    }

    private static func describe(_ state: RadioYouTubeState) -> String {
        switch state {
        case .off: return "off"
        case .waiting: return "waiting for the seed's YouTube version"
        case .noVideo: return "skipped (the seed has no YouTube version)"
        case let .done(matched, added, heldBack, opened):
            var text = "\(matched) songs listened together (\(added) new"
            if opened {
                text += ", new artists allowed: the seed doesn't sound like its artist"
            } else if heldBack > 0 {
                text += ", \(heldBack) held back: artists no other source links"
            }
            return text + ")"
        }
    }

    private static func format(_ value: Double) -> String {
        String(format: "%.2f", value)
    }
}
