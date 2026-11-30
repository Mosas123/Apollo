import Foundation

/// Pure checks of Apollo Brain policies. Run by scripts/test-brain.sh.
@main
struct BrainChecks {
    static func main() {
        secretTapsFlipDeveloperMode()
        surfacesAreClassified()
        momentsAndSkips()
        signalLogIsPrunedAndCodable()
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
        precondition(BrainSurface.classify(context: "spotify search", tabIndex: 2) == .search, "the label wins over the tab")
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
}
