import Foundation

@main
struct FailureResumeChecks {
    static func main() {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ label: String) {
            precondition(condition(), label)
            count += 1
        }
        let duration = 225.550408
        let values: [Double?] = [nil, -1, 0, 0.001, 1, 153.218, 222.562, duration, duration + 1, .nan, .infinity]
        func valid(_ value: Double?) -> Bool {
            guard let value else { return false }
            return value.isFinite && value > 0 && value < duration
        }
        for raw in values {
            for observed in values {
                for aligned in [false, true] {
                    for seekPending in [false, true] {
                        let expected = aligned && !seekPending
                            ? (valid(raw) ? raw : (valid(observed) ? observed : nil)) : nil
                        check(InterruptedPlaybackPosition.capture(raw: raw, observed: observed,
                            aligned: aligned, seekPending: seekPending, duration: duration) == expected, "capture")
                    }
                }
            }
        }
        for position in [0.001, 1, 153.218, 222.562] {
            let snapshot = InterruptedPlaybackPosition(videoId: "track", generation: 44,
                position: position, capturedAt: 100)
            for id in [nil, "track", "other"] as [String?] {
                for gen in [43, 44, 45] {
                    for age in [-1.0, 0, 1, 44.999, 45, 46, .infinity, .nan] {
                        let expected = id == "track" && gen == 44 && age.isFinite && age >= 0 && age < 45
                        check(snapshot.target(videoId: id, generation: gen, now: 100 + age, duration: duration)
                            == (expected ? position : nil), "identity and age")
                    }
                }
            }
            for _ in 0..<3 {
                check(snapshot.target(videoId: "track", generation: 44, now: 110, duration: duration) == position,
                    "resume must not consume position")
            }
            check(snapshot.target(videoId: "track", generation: 44, now: 110, duration: position) == nil,
                "do not seek past shorter file")
            check(snapshot.target(videoId: "track", generation: 44, now: 110, duration: 0) == position,
                "unknown duration")
            check(!snapshot.confirmed(videoId: "track", generation: 44, now: 110, duration: duration, observed: 0),
                "zero clock is not confirmation")
            check(snapshot.confirmed(videoId: "track", generation: 44, now: 110, duration: duration, observed: position),
                "matching clock")
            check(!snapshot.confirmed(videoId: "track", generation: 45, now: 110, duration: duration, observed: position),
                "stale clock")
        }
        print("FAILURE_RESUME_POLICY_PASS cases=\(count)")
    }
}
