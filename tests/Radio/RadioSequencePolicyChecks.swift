import Foundation

@main
struct RadioSequencePolicyChecks {
    static func main() {
        precondition(RadioSequencePolicy.allows(artist: "a", recentArtists: ["a"], variety: 0.5))
        precondition(!RadioSequencePolicy.allows(artist: "a", recentArtists: ["a", "a"], variety: 0.5))
        precondition(!RadioSequencePolicy.allows(
            artist: "a",
            recentArtists: ["a", "b", "a", "c", "d", "e", "f", "g", "h", "a"],
            variety: 0.5
        ))
        let accepted = RadioSequencePolicy.acceptedIndices(
            candidates: ["a", "a", "a", "b", "b", "c"],
            existing: [],
            variety: 0.5
        )
        precondition(accepted == [0, 1, 3, 4, 5])
        print("RadioSequencePolicyChecks passed")
    }
}
