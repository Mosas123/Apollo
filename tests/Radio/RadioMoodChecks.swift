import Foundation

@main
struct RadioMoodChecks {
    static func main() {
        precondition(RadioMood.from(tags: ["salsa", "party", "dance"]) == .energetic)
        precondition(RadioMood.from(tags: ["ballad", "romantic", "acoustic"]) == .calm)
        precondition(RadioMood.from(tags: ["rock", "indie"]) == .neutral)
        precondition(RadioMood.from(tags: []) == .neutral)
        print("RadioMoodChecks passed")
    }
}
