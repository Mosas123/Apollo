import Foundation

/// Pure checks of Apollo Brain policies. Run by scripts/test-brain.sh.
@main
struct BrainChecks {
    static func main() {
        secretTapsFlipDeveloperMode()
        surfacesAreClassified()
        momentsAndSkips()
        signalLogIsPrunedAndCodable()
        discoveryAppetite()
        excludedAndOldSignals()
        openingCaution()
        energyTolerance()
        controlHabits()
        momentsFallBack()
        diagnosticsReport()
        fatigueAcrossShelves()
        fatigueKeysAndArrangement()
        blocksAreLaw()
        print("Brain checks passed")
    }

    static func secretTapsFlipDeveloperMode() {
        let start = Date(timeIntervalSince1970: 0)
        var counter = SecretTapCounter()
        for index in 0..<6 {
            precondition(!counter.tap(at: start.addingTimeInterval(Double(index))), "six taps are not enough")
        }
        precondition(counter.tap(at: start.addingTimeInterval(6)), "the seventh quick tap flips it")
        precondition(counter.taps == 0, "the count restarts")

        // A long pause starts over.
        var slow = SecretTapCounter()
        for index in 0..<6 {
            _ = slow.tap(at: start.addingTimeInterval(Double(index)))
        }
        precondition(!slow.tap(at: start.addingTimeInterval(20)), "a pause resets the sequence")
        precondition(slow.taps == 1)
    }

    static func surfacesAreClassified() {
        precondition(BrainSurface.classify(context: "Quick picks play all", tabIndex: 0) == .home)
        precondition(BrainSurface.classify(context: "catalogue search", tabIndex: 2) == .search, "the label wins over the tab")
        precondition(BrainSurface.classify(context: "Playing from album Data", tabIndex: 3) == .album)
        precondition(BrainSurface.classify(context: "Library songs shuffle", tabIndex: 0) == .library)
        precondition(BrainSurface.classify(context: "History play", tabIndex: 0) == .library)
        precondition(BrainSurface.classify(context: "Surprise music", tabIndex: 0) == .surprise)
        precondition(BrainSurface.classify(context: "SimilarTo tap", tabIndex: 3) == .recommendation)
        precondition(BrainSurface.classify(context: "Top songs", tabIndex: 3) == .artist)
        precondition(BrainSurface.classify(context: "Tapped song", tabIndex: 2) == .library, "no hint: the tab decides")
        precondition(BrainSurface.classify(context: nil, tabIndex: 3) == .search)
        precondition(BrainSurface.classify(context: nil, tabIndex: 1) == .liveRadio)
        precondition(BrainSurface.classify(context: nil, tabIndex: 9) == .other)
        precondition(BrainSurface.radio.isRecommended && BrainSurface.home.isRecommended)
        precondition(!BrainSurface.search.isRecommended && !BrainSurface.library.isRecommended)
    }

    static func momentsAndSkips() {
        precondition(BrainTimeSlot.of(hour: 0) == .lateNight)
        precondition(BrainTimeSlot.of(hour: 4) == .lateNight)
        precondition(BrainTimeSlot.of(hour: 5) == .morning)
        precondition(BrainTimeSlot.of(hour: 11) == .morning)
        precondition(BrainTimeSlot.of(hour: 12) == .afternoon)
        precondition(BrainTimeSlot.of(hour: 18) == .night)
        precondition(BrainTimeSlot.of(hour: 23) == .night)

        precondition(BrainSignalPolicy.skipKind(at: 10) == .earlySkip)
        precondition(BrainSignalPolicy.skipKind(at: 29.9) == .earlySkip)
        precondition(BrainSignalPolicy.skipKind(at: 30) == .lateSkip)
        precondition(BrainSignalPolicy.skipKind(at: .nan) == .lateSkip, "unknown position is a weak signal")

        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        // Saturday Nov 28, 2026 23:00 UTC and Monday Nov 30, 2026 08:00 UTC.
        let saturdayNight = Date(timeIntervalSince1970: 1_795_906_800)
        let mondayMorning = Date(timeIntervalSince1970: 1_796_025_600)
        let weekend = BrainSignalPolicy.moment(of: saturdayNight, calendar: calendar)
        precondition(weekend.slot == .night && weekend.weekend, "Saturday night")
        let weekday = BrainSignalPolicy.moment(of: mondayMorning, calendar: calendar)
        precondition(weekday.slot == .morning && !weekday.weekend, "Monday morning")
    }

    static func signalLogIsPrunedAndCodable() {
        let now = Date(timeIntervalSince1970: 1_796_025_600)
        func signal(daysAgo: Double, key: String) -> BrainSignal {
            BrainSignal(
                kind: .play, at: now.addingTimeInterval(-daysAgo * 24 * 60 * 60), songKey: key,
                artistKeys: ["a"], surface: .search, slot: .morning, weekend: false, counts: true
            )
        }
        let kept = BrainSignalPolicy.pruned([signal(daysAgo: 91, key: "old"), signal(daysAgo: 2, key: "new")], now: now)
        precondition(kept.map(\.songKey) == ["new"], "signals older than 90 days are dropped")

        var radio = signal(daysAgo: 0, key: "r")
        radio.ring = 2
        radio.inOpening = true
        radio.energyJump = 0.3
        let data = try? JSONEncoder().encode(radio)
        let back = data.flatMap { try? JSONDecoder().decode(BrainSignal.self, from: $0) }
        precondition(back == radio, "signals round-trip")
    }

    // MARK: - Listener model (B2)

    static let now = Date(timeIntervalSince1970: 1_796_025_600)

    /// One radio song: a play, an optional like, then how it ended.
    static func radioSong(
        _ key: String,
        ring: Int,
        _ outcome: BrainSignalKind,
        liked: Bool = false,
        opening: Bool = false,
        jump: Double? = nil,
        daysAgo: Double = 0,
        slot: BrainTimeSlot = .night,
        weekend: Bool = false,
        counts: Bool = true
    ) -> [BrainSignal] {
        let at = now.addingTimeInterval(-daysAgo * 24 * 60 * 60)
        func make(_ kind: BrainSignalKind) -> BrainSignal {
            var signal = BrainSignal(
                kind: kind, at: at, songKey: key, artistKeys: ["artist-\(key)"], surface: .radio,
                slot: slot, weekend: weekend, counts: counts
            )
            signal.ring = ring
            signal.inOpening = opening
            signal.energyJump = jump
            return signal
        }
        return [make(.play)] + (liked ? [make(.like)] : []) + [make(outcome)]
    }

    /// `count` songs of one ring with the same outcome.
    static func songs(
        _ count: Int,
        ring: Int,
        _ outcome: BrainSignalKind,
        liked: Bool = false,
        daysAgo: Double = 0,
        slot: BrainTimeSlot = .night,
        weekend: Bool = false,
        counts: Bool = true
    ) -> [BrainSignal] {
        (0..<count).flatMap { index in
            radioSong(
                "r\(ring)-\(outcome.rawValue)-\(slot.rawValue)-\(daysAgo)-\(index)", ring: ring, outcome,
                liked: liked, daysAgo: daysAgo, slot: slot, weekend: weekend, counts: counts
            )
        }
    }

    static func lean(_ signals: [BrainSignal]) -> BrainDiscoveryLean? {
        ListenerModelPolicy.build(from: signals, now: now).overall.discovery?.value
    }

    static func discoveryAppetite() {
        // Skips everything new: Familiar.
        let skipsNew = songs(30, ring: 2, .earlySkip) + songs(30, ring: 1, .complete)
        precondition(lean(skipsNew) == .familiar, "a listener who skips new songs ends up at Familiar")

        // Likes new songs: Explore.
        let likesNew = songs(30, ring: 2, .complete, liked: true) + songs(30, ring: 1, .complete)
        precondition(lean(likesNew) == .explore, "a listener who likes new songs ends up at Explore")

        // Mixed data: no move.
        let mixed = songs(15, ring: 2, .complete) + songs(15, ring: 2, .earlySkip)
            + songs(15, ring: 1, .complete) + songs(15, ring: 1, .earlySkip)
        precondition(lean(mixed) == .neutral, "half and half everywhere doesn't move the model")
        let slightlyWorse = songs(15, ring: 2, .complete) + songs(15, ring: 2, .earlySkip)
            + songs(21, ring: 0, .complete) + songs(9, ring: 1, .earlySkip)
        precondition(lean(slightlyWorse) == .neutral, "new songs a bit worse than familiar is normal")

        // Too little data: no conclusion at all.
        precondition(lean(songs(10, ring: 2, .earlySkip) + songs(10, ring: 1, .complete)) == nil)
        precondition(lean(songs(60, ring: 1, .complete)) == nil, "no new songs heard: nothing to say")
        precondition(lean([]) == nil)
    }

    static func excludedAndOldSignals() {
        // A party session marked "don't learn" changes nothing.
        let likesNew = songs(30, ring: 2, .complete, liked: true) + songs(30, ring: 1, .complete)
        let party = songs(80, ring: 2, .earlySkip, counts: false)
        let model = ListenerModelPolicy.build(from: likesNew + party, now: now)
        precondition(model.overall.discovery?.value == .explore, "excluded sessions teach nothing")
        precondition(model.signals == model.teaching + party.count)

        // Old habits fade: three months later the same data is not enough.
        let old = songs(30, ring: 2, .earlySkip, daysAgo: 90) + songs(30, ring: 1, .complete, daysAgo: 90)
        precondition(lean(old) == nil, "old evidence fades below the minimum")

        // A listener who changed leaves the old conclusion.
        let before = songs(100, ring: 2, .earlySkip, daysAgo: 60) + songs(100, ring: 1, .complete, daysAgo: 60)
        let recent = songs(40, ring: 2, .complete, liked: true) + songs(40, ring: 1, .complete)
        precondition(lean(before) == .familiar)
        precondition(lean(before + recent) != .familiar, "recent listening outweighs a faded habit")
    }

    static func openingCaution() {
        func opening(skipped: Int, of total: Int) -> BrainOpeningCaution? {
            let signals = (0..<total).flatMap { index in
                radioSong("o\(index)", ring: index % 2, index < skipped ? .earlySkip : .complete, opening: true)
            }
            return ListenerModelPolicy.build(from: signals, now: now).overall.opening?.value
        }
        precondition(opening(skipped: 10, of: 20) == .verySafe)
        precondition(opening(skipped: 6, of: 20) == .safer)
        precondition(opening(skipped: 2, of: 20) == .normal)
        precondition(opening(skipped: 5, of: 10) == nil, "two radios are not enough")
    }

    static func energyTolerance() {
        func tolerance(bigSkipped: Int, smallSkipped: Int) -> Double? {
            let big = (0..<15).flatMap { index in
                radioSong("b\(index)", ring: 1, index < bigSkipped ? .earlySkip : .complete, jump: 0.2)
            }
            let small = (0..<15).flatMap { index in
                radioSong("s\(index)", ring: 1, index < smallSkipped ? .earlySkip : .complete, jump: 0.05)
            }
            return ListenerModelPolicy.build(from: big + small, now: now).overall.energyTolerance?.value
        }
        precondition(tolerance(bigSkipped: 8, smallSkipped: 1) == 0.15, "jumps hurt: smoother radio")
        precondition(tolerance(bigSkipped: 4, smallSkipped: 1) == 0.2)
        precondition(tolerance(bigSkipped: 2, smallSkipped: 2) == 0.25, "jumps don't matter: today's tolerance")
        let few = (0..<5).flatMap { radioSong("f\($0)", ring: 1, .earlySkip, jump: 0.3) }
        precondition(ListenerModelPolicy.build(from: few, now: now).overall.energyTolerance == nil)
    }

    static func controlHabits() {
        func control(_ detail: String, at date: Date) -> BrainSignal {
            var signal = BrainSignal(
                kind: .control, at: date, songKey: "", artistKeys: [], surface: .radio,
                slot: .night, weekend: false, counts: true
            )
            signal.detail = detail
            return signal
        }
        let day: TimeInterval = 24 * 60 * 60
        let explorer = (1...4).map { control("discovery=explore", at: now.addingTimeInterval(-Double($0) * day)) }
            + [control("discovery=balanced", at: now.addingTimeInterval(-5 * day))]
        let habits = ListenerModelPolicy.build(from: explorer, now: now).overall.controls
        precondition(habits["discovery"]?.value == "explore", "left on Explore 4 times out of 5")

        // Trying Explore and going back within seconds is not a habit.
        let tries = (1...3).flatMap { index -> [BrainSignal] in
            let start = now.addingTimeInterval(-Double(index) * 60 * 60)
            return [
                control("discovery=explore", at: start),
                control("variety=varied", at: start.addingTimeInterval(10)),
                control("discovery=balanced", at: start.addingTimeInterval(30))
            ]
        }
        let tried = ListenerModelPolicy.build(from: tries, now: now).overall
        precondition(tried.controls["discovery"]?.value == "balanced", "a quick try doesn't count")
        precondition(tried.controls["variety"]?.value == "varied", "other controls are independent")
        precondition(tried.evidence.controlChanges > 5.5 && tried.evidence.controlChanges < 6.5)

        let unsure = [control("energy=more", at: now), control("energy=calmer", at: now.addingTimeInterval(-day))]
        let unsureHabits = ListenerModelPolicy.build(from: unsure, now: now).overall.controls
        precondition(unsureHabits.isEmpty, "two changes: no habit")
        let split = (1...6).map { index in
            control(index % 2 == 0 ? "energy=more" : "energy=calmer", at: now.addingTimeInterval(-Double(index) * day))
        }
        let splitHabits = ListenerModelPolicy.build(from: split, now: now).overall.controls
        precondition(splitHabits["energy"] == nil, "no clear winner")
    }

    static func momentsFallBack() {
        // Weekday nights: skips new songs. Weekday mornings: loves them.
        let nights = songs(30, ring: 2, .earlySkip, slot: .night) + songs(30, ring: 1, .complete, slot: .night)
        let mornings = songs(30, ring: 2, .complete, liked: true, slot: .morning)
            + songs(30, ring: 1, .complete, slot: .morning)
        let model = ListenerModelPolicy.build(from: nights + mornings, now: now)

        let night = model.profile(slot: .night, weekend: false).discovery
        precondition(night?.value == .familiar && night?.scope == "weekday nights")
        let morning = model.profile(slot: .morning, weekend: false).discovery
        precondition(morning?.value == .explore && morning?.scope == "weekday mornings")
        let saturdayMorning = model.profile(slot: .morning, weekend: true).discovery
        precondition(saturdayMorning?.value == .explore && saturdayMorning?.scope == "mornings",
                     "no weekend data: the time slot on any day stands in")
        let afternoon = model.profile(slot: .afternoon, weekend: false).discovery
        precondition(afternoon?.scope == "overall", "no data at all for the moment: overall stands in")
        precondition(model.moments[BrainMoment(slot: .afternoon, weekend: nil)] == nil, "empty moments are not kept")

        // Merging keeps each conclusion from the most specific scope that has it.
        var specific = ListenerProfile()
        specific.controls["variety"] = BrainConclusion(value: "varied", evidence: 3, reason: "", scope: "a")
        var general = ListenerProfile()
        general.controls["variety"] = BrainConclusion(value: "focused", evidence: 9, reason: "", scope: "b")
        general.controls["energy"] = BrainConclusion(value: "more", evidence: 9, reason: "", scope: "b")
        let merged = specific.filling(from: general)
        precondition(merged.controls["variety"]?.value == "varied" && merged.controls["energy"]?.value == "more")
    }

    static func diagnosticsReport() {
        let empty = BrainDiagnostics(.empty).report
        for expected in [
            "Apollo brain report",
            "Kept on this iPhone: 0",
            "Discovery: learning (0 of 40 radio songs",
            "Opening: learning (0 of 15 opening songs)",
            "Controls: no clear habit yet",
            "none yet: each moment needs enough data of its own"
        ] {
            precondition(empty.contains(expected), "empty report misses: \(expected)")
        }

        let signals = songs(30, ring: 2, .earlySkip) + songs(30, ring: 1, .complete)
        let report = BrainDiagnostics(ListenerModelPolicy.build(from: signals, now: now)).report
        for expected in [
            "Kept on this iPhone: 120",
            "Discovery: familiar — new songs went 3% vs familiar 97% (60 radio songs)",
            "weekday nights: discovery familiar",
            "nights: discovery familiar"
        ] {
            precondition(report.contains(expected), "report misses: \(expected)")
        }
    }

    // MARK: - Memory against repetition (B4a)

    static func utcCalendar() -> Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? .current
        return calendar
    }

    static func fatigueAcrossShelves() {
        let calendar = utcCalendar()
        // Monday Nov 30, 2026 08:00 UTC.
        let morning = now
        let evening = morning.addingTimeInterval(12 * 60 * 60)
        let yesterday = morning.addingTimeInterval(-10 * 60 * 60)

        var memory = BrainFatigueMemory()
        memory.record(["a", "b"], shelf: .dailyDiscover, at: morning, calendar: calendar)
        memory.record(["c"], shelf: .radio, at: morning, calendar: calendar)
        memory.record(["p"], shelf: .played, at: morning, calendar: calendar)
        memory.record(["old"], shelf: .forYou, at: yesterday, calendar: calendar)

        let surprise = memory.tiredKeys(for: .surprise, now: evening, calendar: calendar)
        precondition(surprise == ["a", "b", "c", "p"], "other shelves' offers and plays are tired today")
        let daily = memory.tiredKeys(for: .dailyDiscover, now: evening, calendar: calendar)
        precondition(daily == ["c", "p"], "a shelf's own offers stay fresh for it")
        precondition(!surprise.contains("old"), "yesterday is forgotten")
        let nextMorning = morning.addingTimeInterval(24 * 60 * 60)
        let tomorrow = memory.tiredKeys(for: .surprise, now: nextMorning, calendar: calendar)
        precondition(tomorrow.isEmpty, "a new day starts fresh")

        // Recording the same song twice for a shelf on the same day keeps one entry.
        let count = memory.exposures.count
        memory.record(["a", "a", ""], shelf: .dailyDiscover, at: evening, calendar: calendar)
        precondition(memory.exposures.count == count, "no duplicates, no empty keys")

        // Old entries and overflow are pruned.
        let later = memory.pruned(now: morning.addingTimeInterval(3 * 24 * 60 * 60))
        precondition(later.exposures.isEmpty)
        var crowded = BrainFatigueMemory()
        let keys = (0..<(BrainFatigueMemory.maximumExposures + 10)).map { "k\($0)" }
        crowded.record(keys, shelf: .radio, at: morning, calendar: calendar)
        precondition(crowded.exposures.count == BrainFatigueMemory.maximumExposures)
        precondition(crowded.exposures.last?.key == keys.last, "the newest are kept")

        let data = try? JSONEncoder().encode(memory)
        let back = data.flatMap { try? JSONDecoder().decode(BrainFatigueMemory.self, from: $0) }
        precondition(back == memory, "the memory survives the disk")
    }

    static func fatigueKeysAndArrangement() {
        precondition(BrainFatigueMemory.fold("Tití Me Preguntó (Remix)") == "titi me pregunto")
        precondition(BrainFatigueMemory.fold("  HUMBLE.  [Explicit]") == "humble")
        precondition(BrainFatigueMemory.fold("") == "")
        let canonical = BrainFatigueMemory.keys(id: "deezer:track:1", title: "Tití Me Preguntó", artist: "Bad Bunny")
        let youtube = BrainFatigueMemory.keys(
            id: "yt123", title: "TITÍ ME PREGUNTÓ (Official Video)", artist: "Bad Bunny"
        )
        precondition(canonical.count == 2 && canonical[0] == "deezer:track:1")
        precondition(canonical[1] == youtube[1], "the same song from two sources meets by title and artist")
        precondition(BrainFatigueMemory.keys(id: "", title: "", artist: "x").isEmpty)

        let items = ["a", "b", "c", "d", "e"]
        let tired: Set<String> = ["b", "d"]
        let arranged = BrainFatigueMemory.arrange(items, keys: { [$0] }, tired: tired, minimum: 2)
        precondition(arranged == ["a", "c", "e"], "tired songs go when enough fresh ones are left")
        let topped = BrainFatigueMemory.arrange(items, keys: { [$0] }, tired: tired, minimum: 4)
        precondition(topped == ["a", "c", "e", "b"], "tired songs fill up to the minimum, in order")
        let allTired = BrainFatigueMemory.arrange(["b", "d"], keys: { [$0] }, tired: tired, minimum: 10)
        precondition(allTired == ["b", "d"], "a shelf never ends up empty")
    }

    // MARK: - Blocks (B4b)

    static func blocksAreLaw() {
        var blocks = BrainBlocks()
        precondition(blocks.isEmpty && blocks.summary == "none")
        precondition(!blocks.blocks(artistKeys: ["a"], songKeys: ["s"]))

        // An artist is blocked also as a guest.
        precondition(blocks.toggleArtist(key: "anuel aa", name: "Anuel AA"))
        precondition(blocks.blocks(artistKeys: ["roa", "anuel aa"], songKeys: []), "a guest counts")
        precondition(!blocks.blocks(artistKeys: ["roa"], songKeys: []))
        precondition(!blocks.toggleArtist(key: "", name: "nobody"), "no key, no block")

        // A song is blocked under every key, so another source's copy is too.
        let canonical = BrainFatigueMemory.keys(id: "deezer:track:1", title: "IA", artist: "Clarent")
        let youtube = BrainFatigueMemory.keys(id: "yt:9", title: "IA (Official Video)", artist: "Clarent")
        precondition(blocks.toggleSong(keys: canonical, name: "IA — Clarent"))
        precondition(blocks.isSongBlocked(youtube), "the same song from YouTube is blocked too")
        precondition(blocks.blocks(artistKeys: ["clarent"], songKeys: youtube))
        precondition(!blocks.blocks(artistKeys: ["clarent"], songKeys: ["yt:other"]), "the artist's other songs stay")
        precondition(blocks.summary == "1 artist (Anuel AA) · 1 song (IA — Clarent)")

        let data = try? JSONEncoder().encode(blocks)
        let back = data.flatMap { try? JSONDecoder().decode(BrainBlocks.self, from: $0) }
        precondition(back == blocks, "blocks survive the disk")

        // Undo: toggling again unblocks, from any of the song's keys.
        precondition(!blocks.toggleSong(keys: youtube, name: "IA — Clarent"))
        precondition(!blocks.isSongBlocked(canonical))
        precondition(!blocks.toggleArtist(key: "anuel aa", name: "Anuel AA"))
        precondition(blocks.isEmpty && blocks.blockedSongs.isEmpty && blocks.artistNames.isEmpty)

        // The brain diagnostics list them.
        var listed = BrainBlocks()
        listed.toggleArtist(key: "b", name: "Bee")
        listed.toggleArtist(key: "a", name: "Ay")
        let report = BrainDiagnostics(.empty, blocks: listed).report
        precondition(report.contains("Never recommended: 2 artists (Ay, Bee)"))
        precondition(BrainDiagnostics(.empty).report.contains("Never recommended: none"))
    }
}
