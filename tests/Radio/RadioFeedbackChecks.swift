import Foundation

@main
struct RadioFeedbackChecks {
    static func main() {
        var likes = RadioFeedbackTracker()
        let first = likes.recordLike(artist: "a", style: "genre:a")
        precondition(first.boostArtists.contains("a"))
        precondition(!first.shouldRetune)
        let second = likes.recordLike(artist: "a", style: "genre:a")
        precondition(second.shouldRetune)

        var skips = RadioFeedbackTracker()
        _ = skips.recordSkip(artist: "same", style: "genre:x", early: true, progress: 0.1)
        let secondSkip = skips.recordSkip(
            artist: "same", style: "genre:x", early: true, progress: 0.1
        )
        precondition(secondSkip.suppressArtists.contains("same"))
        precondition(secondSkip.shouldRetune)

        var aggressive = RadioFeedbackTracker()
        _ = aggressive.recordSkip(artist: "a", style: "genre:1", early: false, progress: 0.5)
        _ = aggressive.recordSkip(artist: "b", style: "genre:2", early: false, progress: 0.5)
        let third = aggressive.recordSkip(artist: "c", style: "genre:3", early: false, progress: 0.5)
        precondition(third.discoveryDelta > 0)
        precondition(third.shouldRetune)

        var mixed = RadioFeedbackTracker()
        _ = mixed.recordLike(artist: "artist", style: "genre:liked")
        _ = mixed.recordSkip(artist: "artist", style: "genre:skipped", early: true, progress: 0.2)
        let conflict = mixed.recordSkip(
            artist: "artist", style: "genre:skipped", early: true, progress: 0.2
        )
        precondition(!conflict.suppressArtists.contains("artist"))
        precondition(conflict.suppressStyles.contains("genre:skipped"))

        likes.reset()
        precondition(!likes.hasMeaningfulSignal)
        print("RadioFeedbackChecks passed")
    }
}
