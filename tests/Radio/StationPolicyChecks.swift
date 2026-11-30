import Foundation

@main
struct StationPolicyChecks {
    static func main() {
        tagSelectionIsDeterministic()
        print("StationPolicyChecks passed")
    }

    private static func tagSelectionIsDeterministic() {
        let candidates = MusicBrainzTagPolicy.candidates(
            genres: ["Salsa", "Latin"],
            tags: [
                (name: "salsa", count: 9),
                (name: "latin", count: 12),
                (name: "Seen Live", count: 100),
                (name: "", count: 5)
            ]
        )
        precondition(MusicBrainzTagPolicy.select(candidates, limit: 3) == ["Latin", "Salsa"])
        precondition(MusicBrainzTagPolicy.select(candidates, limit: 0) == [])
        precondition(MusicBrainzTagPolicy.select([], limit: 3) == [])

        let fallback = MusicBrainzTagPolicy.candidates(
            genres: ["reggaeton"],
            tags: [
                (name: "reggaeton", count: 20),
                (name: "trap latino", count: 7),
                (name: "latin", count: 7)
            ]
        )
        precondition(MusicBrainzTagPolicy.select(fallback, limit: 2) == ["reggaeton", "latin"])
    }
}
