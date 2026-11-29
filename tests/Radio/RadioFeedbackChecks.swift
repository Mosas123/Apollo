import Foundation

@main
struct RadioFeedbackChecks {
    static func main() {
        var tracker = RadioFeedbackTracker()
        precondition(tracker.recordSkip(artist: "a", early: false) == RadioFeedbackDecision())
        let second = tracker.recordSkip(artist: "b", early: false)
        precondition(second.discoveryDelta > 0)
        precondition(second.suppressArtist == nil)

        var repeated = RadioFeedbackTracker()
        _ = repeated.recordSkip(artist: "same", early: false)
        let suppress = repeated.recordSkip(artist: "same", early: true)
        precondition(suppress.suppressArtist == "same")
        precondition(suppress.discoveryDelta >= 0.18)

        var likes = RadioFeedbackTracker()
        let firstLike = likes.recordLike(artist: "liked")
        precondition(firstLike.boostArtist == "liked")
        let secondLike = likes.recordLike(artist: "liked")
        precondition(secondLike.discoveryDelta < 0)
        precondition(secondLike.varietyDelta < 0)

        tracker.reset()
        precondition(!tracker.hasMeaningfulSignal)
        print("RadioFeedbackChecks passed")
    }
}
