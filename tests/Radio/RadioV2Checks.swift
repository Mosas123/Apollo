import Foundation

/// Deterministic generator so the checks never flake.
struct SplitMix64: RandomNumberGenerator {
    var state: UInt64
    mutating func next() -> UInt64 {
        state &+= 0x9E37_79B9_7F4A_7C15
        var value = state
        value = (value ^ (value >> 30)) &* 0xBF58_476D_1CE4_E5B9
        value = (value ^ (value >> 27)) &* 0x94D0_49BB_1331_11EB
        return value ^ (value >> 31)
    }
}

@main
struct RadioV2Checks {
    static func main() {
        diagnosticsReport()
        youTubeOnlyConfirmsAndGenreHolds()
        openingRotates()
        artistRule()
        artistCredits()
        guestAppearancesCount()
        relaxationNeverRepeatsBackToBack()
        longSessionRespectsRulesAndMix()
        discoveryShiftsTheMix()
        popularityBias()
        vibePolicy()
        bufferPolicy()
        likeBoostsAndBecomesSeed()
        earlySkipsRemoveAnArtist()
        lateSkipIsWeakAndBreaksTheStreak()
        threeEarlySkipsRecenter()
        weightsStayBounded()
        focusLeadsTheNextPicks()
        releaseLetsASongComeBack()
        leadInStartsSafe()
        tuningChangesTheNextPicks()
        energyReadings()
        energyTargetAndPenalty()
        pickerKeepsEnergyFluent()
        pickerFollowsTheEnergyTarget()
        leadInPrefersConfirmedEnergy()
        genrePolicy()
        genreFamilies()
        genreVotes()
        genreLookupRounds()
        songGenreBeatsItsArtist()
        frontierFillsDiscovery()
        genreSteps()
        seedAgainstArtistSongs()
        genreFromArtistSongs()
        genreEnergyTolerance()
        subgenres()
        subgenreFloor()
        smoothTransitions()
        leadInPrefersTheSeedGenre()
        coListenedConfirmsButNeverOverrides()
        longSessionRules()
        sixHourSession()
        languagePolicy()
        memoryPolicy()
        seedSelection()
        brainPlan()
        saferOpeningAndSmootherJumps()
        recommendEngine()
        browsingSkipsWeighLess()
        seedArtistIsProtected()
        strictStationGenres()
        stationKeepsItsGenreFirst()
        subgenreKeepsItsSlowerSongs()
        print("RadioV2Checks passed")
    }

    /// 15 artists per ring, 12 tracks each: 540 candidates.
    static func widePool() -> [RadioCandidate] {
        var pool: [RadioCandidate] = []
        for ring in RadioRing.allCases {
            for artist in 0..<15 {
                for track in 0..<12 {
                    pool.append(RadioCandidate(
                        key: "r\(ring.rawValue)-a\(artist)-t\(track)",
                        artistKey: "r\(ring.rawValue)-a\(artist)",
                        ring: ring,
                        vibe: RadioVibePolicy.score(ring: ring, rank: track, sourceCount: 1 + artist % 3),
                        popularity: 1 - Double(track) / 12
                    ))
                }
            }
        }
        return pool
    }

    /// Bug: a Bob Marley radio filled with Rihanna, J.Lo and Black Eyed Peas
    /// from YouTube's party mix, with the seed's genre unknown.
    static func youTubeOnlyConfirmsAndGenreHolds() {
        let linked: Set<String> = ["peter tosh", "jimmy cliff"]
        precondition(RadioCoListeningPolicy.isLinked("bob marley", seedArtist: "bob marley", linkedArtists: linked))
        precondition(RadioCoListeningPolicy.isLinked("peter tosh", seedArtist: "bob marley", linkedArtists: linked))
        precondition(!RadioCoListeningPolicy.isLinked("rihanna", seedArtist: "bob marley", linkedArtists: linked),
                     "YouTube alone never brings a new artist")
        precondition(!RadioCoListeningPolicy.isLinked("", seedArtist: "", linkedArtists: linked))

        // The seed's genre unknown: its artist's songs stand in.
        precondition(RadioGenrePolicy.consensus(["Reggae", "Reggae", "Pop"]) == "reggae")
        precondition(RadioGenrePolicy.consensus(["Reggae", nil]) == nil, "one known genre is not enough")
        precondition(RadioGenrePolicy.consensus(["Reggae", "Pop"]) == nil, "no agreement")
        precondition(RadioGenrePolicy.consensus(["Reggae", "Reggae", "Pop", "Pop"]) == nil, "no clear majority")
        precondition(RadioGenrePolicy.consensus([]) == nil)

        // A co-listened pop hit loses to a less similar reggae song.
        var hit = RadioCandidate(key: "umbrella", artistKey: "rihanna", ring: .near, vibe: 0.9, popularity: 0.5)
        hit.genre = "Pop"
        hit.coListened = true
        var reggae = RadioCandidate(key: "buffalo", artistKey: "peter tosh", ring: .near, vibe: 0.7, popularity: 0.5)
        reggae.genre = "Reggae"
        var picker = RadioPicker()
        picker.targetGenre = "Reggae"
        precondition(picker.score(reggae) > picker.score(hit), "another known genre costs more than co-listening gives")
        var generator = SplitMix64(state: 13)
        precondition(picker.next(from: [hit, reggae], using: &generator)?.key == "buffalo", "the opening stays in genre")
    }

    static func diagnosticsReport() {
        precondition(RadioDiagnostics.smallestArtistGap([["a"], ["b"], ["c"]]) == nil, "no repeats yet")
        precondition(RadioDiagnostics.smallestArtistGap([["a"], ["b"], ["x", "a"], ["a"]]) == 0, "back-to-back is 0")
        precondition(RadioDiagnostics.smallestArtistGap([["s"], ["b"], ["c"], ["d", "s"]]) == 2, "guests count")
        precondition(RadioDiagnostics.percentages([1, 2, 1]) == "25% / 50% / 25%")
        precondition(RadioDiagnostics.percentages([0, 0, 0]) == "– / – / –")
        precondition(RadioDiagnostics.counts(["apple": 3, "deezer": 12, "musicbrainz": 0]) == "deezer 12 · apple 3")
        precondition(RadioDiagnostics.counts([:]) == "none")

        let start = Date(timeIntervalSince1970: 0)
        var input = RadioDiagnosticsInput()
        input.isActive = true
        input.seedTitle = "NÁUFRAGOS"
        input.seedArtist = "Mora"
        input.startedAt = start
        input.now = start.addingTimeInterval(34 * 60)
        input.poolByRing = [20, 80, 40]
        input.picksByRing = [5, 10, 5]
        input.queueArtists = [["mora"], ["x", "mora"], ["y"]]
        input.removedArtists = ["z", "w"]
        input.energyStatus = .ready
        input.energyOrigin = "neighbours"
        input.referenceEnergy = 0.684
        input.youTube = .done(matched: 7, added: 3)
        input.heldBack = 6
        input.targetGenre = "latin-urban"
        input.genreOrigin = "seed (apple+deezer)"
        input.genreSources = ["deezer": 4, "apple": 1]
        input.events = [RadioDiagnosticEvent(second: 75, message: "RADIO_START seed=NÁUFRAGOS")]
        let report = RadioDiagnostics(input).report
        for expected in [
            "Seed: NÁUFRAGOS — Mora",
            "State: active · 34 min",
            "Candidates: 140 (anchor 20 · near 80 · discovery 40)",
            "Mix: 25% / 50% / 25%",
            "Smallest gap between songs sharing an artist: 0",
            "Songs with guest artists: 1",
            "Removed artists: w, z",
            "reference 0.68 from neighbours",
            "7 songs listened together (3 new)",
            "Held back (opened a recent radio from this seed): 6",
            "Dropped once measured: 0 genre jumps · 0 far in energy",
            "Genre jumps kept out at the last pick: 0 of 0 songs",
            "Pool genres: 0 precise · 0 umbrella only (\"Latin Music\") · 0 unknown",
            "Target genre: latin-urban from seed (apple+deezer)",
            "Genre sources: deezer 4 · apple 1",
            "+01:15 RADIO_START seed=NÁUFRAGOS"
        ] {
            precondition(report.contains(expected), "report misses: \(expected)")
        }
        precondition(RadioDiagnostics(RadioDiagnosticsInput()).report.contains("State: not started"))
        precondition(RadioDiagnostics.artistWeights([:]) == nil && RadioDiagnostics.artistWeights(["a": 1]) == nil)
        precondition(RadioDiagnostics.artistWeights(["a": 1.3, "b": 0.36, "c": 1]) == "b ×0.36 · a ×1.30")
        precondition(report.contains("Seed genre votes: not asked yet"))
        precondition(report.contains("Seed sound (audio model): not asked yet"))
        input.seedSound = "off"
        precondition(RadioDiagnostics(input).report.contains(
            "Seed sound (audio model): off (Settings → Player → Radio → Song style from audio)"
        ))
        input.seedSound = "Salsa 0.62 · Son Montuno 0.18"
        precondition(RadioDiagnostics(input).report.contains("Seed sound (audio model): Salsa 0.62 · Son Montuno 0.18"))
        precondition(!RadioDiagnostics(input).report.contains("Seed sound details"), "no details, no line")
        precondition(!RadioDiagnostics(input).report.contains("Hearing the seed as it plays"))
        input.liveListening = "heard 95 s"
        precondition(RadioDiagnostics(input).report.contains("Hearing the seed as it plays: heard 95 s"))
        input.seedSoundDetails = "top 5: Salsa 0.62 · by third: Salsa / Salsa / Son Montuno"
        precondition(RadioDiagnostics(input).report.contains(
            "Seed sound details: top 5: Salsa 0.62 · by third: Salsa / Salsa / Son Montuno"
        ))

        // Bug 7: the report shows what every source said about the seed.
        input.seedGenreVotes = "apple no answer · recording tropical · musicbrainz latin-urban"
        input.youTube = .done(matched: 3, added: 0, heldBack: 7)
        var detailed = RadioDiagnostics(input).report
        for expected in [
            "Seed genre votes: apple no answer · recording tropical · musicbrainz latin-urban",
            "3 songs listened together (0 new, 7 held back: artists no other source links)"
        ] {
            precondition(detailed.contains(expected), "report misses: \(expected)")
        }
        input.youTube = .done(matched: 3, added: 7, heldBack: 0, opened: true)
        detailed = RadioDiagnostics(input).report
        let opened = "3 songs listened together (7 new, new artists allowed: the seed doesn't sound like its artist)"
        precondition(detailed.contains(opened), "report misses: \(opened)")
    }

    static func artistRule() {
        let rule = RadioVariety.balanced.rule
        precondition(!rule.allows("a", after: ["a"]), "back-to-back must be refused")
        precondition(!rule.allows("a", after: ["a", "b", "c", "d", "e"]), "gap of 4 < 5")
        precondition(rule.allows("a", after: ["a", "b", "c", "d", "e", "f"]), "gap of 5 is allowed")
        precondition(rule.allows("", after: ["", ""]), "unknown artists are never blocked")

        // Cap: 3 per 20 for balanced. "a" sits at 0, 6 and 12 (gaps are fine),
        // so a 4th inside the same 20-track window must be refused.
        let capped = ["a", "1", "2", "3", "4", "5", "a", "6", "7", "8", "9", "10", "a",
                      "11", "12", "13", "14", "15", "16"]
        precondition(!rule.allows("a", after: capped), "window cap of 3 per 20 must hold")
    }

    static func artistCredits() {
        precondition(RadioArtistCredits.acts(in: "KAROL G, Judeline, rusowsky") == ["KAROL G", "Judeline", "rusowsky"])
        precondition(RadioArtistCredits.acts(in: "Mora feat. Bad Bunny") == ["Mora", "Bad Bunny"])
        precondition(RadioArtistCredits.acts(in: "Marc Seguí x Rauw Alejandro") == ["Marc Seguí", "Rauw Alejandro"])
        precondition(RadioArtistCredits.acts(in: "Malcolm X") == ["Malcolm X"], "a name ending in X stays whole")
        precondition(RadioArtistCredits.featured(inTitle: "Tiroteo (feat. Pol Granch) - Remix") == ["Pol Granch"])
        precondition(RadioArtistCredits.featured(inTitle: "Song - ft. A & B") == ["A", "B"])
        precondition(RadioArtistCredits.featured(inTitle: "Left Behind").isEmpty, "no guest inside a word")
        precondition(RadioArtistCredits.featured(inTitle: "Tuyo").isEmpty)
    }

    /// The seed artist often appears as a guest on other artists' songs:
    /// those appearances must respect the same gap and cap.
    static func guestAppearancesCount() {
        let rule = RadioVariety.balanced.rule
        precondition(!rule.allows(["x", "s"], after: [["s"]]), "a guest right after the artist is refused")
        precondition(!rule.allows(["s"], after: [["y", "s"], ["z"]]), "a recent guest spot blocks the artist")
        precondition(rule.allows(["x"], after: [["y", "s"]]), "other acts are unaffected")

        // Plenty of songs without the guest, so the strict rule never has to
        // relax (relaxing on purpose beats silence and is tested elsewhere).
        var pool: [RadioCandidate] = []
        for index in 0..<120 {
            var candidate = RadioCandidate(
                key: "k\(index)", artistKey: "a\(index)", ring: .near, vibe: 0.8, popularity: 0.5
            )
            if index.isMultiple(of: 4) { candidate.otherArtistKeys = ["s"] }
            pool.append(candidate)
        }
        var picker = RadioPicker()
        picker.artistHistory = [["s"]]
        var history: [[String]] = [["s"]]
        var generator = SplitMix64(state: 11)
        for step in 0..<40 {
            guard let pick = picker.next(from: pool, using: &generator) else {
                preconditionFailure("pool ran dry at \(step)")
            }
            precondition(rule.allows(pick.artistKeys, after: history), "guest rule broken at \(step)")
            history.append(pick.artistKeys)
        }
        let guestSpots = history.suffix(20).filter { $0.contains("s") }.count
        precondition(guestSpots <= rule.maxPerWindow, "seed artist as guest capped per 20, got \(guestSpots)")
    }

    static func relaxationNeverRepeatsBackToBack() {
        var pool: [RadioCandidate] = []
        for track in 0..<5 {
            pool.append(RadioCandidate(key: "a\(track)", artistKey: "a", ring: .anchor, vibe: 0.9, popularity: 0.5))
            pool.append(RadioCandidate(key: "b\(track)", artistKey: "b", ring: .near, vibe: 0.7, popularity: 0.5))
        }
        var picker = RadioPicker()
        var generator = SplitMix64(state: 7)
        let picks = picker.pick(10, from: pool, using: &generator)
        precondition(picks.count == 10, "two artists must still fill the queue, got \(picks.count)")
        for index in 1..<picks.count {
            precondition(picks[index].artistKey != picks[index - 1].artistKey, "back-to-back at \(index)")
        }
        precondition(Set(picks.map(\.key)).count == picks.count, "no repeated songs")

        // One artist only: one pick, then nothing rather than a back-to-back.
        var single = RadioPicker()
        single.artistHistory = [["a"]]
        let onlyA = pool.filter { $0.artistKey == "a" }
        precondition(single.next(from: onlyA, using: &generator) == nil, "never the same artist twice in a row")
    }

    static func longSessionRespectsRulesAndMix() {
        let pool = widePool()
        for variety in RadioVariety.allCases {
            var picker = RadioPicker(tuning: RadioTuning(discovery: .balanced, variety: variety))
            var generator = SplitMix64(state: 42)
            var history: [String] = []
            var keys = Set<String>()
            for step in 0..<300 {
                guard let pick = picker.next(from: pool, using: &generator) else {
                    preconditionFailure("pool of 540 ran dry at \(step)")
                }
                precondition(variety.rule.allows(pick.artistKey, after: history),
                             "\(variety) rule broken at \(step)")
                precondition(keys.insert(pick.key).inserted, "repeated song at \(step)")
                history.append(pick.artistKey)
            }
            let shares = RadioDiscovery.balanced.ringShares
            for ring in RadioRing.allCases {
                let actual = Double(picker.ringCounts[ring.rawValue]) / 300
                precondition(abs(actual - shares[ring.rawValue]) <= 0.1,
                             "\(variety) ring \(ring) share \(actual)")
            }
        }
    }

    static func discoveryShiftsTheMix() {
        let pool = widePool()
        var familiar = RadioPicker(tuning: RadioTuning(discovery: .familiar))
        var explore = RadioPicker(tuning: RadioTuning(discovery: .explore))
        var generator = SplitMix64(state: 3)
        _ = familiar.pick(100, from: pool, using: &generator)
        _ = explore.pick(100, from: pool, using: &generator)
        precondition(familiar.ringCounts[0] > explore.ringCounts[0], "familiar must favour the anchor ring")
        precondition(explore.ringCounts[2] > familiar.ringCounts[2], "explore must favour discovery")
    }

    static func popularityBias() {
        let hit = RadioCandidate(key: "hit", artistKey: "a", ring: .near, vibe: 0.7, popularity: 1)
        let deep = RadioCandidate(key: "deep", artistKey: "b", ring: .near, vibe: 0.7, popularity: 0)
        let familiar = RadioPicker(tuning: RadioTuning(discovery: .familiar))
        let explore = RadioPicker(tuning: RadioTuning(discovery: .explore))
        let balanced = RadioPicker(tuning: RadioTuning(discovery: .balanced))
        precondition(familiar.score(hit) > familiar.score(deep))
        precondition(explore.score(deep) > explore.score(hit))
        precondition(balanced.score(hit) == balanced.score(deep))
        var liked = hit
        liked.weight = 1.3
        precondition(balanced.score(liked) > balanced.score(hit), "weight must raise the score")
    }

    static func vibePolicy() {
        let lone = RadioVibePolicy.score(ring: .near, rank: 0, sourceCount: 1)
        let agreed = RadioVibePolicy.score(ring: .near, rank: 0, sourceCount: 3)
        precondition(agreed > lone, "consensus must raise vibe")
        precondition(RadioVibePolicy.score(ring: .anchor, rank: 0, sourceCount: 10) <= 1)
        precondition(RadioVibePolicy.score(ring: .discovery, rank: 50, sourceCount: 0, hops: 20) >= 0)
        precondition(RadioVibePolicy.score(ring: .anchor, rank: 0, sourceCount: 1)
            > RadioVibePolicy.score(ring: .discovery, rank: 0, sourceCount: 1))
        precondition(RadioVibePolicy.score(ring: .near, rank: 0, sourceCount: 1, hops: 1) < lone,
                     "each hop away from the seed lowers vibe")
    }

    static func bufferPolicy() {
        precondition(RadioBufferPolicy.picksNeeded(ahead: 0) == 8)
        precondition(RadioBufferPolicy.picksNeeded(ahead: 4) == 4)
        precondition(RadioBufferPolicy.picksNeeded(ahead: 5) == 0)
        precondition(RadioBufferPolicy.shouldExpand(unused: 10, ahead: 8, secondsSinceLastExpansion: 60))
        precondition(!RadioBufferPolicy.shouldExpand(unused: 10, ahead: 8, secondsSinceLastExpansion: 5))
        precondition(!RadioBufferPolicy.shouldExpand(unused: 120, ahead: 8, secondsSinceLastExpansion: 600))
        precondition(RadioBufferPolicy.shouldExpand(unused: 0, ahead: 0, secondsSinceLastExpansion: 5),
                     "an empty queue must not wait for the long cooldown")
        precondition(!RadioBufferPolicy.shouldExpand(unused: 0, ahead: 0, secondsSinceLastExpansion: 1),
                     "but must not hammer the network either")
    }

    // MARK: - Phase 2: feedback

    static func likeBoostsAndBecomesSeed() {
        var policy = RadioFeedbackPolicy()
        let decision = policy.liked(key: "song", artist: "a")
        precondition(policy.weight(for: "a") == RadioFeedbackPolicy.likeBoost)
        precondition(decision.expandAroundKey == "song", "a liked song becomes a secondary seed")
        precondition(decision.rebuildUpcoming && !decision.recenter)
        precondition(policy.lastGoodKey == "song")
        precondition(policy.weight(for: "other") == 1, "other artists are untouched")
    }

    static func earlySkipsRemoveAnArtist() {
        var policy = RadioFeedbackPolicy()
        let first = policy.skipped(key: "s1", artist: "a", at: 5)
        precondition(first.rebuildUpcoming)
        precondition(abs(policy.weight(for: "a") - RadioFeedbackPolicy.earlySkipPenalty) < 0.0001)
        precondition(!policy.isRemoved("a"), "one early skip is not enough")
        _ = policy.completed(key: "s2")
        _ = policy.skipped(key: "s3", artist: "a", at: 12)
        precondition(policy.isRemoved("a"), "two early skips remove the artist")

        // A later like brings the artist back.
        _ = policy.liked(key: "s4", artist: "a")
        precondition(!policy.isRemoved("a"))
        precondition(!policy.isRemoved(""), "unknown artists are never removed")
    }

    static func lateSkipIsWeakAndBreaksTheStreak() {
        var policy = RadioFeedbackPolicy()
        _ = policy.skipped(key: "s1", artist: "a", at: 3)
        _ = policy.skipped(key: "s2", artist: "b", at: 4)
        let late = policy.skipped(key: "s3", artist: "c", at: 95)
        precondition(late == RadioFeedbackDecision(), "a late skip changes nothing upcoming")
        precondition(abs(policy.weight(for: "c") - RadioFeedbackPolicy.lateSkipPenalty) < 0.0001)
        precondition(policy.consecutiveEarlySkips == 0, "a late skip breaks the early-skip streak")
        precondition(!policy.isRemoved("c"))
    }

    static func threeEarlySkipsRecenter() {
        var policy = RadioFeedbackPolicy()
        policy.completed(key: "good")
        _ = policy.skipped(key: "s1", artist: "a", at: 2)
        _ = policy.skipped(key: "s2", artist: "b", at: 2)
        let third = policy.skipped(key: "s3", artist: "c", at: 2)
        precondition(third.recenter, "three early skips in a row re-center")
        precondition(third.recenterKey == "good", "re-center on the last good song")
        precondition(policy.consecutiveEarlySkips == 0, "the streak restarts after a re-center")

        var fresh = RadioFeedbackPolicy()
        _ = fresh.skipped(key: "s1", artist: "a", at: 1)
        _ = fresh.skipped(key: "s2", artist: "b", at: 1)
        let seedRecenter = fresh.skipped(key: "s3", artist: "c", at: 1)
        precondition(seedRecenter.recenter && seedRecenter.recenterKey == nil, "nothing good yet: the seed")

        var broken = RadioFeedbackPolicy()
        _ = broken.skipped(key: "s1", artist: "a", at: 1)
        _ = broken.skipped(key: "s2", artist: "b", at: 1)
        broken.completed(key: "ok")
        let afterBreak = broken.skipped(key: "s3", artist: "c", at: 1)
        precondition(!afterBreak.recenter, "a finished song breaks the streak")
    }

    static func weightsStayBounded() {
        var policy = RadioFeedbackPolicy()
        for index in 0..<20 {
            _ = policy.liked(key: "l\(index)", artist: "a")
            _ = policy.skipped(key: "s\(index)", artist: "b", at: 200)
        }
        precondition(policy.weight(for: "a") <= RadioFeedbackPolicy.maximumWeight)
        precondition(policy.weight(for: "b") >= RadioFeedbackPolicy.minimumWeight)
    }

    static func focusLeadsTheNextPicks() {
        let pool = widePool()
        var picker = RadioPicker()
        picker.focus = ["r1-a3", "r1-a4", "r2-a7"]
        picker.focusRemaining = 4
        var generator = SplitMix64(state: 11)
        let focused = picker.pick(4, from: pool, using: &generator)
        precondition(
            focused.allSatisfy { picker.focus.contains($0.artistKey) },
            "re-centred picks come from the focus"
        )
        for index in 1..<focused.count {
            precondition(focused[index].artistKey != focused[index - 1].artistKey, "focus keeps artist variety")
        }
        precondition(picker.focusRemaining == 0)
        let after = picker.pick(10, from: pool, using: &generator)
        precondition(after.contains { !picker.focus.contains($0.artistKey) }, "focus ends after its picks")
    }

    static func releaseLetsASongComeBack() {
        let pool = [RadioCandidate(key: "only", artistKey: "a", ring: .near, vibe: 0.7, popularity: 0.5)]
        var picker = RadioPicker()
        var generator = SplitMix64(state: 5)
        precondition(picker.next(from: pool, using: &generator)?.key == "only")
        precondition(picker.ringCounts[1] == 1)
        picker.release("only", ring: .near)
        precondition(picker.ringCounts[1] == 0 && !picker.used.contains("only"))
        picker.artistHistory = []
        precondition(
            picker.next(from: pool, using: &generator)?.key == "only",
            "a released song can be picked again"
        )
    }

    // MARK: - Phase 3: lead-in and controls

    static func leadInStartsSafe() {
        let pool = widePool()
        for discovery in RadioDiscovery.allCases {
            var picker = RadioPicker(tuning: RadioTuning(discovery: discovery))
            var generator = SplitMix64(state: 21)
            let first = picker.pick(RadioPicker.leadInCount, from: pool, using: &generator)
            precondition(first.count == RadioPicker.leadInCount)
            precondition(first.allSatisfy { $0.ring != .discovery }, "\(discovery): no discovery in the lead-in")
            let rest = picker.pick(40, from: pool, using: &generator)
            precondition(rest.contains { $0.ring == .discovery }, "\(discovery): discovery opens after the lead-in")
        }

        // A seed with nothing safe still gets a station.
        let onlyDiscovery = pool.filter { $0.ring == .discovery }
        var picker = RadioPicker()
        var generator = SplitMix64(state: 2)
        precondition(picker.pick(3, from: onlyDiscovery, using: &generator).count == 3)
    }

    static func tuningChangesTheNextPicks() {
        let pool = widePool()
        var picker = RadioPicker(tuning: RadioTuning(discovery: .familiar))
        var generator = SplitMix64(state: 8)
        _ = picker.pick(30, from: pool, using: &generator)
        let before = picker.ringCounts[2]
        picker.tuning.discovery = .explore
        _ = picker.pick(30, from: pool, using: &generator)
        let added = picker.ringCounts[2] - before
        precondition(added >= 12, "switching to Explore must lean the next picks to discovery, got \(added)")
    }

    // MARK: - Phase 4: energy

    static func energyReadings() {
        precondition(RadioEnergyPolicy.foldedBPM(60) == 120, "half tempo folds up")
        precondition(RadioEnergyPolicy.foldedBPM(200) == 100, "double tempo folds down")
        precondition(RadioEnergyPolicy.foldedBPM(0) == nil && RadioEnergyPolicy.foldedBPM(.nan) == nil)

        let slow = RadioEnergyPolicy.fromTempo(bpm: 75, gain: nil) ?? -1
        let mid = RadioEnergyPolicy.fromTempo(bpm: 120, gain: nil) ?? -1
        let fast = RadioEnergyPolicy.fromTempo(bpm: 175, gain: nil) ?? -1
        precondition(slow < mid && mid < fast, "faster tempo means more energy")
        precondition((0...1).contains(slow) && (0...1).contains(fast))

        let quiet = RadioEnergyPolicy.fromTempo(bpm: 120, gain: -4) ?? -1
        let loud = RadioEnergyPolicy.fromTempo(bpm: 120, gain: -12) ?? -1
        precondition(loud > quiet, "a louder master (more negative gain) means more energy")
        precondition(RadioEnergyPolicy.fromTempo(bpm: 120, gain: 0) == mid, "gain 0 means unknown")

        precondition(RadioEnergyPolicy.fromTags(["Reggaeton", "latin"]) == 0.75)
        precondition(RadioEnergyPolicy.fromTags(["acoustic", "Singer-Songwriter"]) == 0.3)
        precondition(RadioEnergyPolicy.fromTags(["latin", "pop"]) == nil, "neutral tags give no guess")

        // An unmeasured seed borrows the median of its measured neighbours.
        precondition(RadioEnergyPolicy.neighbourEstimate([0.6, 0.7]) == nil, "too few neighbours")
        precondition(RadioEnergyPolicy.neighbourEstimate([0.6, 0.9, 0.7]) == 0.7, "odd count: the middle value")
        let even = RadioEnergyPolicy.neighbourEstimate([0.2, 0.6, 0.7, 0.8]) ?? -1
        precondition(abs(even - 0.65) < 0.000_001, "even count: mean of the two middle values")
        let robust = RadioEnergyPolicy.neighbourEstimate([0.7, 0.72, 0.68, 0.05]) ?? 0
        precondition(robust > 0.6, "one odd song can't drag the estimate")
        precondition(RadioEnergyPolicy.neighbourEstimate([.nan, 0.5, 0.6]) == nil, "non-finite values don't count")
    }

    static func energyTargetAndPenalty() {
        let seed = 0.5
        let calmer = RadioEnergyPolicy.target(seed: seed, shift: .calmer)
        let same = RadioEnergyPolicy.target(seed: seed, shift: .same)
        let more = RadioEnergyPolicy.target(seed: seed, shift: .more)
        precondition(calmer < same && same < more)
        precondition(RadioEnergyPolicy.target(seed: 0.95, shift: .more) == 1, "targets stay in 0...1")

        precondition(RadioEnergyPolicy.penalty(energy: 0.6, target: 0.5) == 0, "within tolerance: no penalty")
        precondition(RadioEnergyPolicy.penalty(energy: 0.9, target: 0.5) > 0)
        precondition(RadioEnergyPolicy.penalty(energy: nil, target: 0.5) == 0, "unknown energy is neutral")
        precondition(RadioEnergyPolicy.penalty(energy: 0.9, target: nil) == 0)

        precondition(RadioEnergyPolicy.allowsJump(from: 0.4, to: 0.65))
        precondition(!RadioEnergyPolicy.allowsJump(from: 0.2, to: 0.8))
        precondition(RadioEnergyPolicy.allowsJump(from: nil, to: 0.8))
    }

    /// 24 artists x 6 songs with energies spread over 0...1: enough for a
    /// smooth path to exist at every step.
    static func energyPool() -> [RadioCandidate] {
        var pool: [RadioCandidate] = []
        for artist in 0..<24 {
            for track in 0..<6 {
                pool.append(RadioCandidate(
                    key: "e\(artist)-\(track)",
                    artistKey: "e\(artist)",
                    ring: .near,
                    vibe: 0.7,
                    popularity: 0.5,
                    energy: Double((artist * 6 + track) % 11) / 10
                ))
            }
        }
        return pool
    }

    static func pickerKeepsEnergyFluent() {
        var picker = RadioPicker()
        picker.lastEnergy = 0.5
        var generator = SplitMix64(state: 13)
        var previous = 0.5
        for step in 0..<30 {
            guard let pick = picker.next(from: energyPool(), using: &generator), let energy = pick.energy else {
                preconditionFailure("energy pool ran dry at \(step)")
            }
            precondition(abs(energy - previous) <= RadioEnergyPolicy.maxJump + 0.000_001,
                         "jump from \(previous) to \(energy) at \(step)")
            previous = energy
        }
    }

    static func pickerFollowsTheEnergyTarget() {
        var calm = RadioPicker()
        calm.targetEnergy = 0.2
        calm.lastEnergy = 0.2
        var energetic = RadioPicker()
        energetic.targetEnergy = 0.8
        energetic.lastEnergy = 0.8
        var generator = SplitMix64(state: 17)
        let calmPicks = calm.pick(20, from: energyPool(), using: &generator)
        let energeticPicks = energetic.pick(20, from: energyPool(), using: &generator)
        let calmAverage = calmPicks.compactMap(\.energy).reduce(0, +) / Double(calmPicks.count)
        let energeticAverage = energeticPicks.compactMap(\.energy).reduce(0, +) / Double(energeticPicks.count)
        precondition(calmAverage < 0.4, "calm target average \(calmAverage)")
        precondition(energeticAverage > 0.6, "energetic target average \(energeticAverage)")
    }

    /// A salsa seed next to reggaeton album mates: songs whose own energy
    /// matches the seed open the station, even with a lower vibe.
    static func leadInPrefersConfirmedEnergy() {
        var pool: [RadioCandidate] = []
        for index in 0..<8 {
            // Album mates of another sound: high vibe, energy far from the seed.
            pool.append(RadioCandidate(
                key: "album\(index)", artistKey: "seed", ring: .near, vibe: 0.9, popularity: 0.5, energy: 0.9
            ))
            // Related artists that match the seed's energy.
            pool.append(RadioCandidate(
                key: "match\(index)", artistKey: "m\(index)", ring: .near, vibe: 0.7, popularity: 0.5, energy: 0.45
            ))
        }
        var picker = RadioPicker()
        picker.targetEnergy = 0.5
        var generator = SplitMix64(state: 3)
        let opening = picker.pick(RadioPicker.leadInCount, from: pool, using: &generator)
        precondition(opening.count == RadioPicker.leadInCount)
        precondition(opening.allSatisfy { $0.key.hasPrefix("match") }, "the opening must match the seed's energy")
    }

    // MARK: - Per-song genre

    static func genrePolicy() {
        precondition(RadioGenrePolicy.normalize("  Música Tropical ") == "musica tropical")
        precondition(RadioGenrePolicy.normalize("") == nil && RadioGenrePolicy.normalize(nil) == nil)
        precondition(RadioGenrePolicy.matches("Salsa y Tropical", "salsa y tropical") == true)
        precondition(RadioGenrePolicy.matches("Salsa y Tropical", "Urbano latino") == false)
        precondition(RadioGenrePolicy.matches(nil, "Urbano latino") == nil)
        precondition(RadioGenrePolicy.adjustment(genre: "Pop", target: "Pop") > 0)
        precondition(RadioGenrePolicy.adjustment(genre: "Pop", target: "Rock") < 0)
        precondition(RadioGenrePolicy.adjustment(genre: nil, target: "Rock") == 0, "unknown genre is neutral")

        var picker = RadioPicker()
        picker.targetGenre = "Salsa y Tropical"
        picker.targetEnergy = 0.5
        let sameGenre = RadioCandidate(
            key: "a", artistKey: "a", ring: .near, vibe: 0.7, popularity: 0.5, genre: "Salsa y Tropical"
        )
        let otherGenreRightEnergy = RadioCandidate(
            key: "b", artistKey: "b", ring: .near, vibe: 0.7, popularity: 0.5, energy: 0.5, genre: "Urbano latino"
        )
        let unknown = RadioCandidate(key: "c", artistKey: "c", ring: .near, vibe: 0.7, popularity: 0.5)
        precondition(picker.isConfirmed(sameGenre))
        precondition(!picker.isConfirmed(otherGenreRightEnergy), "a known different genre is never confirmed")
        precondition(!picker.isConfirmed(unknown), "no data is not a confirmation")
        precondition(picker.score(sameGenre) > picker.score(otherGenreRightEnergy))
    }

    /// Every source's names land in one vocabulary.
    static func genreFamilies() {
        let cases: [(String, String)] = [
            // Apple (US storefront)
            ("Hip-Hop/Rap", "hip-hop"), ("R&B/Soul", "r&b"), ("Urbano latino", "latin-urban"),
            ("Salsa y Tropical", "tropical"), ("Música Mexicana", "regional-mexican"), ("Pop Latino", "latin-pop"),
            ("Latin", "latin"), ("Reggae", "reggae"), ("Singer/Songwriter", "folk"), ("Alternative", "alternative"),
            ("Hard Rock", "rock"), ("Dance", "electronic"), ("Children's Music", "children"),
            ("Christian & Gospel", "christian"), ("K-Pop", "kpop"), ("Latin Jazz", "jazz"),
            ("Rock y Alternativo", "alternative"),
            // Deezer
            ("Rap/Hip Hop", "hip-hop"), ("Soul & Funk", "r&b"), ("Latin Music", "latin"),
            ("Traditional Mexicano", "regional-mexican"), ("Films/Games", "soundtrack"), ("Electro", "electronic"),
            ("African Music", "african"), ("Brazilian Music", "brazilian"), ("Asian Music", "asian"),
            ("Kids", "children"),
            // MusicBrainz tags
            ("roots reggae", "reggae"), ("dancehall", "dancehall"), ("reggaeton", "latin-urban"),
            ("dance-pop", "pop"), ("tropical house", "electronic"), ("pop punk", "punk"), ("indie rock", "alternative"),
            ("trip hop", "electronic"), ("contemporary r&b", "r&b"), ("ska punk", "punk"), ("lovers rock", "reggae")
        ]
        for (name, id) in cases {
            precondition(RadioGenreFamilies.classify(name)?.id == id, "\(name) should be \(id)")
        }
        // Whole words only.
        precondition(RadioGenreFamilies.classify("Reggaeton")?.id != "reggae")
        precondition(RadioGenreFamilies.classify("Dancehall")?.id != "electronic")
        precondition(RadioGenreFamilies.classify("Rocksteady")?.id == "reggae")
        // QA, Dec 1: the model's "Rhythm & Blues" is R&B, not blues; and
        // tag names the families missed.
        func family(_ name: String) -> String? { RadioGenreFamilies.classify(name)?.id }
        precondition(family("Rhythm & Blues") == "r&b" && family("Delta Blues") == "blues")
        precondition(family("trap en español") == "latin-urban" && family("Neoperreo") == "latin-urban")
        precondition(family("trap") == "hip-hop" && family("phonk") == "hip-hop")
        precondition(family("funk brasileño") == "brazilian" && family("liquid funk") == "electronic")
        precondition(family("moombahton") == "electronic" && family("funk") == "r&b")
        // Names that say nothing about the music.
        for name in ["Music", "Holiday", "Comedy", "Vocal", "Instrumental", "seen live", "jamaican", "", "  "] {
            precondition(RadioGenreFamilies.classify(name) == nil, "\(name) is not a genre")
        }
        // Stored ids round-trip.
        for (id, family) in RadioGenreFamilies.byID {
            precondition(RadioGenreFamilies.classify(id) == family, "\(id) must classify as itself")
        }

        // Relations.
        precondition(RadioGenrePolicy.matches("Salsa y Tropical", "Urbano latino") == false, "salsa is not reggaeton")
        precondition(RadioGenrePolicy.matches("Latin Music", "Salsa y Tropical") == nil, "a coarse genre can't tell")
        precondition(RadioGenrePolicy.matches("Metal", "Alternative") == nil, "rock siblings blend")
        precondition(RadioGenrePolicy.matches("Reggae", "dancehall") == nil, "reggae siblings blend")
        precondition(RadioGenrePolicy.matches("Hip-Hop/Rap", "R&B/Soul") == nil)
        precondition(RadioGenrePolicy.matches("Reggae", "Pop") == false)
        precondition(RadioGenrePolicy.matches("Reggae", "Hip-Hop/Rap") == false)
        precondition(RadioGenrePolicy.matches("Roots Reggae", "Reggae") == true)
        precondition(RadioGenrePolicy.matches("K-Pop", "J-Pop") == false)
        precondition(RadioGenrePolicy.matches("Holiday", "Pop") == nil, "an unknown name is neutral")

        // The seed artist's songs: groups first, then a family when they agree.
        precondition(RadioGenrePolicy.consensus(["Reggae", "Dancehall", "Reggae"]) == "reggae")
        precondition(RadioGenrePolicy.consensus(["Salsa y Tropical", "Urbano latino", "Latin Music"]) == "latin",
                     "a mixed latin artist keeps the coarse family")
        precondition(RadioGenrePolicy.consensus(["Salsa", "Salsa y Tropical", "Latin Music"]) == "tropical")
        precondition(RadioGenrePolicy.adoptedTarget(current: nil, neighbours: "reggae") == "reggae")
        precondition(RadioGenrePolicy.adoptedTarget(current: "latin", neighbours: "tropical") == "tropical")
        precondition(RadioGenrePolicy.adoptedTarget(current: "tropical", neighbours: "latin-urban") == nil,
                     "a precise target is never overruled")
        precondition(RadioGenrePolicy.adoptedTarget(current: "latin", neighbours: "pop") == nil)
        precondition(RadioGenrePolicy.adoptedTarget(current: "latin", neighbours: nil) == nil)
    }

    /// Sources vote: precise beats coarse, more weight beats less.
    static func genreVotes() {
        let apple = RadioGenreFamilies.votes(from: ["Pop"], source: .apple)
        let deezer = RadioGenreFamilies.votes(from: ["Reggae"], source: .deezer)
        let tags = RadioGenreFamilies.votes(from: ["reggae", "roots reggae", "jamaican", "ska"], source: .musicbrainz)
        precondition(tags.count == 3, "unknown tags are skipped")
        precondition(tags[0].weight > tags[1].weight, "the top tag counts the most")
        precondition(RadioGenreFamilies.resolve(apple)?.id == "pop")
        precondition(RadioGenreFamilies.resolve(apple + deezer + tags)?.id == "reggae", "two sources beat one")
        precondition(RadioGenreFamilies.resolve([]) == nil)

        // Deezer only knows "Latin Music"; Apple narrows it down.
        let coarse = RadioGenreFamilies.votes(from: ["Latin Music"], source: .deezer)
        let precise = RadioGenreFamilies.votes(from: ["Urbano latino"], source: .apple)
        precondition(RadioGenreFamilies.resolve(coarse)?.id == "latin")
        precondition(RadioGenreFamilies.resolve(coarse + precise)?.id == "latin-urban")

        var reading = RadioGenreReading()
        precondition(reading.needsMore && reading.family == nil)
        reading.add(coarse, from: .deezer)
        precondition(reading.needsMore, "a coarse answer asks for more")
        precondition(reading.hasTried(.deezer) && !reading.hasTried(.apple))
        reading.add(precise, from: .apple)
        precondition(!reading.needsMore && reading.family?.id == "latin-urban")
        precondition(reading.sources == ["deezer", "apple"])
        reading.add([], from: .musicbrainz)
        precondition(reading.hasTried(.musicbrainz), "a source without an answer still counts as asked")
        reading.add(precise, from: .apple)
        precondition(reading.votes.count == 2, "asking a source again replaces its votes")

        let encoded = try? JSONEncoder().encode(reading)
        let decoded = encoded.flatMap { try? JSONDecoder().decode(RadioGenreReading.self, from: $0) }
        precondition(decoded == reading, "readings survive the disk cache")
    }

    /// Cheap sources first; seeds ask the two fast ones together.
    static func genreLookupRounds() {
        let empty = RadioGenreReading()
        precondition(RadioGenreLookup.cacheOnly.rounds(for: empty).isEmpty)
        precondition(RadioGenreLookup.light.rounds(for: empty) == [[.deezer]])
        precondition(RadioGenreLookup.standard.rounds(for: empty) == [[.deezer], [.apple]])
        let seedRounds = RadioGenreLookup.seed.rounds(for: empty)
        precondition(seedRounds == [[.apple, .deezer, .recording, .audio], [.musicbrainz]],
                     "seeds ask Apple, Deezer and the per-song sources together, then the artist")
        precondition(!RadioGenreLookup.standard.allows(.recording), "only seeds ask for the recording")
        precondition(!RadioGenreLookup.standard.allows(.audio), "only seeds are listened to")

        var seedAsked = RadioGenreReading()
        seedAsked.add([], from: .apple)
        seedAsked.add([], from: .deezer)
        seedAsked.add([], from: .musicbrainz)
        precondition(RadioGenreLookup.seed.rounds(for: seedAsked) == [[.recording, .audio]],
                     "a reading cached before recordings existed still asks the recording")

        var asked = RadioGenreReading()
        asked.add(RadioGenreFamilies.votes(from: ["Reggae"], source: .deezer), from: .deezer)
        precondition(RadioGenreLookup.standard.rounds(for: asked) == [[.apple]], "only untried sources")

        // One of the next songs asks Apple even when its artist's tags
        // already gave it a genre, and Apple's entry for the song outweighs
        // them (Manuel Turizo's "La Bachata" against his reggaeton tags).
        var tagged = RadioGenreReading()
        tagged.add(RadioGenreFamilies.votes(from: ["Latin Music"], source: .deezer), from: .deezer)
        tagged.add(
            RadioGenreFamilies.votes(from: ["reggaeton", "latin trap", "latin pop"], source: .musicbrainz),
            from: .musicbrainz
        )
        precondition(!tagged.needsMore && tagged.family?.id == "latin-urban")
        precondition(RadioGenreLookup.standard.rounds(for: tagged) == [[.apple]])
        precondition(RadioGenreLookup.upcoming.rounds(for: tagged) == [[.apple]], "the next songs ask Apple")
        precondition(!RadioGenreLookup.upcoming.allows(.audio) && !RadioGenreLookup.upcoming.allows(.musicbrainz))
        tagged.add(RadioGenreFamilies.votes(from: ["Pop Latino"], source: .apple), from: .apple)
        precondition(tagged.family?.id == "latin-pop", "the song's own entry beats its artist's tags")
        precondition(RadioGenreLookup.light.rounds(for: asked).isEmpty)
    }

    // MARK: - Brain B3: the radio learns

    static func brainPlan() {
        // No conclusions: exactly Radio v2.
        let neutral = RadioBrainPlan(profile: ListenerProfile())
        precondition(neutral == .neutral)
        precondition(neutral.tuning == RadioTuning() && neutral.opening == .normal)
        precondition(neutral.maxJump == RadioEnergyPolicy.maxJump && neutral.notes.isEmpty)
        precondition(neutral.summary.contains("plays as Radio v2"))
        let fresh = RadioPicker()
        precondition(fresh.opening == .normal && fresh.maxJump == RadioEnergyPolicy.maxJump && fresh.isOpening)

        func conclusion<Value: Equatable & Sendable>(
            _ value: Value,
            scope: String = "overall"
        ) -> BrainConclusion<Value> {
            BrainConclusion(value: value, evidence: 50, reason: "because", scope: scope)
        }

        // The lean sets Discovery; a neutral lean changes nothing.
        var explorer = ListenerProfile()
        explorer.discovery = conclusion(BrainDiscoveryLean.explore, scope: "weekday nights")
        let explore = RadioBrainPlan(profile: explorer)
        precondition(explore.tuning.discovery == .explore)
        precondition(explore.summary.contains("discovery explore") && explore.summary.contains("weekday nights"))
        var undecided = ListenerProfile()
        undecided.discovery = conclusion(BrainDiscoveryLean.neutral)
        precondition(RadioBrainPlan(profile: undecided) == .neutral, "a neutral lean is Radio v2")

        // What the listener keeps choosing beats the lean, even the default.
        var chooser = explorer
        chooser.controls["discovery"] = conclusion("familiar")
        precondition(RadioBrainPlan(profile: chooser).tuning.discovery == .familiar)
        chooser.controls["discovery"] = conclusion("balanced")
        let kept = RadioBrainPlan(profile: chooser)
        precondition(kept.tuning.discovery == .balanced && kept.notes.isEmpty)
        chooser.controls["variety"] = conclusion("varied")
        chooser.controls["energy"] = conclusion("calmer")
        let varied = RadioBrainPlan(profile: chooser)
        precondition(varied.tuning.variety == .varied)
        precondition(varied.tuning.energy == .same, "the Energy habit is not applied in B3")
        chooser.controls["variety"] = conclusion("nonsense")
        precondition(RadioBrainPlan(profile: chooser).tuning.variety == .balanced, "unknown values are ignored")

        // Opening and fluency.
        var skipper = ListenerProfile()
        skipper.opening = conclusion(BrainOpeningCaution.safer)
        precondition(RadioBrainPlan(profile: skipper).opening == .safer)
        skipper.opening = conclusion(BrainOpeningCaution.verySafe)
        precondition(RadioBrainPlan(profile: skipper).opening == .verySafe)
        skipper.opening = conclusion(BrainOpeningCaution.normal)
        precondition(RadioBrainPlan(profile: skipper) == .neutral)
        var sensitive = ListenerProfile()
        sensitive.energyTolerance = conclusion(0.15)
        precondition(RadioBrainPlan(profile: sensitive).maxJump == 0.15)
        sensitive.energyTolerance = conclusion(0.25)
        precondition(RadioBrainPlan(profile: sensitive) == .neutral, "today's tolerance changes nothing")

        // The diagnostics say what the brain did.
        var input = RadioDiagnosticsInput()
        input.isActive = true
        input.brainPlan = explore.summary
        precondition(RadioDiagnostics(input).report.contains("Brain: discovery explore"))
        precondition(!RadioDiagnostics(RadioDiagnosticsInput()).report.contains("Brain:"))
    }

    static func saferOpeningAndSmootherJumps() {
        // Discovery songs sound great but are new: a safer opening holds them back longer.
        var pool: [RadioCandidate] = []
        for index in 0..<20 {
            pool.append(RadioCandidate(
                key: "d\(index)", artistKey: "d\(index)", ring: .discovery, vibe: 0.95, popularity: 0.5
            ))
            pool.append(RadioCandidate(
                key: "n\(index)", artistKey: "n\(index)", ring: .near, vibe: 0.6, popularity: 0.5
            ))
        }
        var tuning = RadioTuning()
        tuning.discovery = .explore
        var generator = SplitMix64(state: 21)
        var normal = RadioPicker(tuning: tuning)
        let normalPicks = normal.pick(8, from: pool, using: &generator)
        precondition(normalPicks.prefix(5).allSatisfy { $0.ring != .discovery })
        precondition(normalPicks[5].ring == .discovery, "after a normal opening discovery comes in")

        for opening in [RadioOpening.safer, .verySafe] {
            var careful = RadioPicker(tuning: tuning)
            careful.opening = opening
            let picks = careful.pick(opening.songs + 1, from: pool, using: &generator)
            precondition(picks.prefix(opening.songs).allSatisfy { $0.ring != .discovery }, "the opening stays safe")
            precondition(picks[opening.songs].ring == .discovery, "then the radio opens up as usual")
        }

        // A listener who skips after big jumps gets smaller ones.
        precondition(RadioEnergyPolicy.allowsJump(from: 0.5, to: 0.7))
        precondition(!RadioEnergyPolicy.allowsJump(from: 0.5, to: 0.7, limit: 0.15))
        let far = RadioCandidate(key: "far", artistKey: "far", ring: .near, vibe: 0.9, popularity: 0.5, energy: 0.7)
        let close = RadioCandidate(
            key: "close", artistKey: "close", ring: .near, vibe: 0.5, popularity: 0.5, energy: 0.6
        )
        for state in 0..<10 {
            var smooth = RadioPicker()
            smooth.maxJump = 0.15
            smooth.lastEnergy = 0.5
            var seeded = SplitMix64(state: UInt64(state))
            precondition(smooth.next(from: [far, close], using: &seeded)?.key == "close", "only the small jump fits")
        }
    }

    // MARK: - Brain B4c: one engine

    static func recommendEngine() {
        // Merging: a song several sources agree on keeps its closest ring and rises.
        let far = RadioCandidate(key: "s1", artistKey: "x", ring: .discovery, vibe: 0.6, popularity: 0.5)
        var close = RadioCandidate(key: "s1", artistKey: "x", ring: .near, vibe: 0.5, popularity: 0.5)
        close.coListened = true
        let strong = RadioCandidate(key: "s2", artistKey: "y", ring: .near, vibe: 0.98, popularity: 0.5)
        let merged = BrainRecommendPolicy.merge([[far, strong], [close, strong], [far]])
        precondition(merged.map(\.key) == ["s1", "s2"], "one entry per song, in order of first appearance")
        precondition(merged[0].ring == .near && merged[0].coListened, "the closest ring wins; co-listening is kept")
        precondition(abs(merged[0].vibe - 0.7) < 0.000_1, "best vibe plus 0.05 for each extra source")
        precondition(merged[1].vibe == 1, "never above 1")
        precondition(BrainRecommendPolicy.merge([[far, far]]).first?.vibe == 0.6, "a source counts once")
        precondition(BrainRecommendPolicy.merge([]).isEmpty)

        // Choosing: never excluded or blocked; fresh first; tired only to reach the minimum.
        func candidate(_ key: String, vibe: Double) -> RadioCandidate {
            RadioCandidate(key: key, artistKey: "artist-\(key)", ring: .near, vibe: vibe, popularity: 0.5)
        }
        let pool = [
            candidate("seed", vibe: 0.99), candidate("blocked", vibe: 0.98),
            candidate("t1", vibe: 0.97), candidate("t2", vibe: 0.96),
            candidate("f1", vibe: 0.6), candidate("f2", vibe: 0.6), candidate("f3", vibe: 0.6)
        ]
        var objective = BrainObjective.dailyDiscover
        objective.excluding = ["seed"]
        objective.count = 3
        objective.minimum = 3
        var generator = SplitMix64(state: 5)
        let tired: Set<String> = ["t1", "t2"]
        let enough = BrainRecommendPolicy.choose(
            from: pool, objective: objective,
            isBlocked: { $0.key == "blocked" }, isTired: { tired.contains($0.key) }, using: &generator
        ).map(\.key)
        precondition(Set(enough) == ["f1", "f2", "f3"], "enough fresh songs: nothing tired, blocked or excluded")

        objective.count = 5
        objective.minimum = 5
        let topped = BrainRecommendPolicy.choose(
            from: pool, objective: objective,
            isBlocked: { $0.key == "blocked" }, isTired: { tired.contains($0.key) }, using: &generator
        ).map(\.key)
        precondition(topped.count == 5 && Set(topped) == ["f1", "f2", "f3", "t1", "t2"], "tired songs fill up")
        precondition(Set(topped.prefix(3)) == ["f1", "f2", "f3"], "fresh songs come first")
        precondition(!topped.contains("blocked") && !topped.contains("seed"), "blocks are law, seeds never return")

        // Ready-made lists (AI picks, taste search) become candidates, one per song.
        let listed = BrainRecommendPolicy.listCandidates(
            [(key: "a1", artists: ["bad bunny", "jhayco"]), (key: "a1", artists: ["bad bunny"]),
             (key: "", artists: ["nobody"]), (key: "a2", artists: [])],
            ring: .near,
            vibe: 0.8
        )
        precondition(listed.map(\.key) == ["a1", "a2"], "no duplicates, no empty keys")
        precondition(listed[0].artistKey == "bad bunny" && listed[0].otherArtistKeys == ["jhayco"])
        precondition(listed[0].artistKeys == ["bad bunny", "jhayco"], "guests count for blocks and variety")
        precondition(listed.allSatisfy { $0.ring == .near && $0.vibe == 0.8 })
        // An AI pick a station also brings rises above both.
        let station = [RadioCandidate(key: "a1", artistKey: "bad bunny", ring: .anchor, vibe: 0.7, popularity: 0.5)]
        let agreed = BrainRecommendPolicy.merge([listed, station])
        precondition(agreed[0].ring == .anchor && abs(agreed[0].vibe - 0.85) < 0.000_1)

        // The objectives screens ask for.
        precondition(BrainObjective.surprise.shelf == .surprise && BrainObjective.surprise.count == 30)
        precondition(BrainObjective.surprise.minimum == 10)
        precondition(BrainObjective.forYou.shelf == .forYou && BrainObjective.forYou.minimum == 8)
        let similar = BrainObjective.similar(limit: 8)
        precondition(similar.shelf == nil && similar.count == 8 && similar.minimum == 8)
        precondition(similar.tuning.variety == .varied && similar.opening == .normal)
        precondition(BrainObjective.dailyDiscover.shelf == .dailyDiscover && BrainObjective.dailyDiscover.count == 10)
    }

    /// Bug 7: a salsa song by a reggaeton artist (BAILE INoLVIDABLE) got a
    /// reggaeton station, because only the artist's tags answered.
    static func songGenreBeatsItsArtist() {
        let artistTags = ["reggaeton", "latin trap", "urbano latino", "latin", "trap"]
        var outlier = RadioGenreReading()
        outlier.add([], from: .apple)
        outlier.add(RadioGenreFamilies.votes(from: ["salsa"], source: .recording), from: .recording)
        outlier.add(RadioGenreFamilies.votes(from: artistTags, source: .musicbrainz), from: .musicbrainz)
        precondition(outlier.songFamily?.id == "tropical")
        precondition(outlier.artistFamily?.id == "latin-urban")
        precondition(outlier.isOutlierForArtist, "salsa and reggaeton clash")
        precondition(outlier.verdict?.id == "tropical", "the song wins over its artist's many tags")
        precondition(outlier.summary == "apple no answer · recording tropical · musicbrainz latin-urban")

        var typical = RadioGenreReading()
        typical.add(RadioGenreFamilies.votes(from: ["reggaeton"], source: .recording), from: .recording)
        typical.add(RadioGenreFamilies.votes(from: artistTags, source: .musicbrainz), from: .musicbrainz)
        precondition(!typical.isOutlierForArtist && typical.verdict?.id == "latin-urban")

        var coarse = RadioGenreReading()
        coarse.add(RadioGenreFamilies.votes(from: ["latin"], source: .recording), from: .recording)
        coarse.add(RadioGenreFamilies.votes(from: artistTags, source: .musicbrainz), from: .musicbrainz)
        precondition(!coarse.isOutlierForArtist, "an umbrella answer can't tell")

        var appleOnly = RadioGenreReading()
        appleOnly.add(RadioGenreFamilies.votes(from: ["Salsa y Tropical"], source: .apple), from: .apple)
        appleOnly.add(RadioGenreFamilies.votes(from: artistTags, source: .musicbrainz), from: .musicbrainz)
        precondition(appleOnly.songFamily == nil, "Apple's genre is per album, not per song")
        precondition(!appleOnly.isOutlierForArtist)

        precondition(RadioGenreReading().summary == "not asked yet")
        precondition(RadioGenreSource.recording.weight > RadioGenreSource.apple.weight)
        precondition(RadioGenreSource.audio.weight > RadioGenreSource.recording.weight, "hearing beats reading")
        precondition(RadioGenreSource.audio.isPerSong && !RadioGenreSource.deezer.isPerSong)

        // The report says why a source had no answer.
        var noted = RadioGenreReading()
        noted.add([], from: .apple, note: "10 results, none matched")
        noted.add([], from: .recording, note: "not found")
        noted.add(RadioGenreFamilies.votes(from: ["Latin Music"], source: .deezer), from: .deezer, note: "ignored")
        precondition(noted.summary == "apple 10 results, none matched · recording not found · deezer latin")
        noted.add(RadioGenreFamilies.votes(from: ["salsa"], source: .recording), from: .recording)
        precondition(noted.notes?["recording"] == nil, "an answer clears the note")

        // QA, Dec 1 ("Guatauba", Plan B): MusicBrainz failed and the report
        // left it out. A failure shows, and the source is asked again.
        var failing = RadioGenreReading()
        failing.add(RadioGenreFamilies.votes(from: ["Latin Music"], source: .deezer), from: .deezer)
        failing.noteFailure("unreachable", for: .musicbrainz)
        precondition(!failing.hasTried(.musicbrainz), "asked again next time")
        precondition(RadioGenreLookup.seed.rounds(for: failing).contains([.musicbrainz]))
        precondition(failing.summary == "deezer latin · musicbrainz unreachable (will retry)", failing.summary)
        failing.add(RadioGenreFamilies.votes(from: artistTags, source: .musicbrainz), from: .musicbrainz)
        precondition(failing.summary == "deezer latin · musicbrainz latin-urban", failing.summary)
        var answered = failing
        answered.noteFailure("unreachable", for: .musicbrainz)
        precondition(answered == failing, "an answer already in stays")
        let encodedNotes = try? JSONEncoder().encode(noted)
        let decodedNotes = encodedNotes.flatMap { try? JSONDecoder().decode(RadioGenreReading.self, from: $0) }
        precondition(decodedNotes == noted, "notes survive the disk cache")
        let legacy = Data(#"{"votes":[],"tried":["apple"]}"#.utf8)
        precondition((try? JSONDecoder().decode(RadioGenreReading.self, from: legacy)) != nil,
                     "readings cached before notes still decode")

        // The audio model hears salsa first but also some reggaeton: the song
        // keeps its own genre, but it isn't called an outlier (careful).
        var mixed = RadioGenreReading()
        mixed.add(RadioGenreFamilies.votes(from: ["Salsa", "Reggaeton"], source: .audio), from: .audio)
        mixed.add(RadioGenreFamilies.votes(from: artistTags, source: .musicbrainz), from: .musicbrainz)
        precondition(mixed.verdict?.id == "tropical", "a precise per-song answer is the verdict")
        precondition(!mixed.isOutlierForArtist, "some reggaeton heard: not an outlier")

        var heard = RadioGenreReading()
        heard.add(RadioGenreFamilies.votes(from: ["Salsa", "Son Montuno"], source: .audio), from: .audio)
        heard.add(RadioGenreFamilies.votes(from: artistTags, source: .musicbrainz), from: .musicbrainz)
        precondition(heard.isOutlierForArtist && heard.verdict?.id == "tropical")

        // QA, Nov 30: the model hears Bad Bunny's salsa as trap (Discogs
        // files his music under hip hop). A neighbour of the artist's genre
        // confirms the artist: no outlier, and the album and artist decide.
        var trap = RadioGenreReading()
        trap.add([], from: .apple)
        trap.add([], from: .recording)
        trap.add(RadioGenreFamilies.votes(from: ["Cloud Rap", "Trap", "Pop Rap"], source: .audio), from: .audio)
        trap.add(RadioGenreFamilies.votes(from: ["Latin Music"], source: .deezer), from: .deezer)
        trap.add(RadioGenreFamilies.votes(from: artistTags, source: .musicbrainz), from: .musicbrainz)
        precondition(trap.songFamily?.id == "hip-hop")
        precondition(!trap.isOutlierForArtist, "trap next to reggaeton is no surprise")
        precondition(trap.verdict?.id == "latin-urban", "the album and artist are the more precise answer")
        guard let hipHop = RadioGenreFamilies.classify("hip-hop"),
              let urbano = RadioGenreFamilies.classify("reggaeton"),
              let salsaFamily = RadioGenreFamilies.classify("salsa") else {
            preconditionFailure("families")
        }
        precondition(RadioGenreFamilies.areNeighbours(hipHop, urbano))
        precondition(RadioGenreFamilies.areNeighbours(urbano, hipHop))
        precondition(!RadioGenreFamilies.areNeighbours(salsaFamily, urbano), "salsa is not reggaeton")
        precondition(!RadioGenreFamilies.areNeighbours(urbano, urbano), "a family is not its own neighbour")
        precondition(RadioGenreFamilies.neighbour(of: hipHop, inGroup: "latin")?.id == "latin-urban")
        precondition(RadioGenreFamilies.neighbour(of: salsaFamily, inGroup: "urban") == nil)

        // QA, Dec 1: the station assumed latin-urban, then heard salsa. That
        // clash makes the seed an outlier even without the artist's tags; a
        // refinement or a neighbour doesn't.
        precondition(RadioGenreFamilies.contradicts("latin-urban", "tropical"))
        precondition(!RadioGenreFamilies.contradicts("latin", "tropical"), "a refinement")
        precondition(!RadioGenreFamilies.contradicts("latin-urban", "hip-hop"), "neighbours")
        precondition(!RadioGenreFamilies.contradicts("latin-pop", "tropical"), "a bridge")
        precondition(!RadioGenreFamilies.contradicts(nil, "tropical"))
        precondition(!RadioGenreFamilies.contradicts("tropical", "tropical"))

        // QA, Nov 30: before the artist's tags arrived, only Deezer's "Latin
        // Music" was known and the seed started as hip-hop. Trap under a
        // Latin umbrella is Latin trap.
        var umbrella = RadioGenreReading()
        umbrella.add(RadioGenreFamilies.votes(from: ["Cloud Rap", "Trap"], source: .audio), from: .audio)
        umbrella.add(RadioGenreFamilies.votes(from: ["Latin Music"], source: .deezer), from: .deezer)
        precondition(umbrella.verdict?.id == "latin-urban")

        // QA, Nov 30: "El Cantante" (Héctor Lavoe), heard as salsa.
        var lavoe = RadioGenreReading()
        lavoe.add(RadioGenreFamilies.votes(from: ["Salsa y Tropical"], source: .apple), from: .apple)
        lavoe.add([], from: .recording, note: "no genres")
        lavoe.add(RadioGenreFamilies.votes(from: ["Salsa", "Guaguancó", "Afro-Cuban"], source: .audio), from: .audio)
        lavoe.add(RadioGenreFamilies.votes(from: ["Latin Music"], source: .deezer), from: .deezer)
        lavoe.add([], from: .musicbrainz, note: "no genres")
        precondition(lavoe.verdict?.id == "tropical" && !lavoe.isOutlierForArtist)
        precondition(lavoe.summary
            == "apple tropical · recording no genres · audio tropical · deezer latin · musicbrainz no genres")

        // An umbrella per-song answer doesn't override the album and artist.
        var vague = RadioGenreReading()
        vague.add(RadioGenreFamilies.votes(from: ["Latin"], source: .audio), from: .audio)
        vague.add(RadioGenreFamilies.votes(from: ["Urbano latino"], source: .apple), from: .apple)
        precondition(vague.verdict?.id == "latin-urban")

        // QA, Dec 1: "I Had Some Help" (Post Malone) is country, but the
        // model (it learned country from older records) heard pop rock. Apple
        // and Deezer agreeing on country overrule the model alone; the song
        // still doesn't sound like its artist.
        var country = RadioGenreReading()
        country.add(RadioGenreFamilies.votes(from: ["Country"], source: .apple), from: .apple)
        country.add([], from: .recording, note: "not found")
        country.add(
            RadioGenreFamilies.votes(from: ["Alternative Rock", "Pop Rock", "Brit Pop"], source: .audio),
            from: .audio
        )
        country.add(RadioGenreFamilies.votes(from: ["Country"], source: .deezer), from: .deezer)
        country.add(RadioGenreFamilies.votes(from: ["r&b"], source: .musicbrainz), from: .musicbrainz)
        precondition(country.songFamily?.id == "alternative")
        precondition(country.overruledHearing?.id == "country")
        precondition(country.verdict?.id == "country", "two catalogues beat the model alone")
        precondition(country.isOutlierForArtist, "country by an r&b artist")
        precondition(country.summary == "apple country · recording not found · "
            + "audio alternative (overruled: apple and deezer agree on country) · deezer country · musicbrainz r&b")

        // The recording's own tags answered: the song decides again.
        var tagged = country
        tagged.add(RadioGenreFamilies.votes(from: ["alternative rock"], source: .recording), from: .recording)
        precondition(tagged.overruledHearing == nil && tagged.verdict?.id == "alternative")

        // One catalogue precise and the other only "Latin Music" (BAILE
        // INoLVIDABLE if Apple had found it): the hearing still decides.
        var single = RadioGenreReading()
        single.add(RadioGenreFamilies.votes(from: ["Urbano latino"], source: .apple), from: .apple)
        single.add(RadioGenreFamilies.votes(from: ["Salsa", "Cumbia", "Descarga"], source: .audio), from: .audio)
        single.add(RadioGenreFamilies.votes(from: ["Latin Music"], source: .deezer), from: .deezer)
        single.add(RadioGenreFamilies.votes(from: artistTags, source: .musicbrainz), from: .musicbrainz)
        precondition(single.overruledHearing == nil && single.verdict?.id == "tropical")
        precondition(single.isOutlierForArtist)
        precondition(single.hearingAgrees, "the station's genre is the heard one")

        // The catalogues overrule a wrong hearing of a typical song: no
        // outlier (it would open new artists for a reggaeton hit).
        var misheard = RadioGenreReading()
        misheard.add(RadioGenreFamilies.votes(from: ["Urbano latino"], source: .apple), from: .apple)
        misheard.add(RadioGenreFamilies.votes(from: ["Pop Rock"], source: .audio), from: .audio)
        misheard.add(RadioGenreFamilies.votes(from: ["Reggaeton"], source: .deezer), from: .deezer)
        misheard.add(RadioGenreFamilies.votes(from: artistTags, source: .musicbrainz), from: .musicbrainz)
        precondition(misheard.verdict?.id == "latin-urban" && !misheard.isOutlierForArtist)
        precondition(!misheard.hearingAgrees, "catalogues, not hearing")

        // QA, Dec 1: a bachata song by a bachata artist whose recording is
        // tagged Latin pop is no outlier: a bridge, not a jump (it opened
        // new artists and a Latin pop playlist for Prince Royce).
        var bridge = RadioGenreReading()
        bridge.add(RadioGenreFamilies.votes(from: ["latin pop"], source: .recording), from: .recording)
        bridge.add(RadioGenreFamilies.votes(from: ["African", "Soukous", "Son"], source: .audio), from: .audio)
        bridge.add(RadioGenreFamilies.votes(from: ["Latin Music"], source: .deezer), from: .deezer)
        bridge.add(RadioGenreFamilies.votes(from: ["bachata", "merengue"], source: .musicbrainz), from: .musicbrainz)
        precondition(bridge.artistFamily?.id == "tropical")
        precondition(!bridge.isOutlierForArtist, "Latin pop by a bachata artist")

        // QA, Dec 1: Dile al Amor (Aventura) heard as Latin pop, one step
        // from what Apple and the artist's tags agree on: they win.
        var bachata = RadioGenreReading()
        bachata.add(RadioGenreFamilies.votes(from: ["Tropical"], source: .apple), from: .apple)
        bachata.add([], from: .recording, note: "not found")
        bachata.add(RadioGenreFamilies.votes(from: ["Latin Pop"], source: .audio), from: .audio)
        bachata.add(RadioGenreFamilies.votes(from: ["Latin Music"], source: .deezer), from: .deezer)
        bachata.add(RadioGenreFamilies.votes(from: ["bachata", "merengue"], source: .musicbrainz), from: .musicbrainz)
        precondition(bachata.songFamily?.id == "latin-pop")
        precondition(bachata.verdict?.id == "tropical" && !bachata.isOutlierForArtist)
        precondition(bachata.summary.contains("audio latin-pop (overruled: apple and musicbrainz agree on tropical)"))
        precondition(!bachata.hearingAgrees)
        // A jump away from both is still the hearing's call.
        var salsa = bachata
        salsa.add(RadioGenreFamilies.votes(from: ["Urbano latino"], source: .apple), from: .apple)
        salsa.add(RadioGenreFamilies.votes(from: ["Salsa"], source: .audio), from: .audio)
        salsa.add(RadioGenreFamilies.votes(from: ["reggaeton", "latin trap"], source: .musicbrainz), from: .musicbrainz)
        precondition(salsa.verdict?.id == "tropical" && salsa.isOutlierForArtist)
    }

    /// QA, Dec 1: salsa, then Latin urban, then salsa again felt awful.
    /// Genres in a row are 0 (same), 1 (close) or 2 (a jump) steps apart.
    static func genreSteps() {
        func steps(_ lhs: String, _ rhs: String) -> Int { RadioGenreFamilies.step(from: lhs, to: rhs) }
        precondition(steps("salsa", "bachata") == 0, "both tropical")
        precondition(steps("salsa", "reggaeton") == 2, "a jump")
        precondition(steps("reggaeton", "salsa") == 2)
        precondition(steps("salsa", "latin pop") == 1, "tropical pop bridges them")
        precondition(steps("latin pop", "reggaeton") == 1)
        precondition(steps("reggaeton", "trap") == 1, "neighbours")
        precondition(steps("rock", "metal") == 1, "blending siblings")
        precondition(steps("Latin Music", "salsa") == 1, "an umbrella can't tell")
        precondition(steps("salsa", "rock") == 2)
        precondition(steps("country", "folk") == 1 && steps("country", "hip hop") == 2)
        precondition(RadioGenreFamilies.step(from: nil, to: "salsa") == 0, "unknown never blocks")
        precondition(RadioGenreFamilies.step(from: "salsa", to: "nonsense words") == 0)

        var input = RadioDiagnosticsInput()
        input.queueGenres = ["tropical", "latin-urban", "tropical", nil, "tropical"]
        input.queueSoundProfiles = 3
        precondition(RadioDiagnostics.transitions(input)
            == "Genre jumps between songs in a row: 2 of 2 known pairs · sound profiles: 3/5")
    }

    /// Build 1062: four skips in 24 s, three in the first second. Only the
    /// first of a quick run counts in full.
    static func browsingSkipsWeighLess() {
        var policy = RadioFeedbackPolicy()
        policy.protectedArtist = "prince royce"
        let start = Date(timeIntervalSince1970: 1_000_000)
        let first = policy.skipped(key: "perdedor", artist: "aventura", at: 0.5, now: start)
        precondition(!first.browsing, "the first skip of a run is a real early skip")
        precondition(abs(policy.weight(for: "aventura") - RadioFeedbackPolicy.earlySkipPenalty) < 0.0001)
        let second = policy.skipped(key: "robare", artist: "prince royce", at: 1, now: start.addingTimeInterval(1.6))
        precondition(second.browsing, "a skip in the first second, 1.6 s later, is browsing")
        precondition(abs(policy.weight(for: "prince royce") - RadioFeedbackPolicy.lateSkipPenalty) < 0.0001)
        let third = policy.skipped(key: "imitadora", artist: "romeo santos", at: 1, now: start.addingTimeInterval(4.9))
        precondition(third.browsing && third.recenter, "browsing still counts toward a re-centre")
        precondition(!policy.isRemoved("romeo santos"))
        let considered = policy.skipped(key: "tacones", artist: "yatra", at: 16, now: start.addingTimeInterval(24))
        precondition(!considered.browsing, "16 s into a song is a real early skip")
        precondition(abs(policy.weight(for: "yatra") - RadioFeedbackPolicy.earlySkipPenalty) < 0.0001)
        let later = policy.skipped(key: "dile", artist: "don omar", at: 2, now: start.addingTimeInterval(60))
        precondition(!later.browsing, "a skip long after the last one is not browsing")
    }

    /// The seed's artist is never removed and never drops below one
    /// early-skip penalty.
    static func seedArtistIsProtected() {
        var policy = RadioFeedbackPolicy()
        policy.protectedArtist = "seed"
        _ = policy.skipped(key: "s1", artist: "seed", at: 5)
        _ = policy.completed(key: "ok")
        _ = policy.skipped(key: "s2", artist: "seed", at: 12)
        precondition(!policy.isRemoved("seed"), "two early skips don't remove the seed's artist")
        precondition(abs(policy.weight(for: "seed") - RadioFeedbackPolicy.earlySkipPenalty) < 0.0001)
        _ = policy.completed(key: "ok2")
        _ = policy.skipped(key: "s3", artist: "other", at: 5)
        _ = policy.completed(key: "ok3")
        _ = policy.skipped(key: "s4", artist: "other", at: 7)
        precondition(policy.isRemoved("other"), "other artists still go after two early skips")
    }

    /// A tropical station is its tradition: Latin pop is a jump for it,
    /// though still a smooth step between two songs in a row.
    static func strictStationGenres() {
        func station(_ target: String, _ genre: String?) -> Int {
            RadioGenreFamilies.stationStep(from: target, to: genre)
        }
        precondition(station("bachata", "latin pop") == 2, "Latin pop is not part of a bachata station")
        precondition(RadioGenreFamilies.step(from: "bachata", to: "latin pop") == 1, "but still a smooth transition")
        precondition(station("bachata", "salsa") == 0, "salsa is tropical")
        precondition(station("bachata", "reggaeton") == 2)
        precondition(station("bachata", "regional mexicano") == 2)
        precondition(station("bachata", nil) == 0, "unknown never blocks")
        precondition(station("reggaeton", "latin pop") == 1, "a reggaeton station keeps its pop crossovers")
        precondition(station("reggaeton", "trap") == 1, "neighbours stay neighbours")
        precondition(station("Latin Music", "salsa") == 1, "an umbrella can't tell")
    }

    /// The picker takes the station's genres while any are left, and falls
    /// back to the rest only when nothing else fits.
    static func stationKeepsItsGenreFirst() {
        var picker = RadioPicker()
        picker.targetGenre = "tropical"
        var pool: [RadioCandidate] = []
        for index in 0..<4 {
            pool.append(RadioCandidate(
                key: "pop\(index)", artistKey: "pop\(index)", ring: .discovery,
                vibe: 0.95, popularity: 0.9, genre: "Pop Latino"
            ))
            pool.append(RadioCandidate(
                key: "bachata\(index)", artistKey: "bachata\(index)", ring: .near,
                vibe: 0.4, popularity: 0.3, genre: "bachata"
            ))
        }
        var generator = SplitMix64(state: 7)
        let picks = picker.pick(4, from: pool, using: &generator)
        precondition(picks.count == 4 && picks.allSatisfy { $0.key.hasPrefix("bachata") },
                     "Latin pop waits while bachatas are left, even with better scores")
        let rest = picker.pick(2, from: pool, using: &generator)
        precondition(rest.count == 2 && rest.allSatisfy { $0.key.hasPrefix("pop") },
                     "then the rest, rather than silence")
    }

    /// Queue drops for energy: the station's own subgenre gets the widest
    /// genre tolerance.
    static func subgenreKeepsItsSlowerSongs() {
        let ceiling = RadioEnergyPolicy.genreToleranceCeiling
        precondition(abs(RadioEnergyPolicy.queueDropLimit(genreLimit: 0.23, inSubgenre: true) - ceiling) < 0.0001)
        precondition(abs(RadioEnergyPolicy.queueDropLimit(genreLimit: 0.23, inSubgenre: false) - 0.30) < 0.0001)
        precondition(abs(RadioEnergyPolicy.queueDropLimit(genreLimit: 0.33, inSubgenre: false) - 0.33) < 0.0001)
        // Build 1062: "Dile al Amor" at 0.52 and "Princesa" at 0.49 against 0.82.
        precondition(abs(0.82 - 0.49) <= RadioEnergyPolicy.queueDropLimit(genreLimit: 0.23, inSubgenre: true))
    }

    /// Without MusicBrainz tags, the artist's own songs tell whether the
    /// seed sounds like its artist.
    static func seedAgainstArtistSongs() {
        func unlike(_ seed: String, _ theirs: [String?]) -> Bool? {
            RadioGenreFamilies.soundsUnlikeArtist(seed, artistSongs: theirs)
        }
        precondition(unlike("salsa", ["reggaeton", "Urbano latino", "latin trap", nil, "Latin Music"]) == true,
                     "salsa among reggaeton")
        precondition(unlike("reggaeton", ["reggaeton", "Urbano latino", "latin trap"]) == false)
        precondition(unlike("salsa", ["reggaeton", "reggaeton", "Latin Music", nil]) == nil,
                     "umbrellas and unknowns don't count")
        precondition(unlike("salsa", ["salsa", "reggaeton", "reggaeton", "latin pop"]) == false,
                     "an artist who mixes genres")
        precondition(unlike("Latin Music", ["reggaeton", "reggaeton", "reggaeton"]) == nil,
                     "a vague seed can't be judged")
    }

    /// A song with no genre of its own takes the genre most of the pool's
    /// other songs by its artists have (Rechazame's "Danza Kuduro" after
    /// two Don Omar reggaetons).
    static func genreFromArtistSongs() {
        let infer = RadioGenreFamilies.fromArtistSongs
        precondition(infer(["latin-urban", "latin-urban"]) == "latin-urban", "two of his reggaetons")
        precondition(infer(["latin-urban"]) == nil, "one song is not enough")
        precondition(infer(["latin-urban", "latin-urban", "tropical"]) == "latin-urban", "two thirds")
        precondition(infer(["latin-urban", "latin-urban", "tropical", "tropical"]) == nil, "an artist who mixes")
        precondition(infer([]) == nil)
    }

    /// Subgenres inside families: bachata and salsa in tropical, reggaeton
    /// and Latin trap in Latin urban.
    static func subgenres() {
        func sub(_ name: String) -> String? { RadioSubgenres.subgenre(of: name) }
        precondition(sub("bachata") == "bachata" && sub("Salsa") == "salsa" && sub("son cubano") == "son")
        precondition(sub("Latin Trap") == "latin-trap" && sub("trap") == "trap" && sub("reggaetón") == "reggaeton")
        precondition(sub("Norteño") == "norteno" && sub("Deep House") == "house")
        precondition(sub("Urbano latino") == nil && sub("latin pop") == nil && sub("Tropical") == nil,
                     "families, not subgenres")
        precondition(sub("ska punk") == nil, "punk has no subgenres here")
        precondition(RadioSubgenres.family(of: "bachata") == "tropical" && RadioSubgenres.family(of: nil) == nil)
        precondition(RadioSubgenres.subgenres(in: ["bachata", "latin pop", "Bachata", "merengue"])
            == ["bachata", "merengue"])

        // The heard sound names one only when its strongest style is of the family.
        let salsa = ["Latin---Salsa": 0.23, "Latin---Cumbia": 0.2, "Latin---Descarga": 0.14]
        precondition(RadioSubgenres.subgenre(fromSound: salsa, family: "tropical") == "salsa")
        precondition(RadioSubgenres.subgenre(fromSound: salsa, family: "latin-urban") == nil)
        let misheard = [
            "Folk, World, & Country---African": 0.21, "Folk, World, & Country---Soukous": 0.09, "Latin---Son": 0.08
        ]
        precondition(RadioSubgenres.subgenre(fromSound: misheard, family: "tropical") == nil, "no son for a bachata")

        // Artist tags only when they fit the song's family.
        precondition(RadioSubgenres.fromArtist(["bachata"], songFamily: "tropical") == "bachata")
        precondition(RadioSubgenres.fromArtist(["reggaeton", "latin-trap"], songFamily: "tropical") == nil,
                     "Bad Bunny's salsa song")
        precondition(RadioSubgenres.fromArtist(["bachata", "reggaeton"], songFamily: "latin") == "bachata")
        precondition(RadioSubgenres.fromArtist(["bachata"], songFamily: nil) == "bachata")

        // Readings: the song's tags, its sound and its artist's tags name a
        // subgenre; Apple's album genre never does.
        var royce = RadioGenreReading()
        royce.add(RadioGenreFamilies.votes(from: ["Tropical"], source: .apple), from: .apple)
        royce.add([], from: .audio, note: "unsure: African 0.22 vs Reggae-Pop 0.19")
        royce.add(RadioGenreFamilies.votes(from: ["bachata", "latin pop"], source: .musicbrainz), from: .musicbrainz)
        precondition(royce.verdict?.id == "tropical" && royce.subgenre == "bachata")
        var baile = RadioGenreReading()
        baile.add(RadioGenreFamilies.votes(from: ["Salsa", "Cumbia", "Descarga"], source: .audio), from: .audio)
        baile.add(RadioGenreFamilies.votes(from: ["Latin Music"], source: .deezer), from: .deezer)
        baile.add(RadioGenreFamilies.votes(from: ["reggaeton", "latin trap"], source: .musicbrainz), from: .musicbrainz)
        precondition(baile.verdict?.id == "tropical" && baile.subgenre == "salsa", "the sound, not the artist")
        // The model has no bachata: a bachata heard as Son is still a bachata.
        var heardAsSon = royce
        heardAsSon.add(RadioGenreFamilies.votes(from: ["son cubano", "bolero"], source: .audio), from: .audio)
        precondition(heardAsSon.subgenre == "bachata", "the artist's bachata beats the sound's son")
        precondition(RadioSubgenres.choose(named: nil, heard: "salsa", artist: "son") == "salsa", "the sound first")
        precondition(RadioSubgenres.choose(named: nil, heard: "son", artist: "bachata") == "bachata")
        precondition(RadioSubgenres.choose(named: "merengue", heard: "son", artist: "bachata") == "merengue")
        precondition(RadioSubgenres.choose(named: nil, heard: nil, artist: "salsa") == "salsa")
        var album = RadioGenreReading()
        album.add(RadioGenreFamilies.votes(from: ["Salsa y Tropical"], source: .apple), from: .apple)
        precondition(album.verdict?.id == "tropical" && album.subgenre == nil, "an album genre names no subgenre")

        var input = RadioDiagnosticsInput()
        precondition(RadioDiagnostics.subgenreLine(input)
            == "Target subgenre: none (the family decides) · known for 0 pool songs · 0 artists' tags read")
        input.targetGenre = "tropical"
        input.targetSubgenre = "bachata"
        input.subgenresKnown = 34
        input.artistsTagged = 12
        input.upcomingSubgenres = ["bachata", "bachata", nil, "salsa"]
        precondition(RadioDiagnostics.subgenreLine(input)
            == "Target subgenre: bachata (falls back to tropical) · known for 34 pool songs · 12 artists' tags read")
        precondition(RadioDiagnostics.subgenreMatch(input)
            == "Subgenre match: 2 of 3 upcoming with a known subgenre (1 unknown)")
    }

    /// The station's subgenre gets a nudge, and once the last 8 songs hold
    /// as many of another subgenre as Variety allows, the next one is of
    /// the station's.
    static func subgenreFloor() {
        var pool: [RadioCandidate] = []
        for index in 0..<4 {
            var salsa = RadioCandidate(
                key: "salsa\(index)", artistKey: "s\(index)", ring: .near, vibe: 0.9, popularity: 0.5, genre: "salsa"
            )
            salsa.subgenre = "salsa"
            pool.append(salsa)
            var bachata = RadioCandidate(
                key: "bachata\(index)", artistKey: "b\(index)", ring: .near, vibe: 0.6, popularity: 0.5,
                genre: "bachata"
            )
            bachata.subgenre = "bachata"
            pool.append(bachata)
        }
        var free = RadioPicker()
        free.targetGenre = "tropical"
        free.targetSubgenre = "bachata"
        free.subgenreHistory = ["bachata"]
        var generator = SplitMix64(state: 9)
        precondition(free.pick(1, from: pool, using: &generator).first?.subgenre == "salsa",
                     "a nudge, not a wall: the much closer salsa still wins")

        var full = RadioPicker()
        full.targetGenre = "tropical"
        full.targetSubgenre = "bachata"
        full.subgenreHistory = ["bachata", "salsa", "salsa", "salsa"]
        let picks = full.pick(2, from: pool, using: &generator)
        precondition(picks.count == 2 && picks.allSatisfy { $0.subgenre == "bachata" }, "three salsas already")
        precondition(full.subgenreHistory.suffix(2) == ["bachata", "bachata"])

        // Another known family counts too: Latin pop on a bachata station.
        precondition(RadioPicker.floorMark(subgenre: nil, genre: "latin pop", targetGenre: "tropical")
            == "family:latin-pop")
        precondition(RadioPicker.floorMark(subgenre: nil, genre: "bachata", targetGenre: "tropical") == nil)
        precondition(RadioPicker.floorMark(subgenre: nil, genre: "Latin Music", targetGenre: "tropical") == nil,
                     "an umbrella is unknown")
        var pop = RadioCandidate(
            key: "pop", artistKey: "j", ring: .near, vibe: 0.95, popularity: 0.5, genre: "latin pop"
        )
        pop.subgenre = nil
        var crowded = RadioPicker()
        crowded.targetGenre = "tropical"
        crowded.targetSubgenre = "bachata"
        crowded.subgenreHistory = ["family:latin-pop", "salsa", "salsa"]
        precondition(crowded.pick(1, from: [pop] + pool.filter { $0.subgenre == "bachata" }, using: &generator)
            .first?.subgenre == "bachata", "the Latin pop song waits")

        var varied = RadioPicker(tuning: RadioTuning(variety: .varied))
        varied.targetGenre = "tropical"
        varied.targetSubgenre = "bachata"
        varied.subgenreHistory = ["salsa", "salsa", "salsa"]
        precondition(varied.pick(1, from: pool, using: &generator).first?.subgenre == "salsa", "Varied allows five")
    }

    /// QA, Dec 1 (Rechazame): a seed whose energy is extreme for its genre
    /// (a bachata heard at 0.83) doesn't push its own genre out in favour of
    /// another genre at that energy.
    static func genreEnergyTolerance() {
        func widened(_ energies: [Double], _ target: Double?) -> Double {
            RadioEnergyPolicy.genreTolerance(energies: energies, target: target)
        }
        let base = RadioEnergyPolicy.tolerance
        let bachatas = [0.6, 0.62, 0.65, 0.66, 0.7, 0.72, 0.75, 0.8, 0.85]
        precondition(abs(widened(bachatas, 0.83) - 0.23) < 1e-6, "widened until enough of the genre fits")
        precondition(widened([0.8, 0.82, 0.85], 0.83) == base, "too few to tell")
        precondition(widened(Array(repeating: 0.8, count: 10), 0.83) == base, "all inside: unchanged")
        precondition(abs(widened(Array(repeating: 0.3, count: 10), 0.83) - 0.35) < 1e-6, "never past the ceiling")
        precondition(widened(bachatas, nil) == base)

        var pool: [RadioCandidate] = []
        for (index, value) in [0.6, 0.62, 0.64, 0.65, 0.66, 0.68].enumerated() {
            var song = RadioCandidate(
                key: "bachata\(index)", artistKey: "b\(index)", ring: .near, vibe: 0.7, popularity: 0.5,
                genre: "bachata"
            )
            song.energy = value
            song.energyMeasured = true
            pool.append(song)
        }
        for index in 0..<6 {
            var song = RadioCandidate(
                key: "perreo\(index)", artistKey: "p\(index)", ring: .near, vibe: 0.7, popularity: 0.5,
                genre: "Latin Music"
            )
            song.energy = 0.8
            song.energyMeasured = true
            pool.append(song)
        }
        var picker = RadioPicker()
        picker.targetGenre = "tropical"
        picker.targetEnergy = 0.83
        var generator = SplitMix64(state: 5)
        let picks = picker.pick(4, from: pool, using: &generator)
        precondition(picks.allSatisfy { $0.genre == "bachata" }, "the station's genre stays ahead")
        precondition(abs(picker.genreEnergyTolerance - 0.23) < 1e-6)
        precondition(picker.genreOutsideShare.map { abs($0 - 5.0 / 6.0) < 1e-6 } == true)

        var input = RadioDiagnosticsInput()
        precondition(RadioDiagnostics.genreToleranceLine(input) == nil, "only when widened")
        input.genreEnergyTolerance = 0.27
        input.genreOutsideShare = 0.56
        precondition(RadioDiagnostics.genreToleranceLine(input)
            == "Tolerance for the station's genre: 0.15 → 0.27 (56% of its measured songs outside 0.15)")
    }

    /// The next song stays within one genre step of the last one while
    /// something else is left, and prefers one that sounds like it.
    static func smoothTransitions() {
        var pool: [RadioCandidate] = []
        for index in 0..<4 {
            pool.append(RadioCandidate(
                key: "perreo\(index)", artistKey: "p\(index)", ring: .near, vibe: 0.95, popularity: 0.5,
                genre: "reggaeton"
            ))
            pool.append(RadioCandidate(
                key: "salsa\(index)", artistKey: "s\(index)", ring: .near, vibe: 0.6, popularity: 0.5,
                genre: "salsa"
            ))
        }
        var picker = RadioPicker()
        picker.lastGenre = "tropical"
        var generator = SplitMix64(state: 3)
        let next = picker.pick(4, from: pool, using: &generator)
        precondition(next.allSatisfy { $0.genre == "salsa" }, "no salsa straight to reggaeton")

        // Soft: with nothing close left, the radio still plays.
        var only = RadioPicker()
        only.lastGenre = "tropical"
        let jump = only.pick(1, from: pool.filter { $0.genre == "reggaeton" }, using: &generator)
        precondition(jump.count == 1, "a jump beats silence")

        // Sounding alike: same genre and vibe, the one closer to the last song wins.
        let salsaDura: [String: Double] = ["Latin---Salsa": 0.6, "Latin---Descarga": 0.3, "Latin---Guaracha": 0.2]
        let bachata: [String: Double] = ["Latin---Bachata": 0.6, "Latin---Bolero": 0.3]
        precondition(RadioSoundMatch.similarity(salsaDura, salsaDura).map { abs($0 - 1) < 1e-9 } == true)
        precondition(RadioSoundMatch.similarity(salsaDura, bachata) == 0)
        precondition(RadioSoundMatch.similarity([:], bachata) == nil)
        precondition(RadioSoundMatch.bonus(previous: nil, next: bachata, weight: 0.16) == 0, "not heard: neutral")
        var alike = RadioCandidate(
            key: "alike", artistKey: "x", ring: .near, vibe: 0.7, popularity: 0.5, genre: "salsa"
        )
        alike.sound = ["Latin---Salsa": 0.5, "Latin---Descarga": 0.35]
        var apart = RadioCandidate(
            key: "apart", artistKey: "y", ring: .near, vibe: 0.7, popularity: 0.5, genre: "salsa"
        )
        apart.sound = bachata
        var listener = RadioPicker()
        listener.lastSound = salsaDura
        precondition(listener.score(alike) > listener.score(apart), "sounding alike scores higher")
        precondition(listener.score(alike) - listener.score(apart) <= RadioPicker.soundMatchWeight + 1e-9,
                     "a nudge, never more than the weight")
    }

    /// Bug 8: the discovery ring was always empty because the seed's own
    /// related artists (linked, so "near") led the frontier.
    static func frontierFillsDiscovery() {
        let entries = [
            RadioFrontierEntry(id: "related7", weight: 3, linked: true),
            RadioFrontierEntry(id: "related8", weight: 3, linked: true),
            RadioFrontierEntry(id: "second-b", weight: 2, linked: false),
            RadioFrontierEntry(id: "second-a", weight: 2, linked: false),
            RadioFrontierEntry(id: "second-c", weight: 1, linked: false)
        ]
        precondition(RadioFrontierPolicy.pick(entries, count: 2, preferUnlinked: false) == ["related7", "related8"])
        precondition(RadioFrontierPolicy.pick(entries, count: 2, preferUnlinked: true) == ["second-a", "second-b"],
                     "unlinked artists first, ties by id")
        precondition(RadioFrontierPolicy.pick(entries, count: 4, preferUnlinked: true)
                     == ["second-a", "second-b", "second-c", "related7"], "linked ones fill in")
        precondition(RadioFrontierPolicy.pick(entries, count: 0, preferUnlinked: true).isEmpty)
        precondition(RadioFrontierPolicy.pick([], count: 4, preferUnlinked: true).isEmpty)
    }

    /// Two songs of the same artist and album, different genres: the one
    /// sharing the seed's genre opens the station.
    static func leadInPrefersTheSeedGenre() {
        var pool: [RadioCandidate] = []
        for index in 0..<6 {
            pool.append(RadioCandidate(
                key: "urbano\(index)", artistKey: "u\(index)", ring: .near, vibe: 0.9, popularity: 0.5,
                genre: "Urbano latino"
            ))
            pool.append(RadioCandidate(
                key: "salsa\(index)", artistKey: "s\(index)", ring: .near, vibe: 0.75, popularity: 0.5,
                genre: "Salsa y Tropical"
            ))
        }
        var picker = RadioPicker()
        picker.targetGenre = "Salsa y Tropical"
        var generator = SplitMix64(state: 9)
        let opening = picker.pick(RadioPicker.leadInCount, from: pool, using: &generator)
        precondition(opening.allSatisfy { $0.genre == "Salsa y Tropical" }, "the opening keeps the seed's genre")
    }

    // MARK: - Phase 6: YouTube co-listening (names only)

    static func coListenedConfirmsButNeverOverrides() {
        var picker = RadioPicker()
        picker.targetEnergy = 0.5
        picker.targetGenre = "Salsa y Tropical"
        var together = RadioCandidate(key: "t", artistKey: "t", ring: .near, vibe: 0.7, popularity: 0.5)
        together.coListened = true
        let alone = RadioCandidate(key: "a", artistKey: "a", ring: .near, vibe: 0.7, popularity: 0.5)
        precondition(picker.isConfirmed(together), "co-listening alone confirms a song")
        precondition(picker.score(together) > picker.score(alone), "co-listening adds a small bonus")

        var wrongEnergy = together
        wrongEnergy.energy = 0.95
        precondition(!picker.isConfirmed(wrongEnergy), "known energy far from the seed still wins")
        var wrongGenre = together
        wrongGenre.genre = "Urbano latino"
        precondition(!picker.isConfirmed(wrongGenre), "a known different genre still wins")
    }

    // MARK: - Phase 5: long sessions

    static func longSessionRules() {
        precondition(!RadioLongSessionPolicy.shouldReanchor(tracksSinceAnchor: 24))
        precondition(RadioLongSessionPolicy.shouldReanchor(tracksSinceAnchor: 25))
        precondition(RadioLongSessionPolicy.nextAnchor(goodSongs: []) == nil, "nothing good yet: the seed")
        precondition(
            RadioLongSessionPolicy.nextAnchor(goodSongs: [(key: "near", depth: 1), (key: "far", depth: 5)]) == "near",
            "an anchor too far from the seed is skipped"
        )
        precondition(
            RadioLongSessionPolicy.nextAnchor(goodSongs: [(key: "old", depth: 1), (key: "new", depth: 2)]) == "new",
            "the most recent good song wins"
        )

        precondition(RadioLongSessionPolicy.isWithinLeash(vibe: 0.5))
        precondition(!RadioLongSessionPolicy.isWithinLeash(vibe: 0.3))
        let deep = RadioVibePolicy.score(ring: .discovery, rank: 9, sourceCount: 1, hops: 4)
        precondition(!RadioLongSessionPolicy.isWithinLeash(vibe: deep), "four hops of discovery fall off the leash")
        let near = RadioVibePolicy.score(ring: .near, rank: 0, sourceCount: 1, hops: 1)
        precondition(RadioLongSessionPolicy.isWithinLeash(vibe: near))

        let start = Date(timeIntervalSince1970: 0)
        let plays = [
            RadioArtistPlay(artist: "a", at: start.addingTimeInterval(100 * 60)),
            RadioArtistPlay(artist: "b", at: start.addingTimeInterval(130 * 60))
        ]
        let early = RadioLongSessionPolicy.restingArtists(
            plays: plays, sessionStart: start, now: start.addingTimeInterval(110 * 60)
        )
        precondition(early.isEmpty, "nothing rests during the first two hours")
        let resting = RadioLongSessionPolicy.restingArtists(
            plays: plays, sessionStart: start, now: start.addingTimeInterval(135 * 60)
        )
        precondition(resting == ["b"], "only artists played in the last 30 minutes rest: \(resting)")

        precondition(!RadioLongSessionPolicy.isPassive(lastInteraction: start, now: start.addingTimeInterval(19 * 60)))
        precondition(RadioLongSessionPolicy.isPassive(lastInteraction: start, now: start.addingTimeInterval(20 * 60)))
        precondition(RadioLongSessionPolicy.effectiveDiscovery(.explore, passive: true) == .balanced)
        precondition(RadioLongSessionPolicy.effectiveDiscovery(.familiar, passive: true) == .familiar)
        precondition(RadioLongSessionPolicy.effectiveDiscovery(.explore, passive: false) == .explore)
    }

    /// Six hours of background listening: no song twice, every artist rule
    /// and the after-two-hours artist rest respected.
    static func sixHourSession() {
        let pool = widePool()
        var picker = RadioPicker()
        var generator = SplitMix64(state: 99)
        let start = Date(timeIntervalSince1970: 0)
        var now = start
        var plays: [RadioArtistPlay] = []
        var history: [String] = []
        var keys = Set<String>()
        while now.timeIntervalSince(start) < 6 * 60 * 60 {
            let resting = RadioLongSessionPolicy.restingArtists(plays: plays, sessionStart: start, now: now)
            let available = pool.filter { !resting.contains($0.artistKey) }
            guard let pick = picker.next(from: available, using: &generator) else {
                preconditionFailure("the pool ran dry after \(keys.count) songs")
            }
            precondition(keys.insert(pick.key).inserted, "a song repeated after \(keys.count) songs")
            precondition(RadioVariety.balanced.rule.allows(pick.artistKey, after: history), "artist rule broken")
            history.append(pick.artistKey)
            plays.append(RadioArtistPlay(artist: pick.artistKey, at: now))
            now = now.addingTimeInterval(3.5 * 60)
        }
        precondition(keys.count > 100, "six hours is about a hundred songs, got \(keys.count)")
    }

    // MARK: - Next: language, memory, playlist radio

    static func languagePolicy() {
        precondition(RadioLanguagePolicy.normalize("es-419") == "es")
        precondition(RadioLanguagePolicy.normalize("EN_us") == "en")
        precondition(RadioLanguagePolicy.normalize("und") == nil && RadioLanguagePolicy.normalize(nil) == nil)
        precondition(RadioLanguagePolicy.matches("es", "es-MX") == true)
        precondition(RadioLanguagePolicy.matches("en", "es") == false)
        precondition(RadioLanguagePolicy.adjustment(language: "en", target: "es") < 0)
        precondition(RadioLanguagePolicy.adjustment(language: nil, target: "es") == 0)

        var picker = RadioPicker()
        picker.targetLanguage = "es"
        picker.targetGenre = "Salsa y Tropical"
        let english = RadioCandidate(
            key: "en", artistKey: "en", ring: .near, vibe: 0.7, popularity: 0.5,
            genre: "Salsa y Tropical", language: "en"
        )
        precondition(!picker.isConfirmed(english), "a known different language objects")
        let spanishOnly = RadioCandidate(
            key: "es", artistKey: "es", ring: .near, vibe: 0.7, popularity: 0.5, language: "es"
        )
        precondition(!picker.isConfirmed(spanishOnly), "sharing the language alone confirms nothing")
    }

    static func memoryPolicy() {
        let start = Date(timeIntervalSince1970: 0)
        let month = start.addingTimeInterval(RadioMemoryPolicy.halfLife)
        let liked = RadioArtistMemory(score: 2, updatedAt: start)
        precondition(abs(RadioMemoryPolicy.decayed(liked, now: month) - 1) < 0.0001, "half-life is a month")

        var memory: RadioArtistMemory?
        for _ in 0..<20 {
            memory = RadioMemoryPolicy.recording(RadioMemoryPolicy.likeDelta, into: memory, now: start)
        }
        precondition(memory?.score == RadioMemoryPolicy.scoreLimit, "scores are bounded")

        precondition(RadioMemoryPolicy.artistWeight(nil, now: start) == 1, "no memory is neutral")
        let loved = RadioMemoryPolicy.artistWeight(RadioArtistMemory(score: 5, updatedAt: start), now: start)
        let skipped = RadioMemoryPolicy.artistWeight(RadioArtistMemory(score: -5, updatedAt: start), now: start)
        precondition(loved > 1 && loved <= 1.6 && skipped < 1 && skipped >= 0.55, "a nudge, never a ban")

        let day: TimeInterval = 24 * 60 * 60
        let now = start.addingTimeInterval(10 * day)
        let plays = [start, start.addingTimeInterval(8 * day), start.addingTimeInterval(9 * day)]
        precondition(RadioMemoryPolicy.overplayFactor(plays: plays, now: now) == 0.8, "only this week's plays count")
        precondition(RadioMemoryPolicy.overplayFactor(plays: nil, now: now) == 1)

        var snapshot = RadioMemorySnapshot()
        snapshot.plays["old"] = [start]
        snapshot.plays["new"] = [start.addingTimeInterval(9 * day)]
        snapshot.artists["faded"] = RadioArtistMemory(score: 0.01, updatedAt: start)
        snapshot.artists["kept"] = RadioArtistMemory(score: 3, updatedAt: start)
        snapshot = RadioMemoryPolicy.recordingOpening(["o1"], seed: "seed", into: snapshot, now: start)
        snapshot = RadioMemoryPolicy.recordingOpening(["o2"], seed: "seed", into: snapshot, now: now)
        let pruned = RadioMemoryPolicy.pruned(snapshot, now: now)
        precondition(pruned.plays.keys.sorted() == ["new"])
        precondition(pruned.artists.keys.sorted() == ["kept"])
        precondition(pruned.openings["seed"]?.keys.sorted() == ["o2"], "openings older than a week are forgotten")

        // Starting the same radio again: the last opening steps back.
        precondition(RadioMemoryPolicy.openingFactor(openedAt: nil, now: now) == 1)
        precondition(RadioMemoryPolicy.openingFactor(openedAt: now.addingTimeInterval(-day), now: now) == 0.7)
        precondition(RadioMemoryPolicy.openingFactor(openedAt: now.addingTimeInterval(-5 * day), now: now) == 0.85)
        precondition(RadioMemoryPolicy.openingFactor(openedAt: now.addingTimeInterval(-8 * day), now: now) == 1)
        let unchanged = RadioMemoryPolicy.recordingOpening(["x"], seed: "", into: pruned, now: now)
        precondition(unchanged == pruned, "no seed, nothing recorded")

        // Memory files from before openings existed still load.
        let old = Data(#"{"artists":{},"plays":{"k":[0]}}"#.utf8)
        let decoded = try? JSONDecoder().decode(RadioMemorySnapshot.self, from: old)
        precondition(decoded?.plays["k"]?.count == 1 && decoded?.openings.isEmpty == true, "old memory loads")
        let encoded = try? JSONEncoder().encode(pruned)
        let roundTrip = encoded.flatMap { try? JSONDecoder().decode(RadioMemorySnapshot.self, from: $0) }
        precondition(roundTrip == pruned, "memory round-trips with openings")
    }

    /// Picks with a rotated opening: the songs that opened the last radio
    /// from this seed (weight ×0.7) give way to other safe songs.
    static func openingRotates() {
        // Enough safe songs that the rotated ones are never needed.
        var pool: [RadioCandidate] = []
        for index in 0..<20 {
            pool.append(RadioCandidate(
                key: "s\(index)", artistKey: "a\(index)", ring: .near,
                vibe: 0.9 - Double(index) * 0.01, popularity: 0.5
            ))
        }
        var first = RadioPicker()
        var generator = SplitMix64(state: 21)
        let opening = Set(first.pick(RadioPicker.leadInCount, from: pool, using: &generator).map(\.key))
        let factor = RadioMemoryPolicy.openingFactor(openedAt: Date(), now: Date())
        let rotated = pool.map { candidate -> RadioCandidate in
            var weighted = candidate
            if opening.contains(candidate.key) { weighted.weight = factor }
            return weighted
        }
        var second = RadioPicker()
        let next = Set(second.pick(RadioPicker.leadInCount, from: rotated, using: &generator).map(\.key))
        precondition(next.isDisjoint(with: opening), "the next opening uses other safe songs")
    }

    static func seedSelection() {
        let artists = ["a", "a", "a", "b", "b", "c", "c", "d", "e", "e"]
        let picked = RadioSeedSelection.pick(artists: artists)
        precondition(picked.count == 5 && picked == picked.sorted())
        precondition(Set(picked.map { artists[$0] }).count == 5, "five seeds, five artists: \(picked)")
        precondition(RadioSeedSelection.pick(artists: ["a", "b", "c"]).count == 3)
        precondition(RadioSeedSelection.pick(artists: []).isEmpty)
        let oneArtist = RadioSeedSelection.pick(artists: Array(repeating: "solo", count: 8))
        precondition(oneArtist.count == 5 && Set(oneArtist).count == 5, "repeats only when there is no choice")

        let identity: (String?) -> String? = { $0?.lowercased() }
        precondition(RadioSeedSelection.consensus(["Salsa", "salsa", "Pop"], normalize: identity) == "Salsa")
        precondition(
            RadioSeedSelection.consensus(["Pop", "Rock"], normalize: identity) == "Pop",
            "ties go to the first seed"
        )
        precondition(RadioSeedSelection.consensus([nil, nil], normalize: identity) == nil)
    }
}
