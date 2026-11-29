import Foundation

@main
struct RadioSessionSimulationChecks {
    static func main() {
        let start = Date()
        var now = start
        var tracks = 0
        var phases = Set<String>()

        // Simulate a four-hour background session with no interactions.
        while now.timeIntervalSince(start) < 4 * 60 * 60 {
            let wave = RadioWavePolicy.adjustment(elapsed: now.timeIntervalSince(start))
            phases.insert(wave.phase)
            let batch = RadioRefillPolicy.batchSize(
                startedAt: start,
                lastInteractionAt: start,
                now: now
            )
            tracks += batch
            now = now.addingTimeInterval(30 * 60)
        }
        precondition(tracks > 0)
        precondition(phases.contains("anchor"))
        precondition(phases.contains("expand"))

        var tracker = RadioFeedbackTracker()
        _ = tracker.recordSkip(artist: "a", style: "genre:a", early: false, progress: 0.5)
        _ = tracker.recordSkip(artist: "b", style: "genre:b", early: false, progress: 0.5)
        let third = tracker.recordSkip(artist: "c", style: "genre:c", early: false, progress: 0.5)
        precondition(third.shouldRetune)
        precondition(third.discoveryDelta > 0)
        print("RadioSessionSimulationChecks passed")
    }
}
