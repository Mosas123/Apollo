import Foundation

@main
struct RadioLeadInPolicyChecks {
    static func main() {
        let calm = RadioLeadInPolicy(seedMood: .calm, energyOverride: false)
        precondition(calm.allows(.familiar))
        precondition(!calm.allows(.party))
        precondition(calm.allows(.romance))

        let energetic = RadioLeadInPolicy(seedMood: .energetic, energyOverride: false)
        precondition(energetic.allows(.party))
        precondition(!energetic.allows(.romance))

        let override = RadioLeadInPolicy(seedMood: .calm, energyOverride: true)
        precondition(override.allows(.party))

        let neutral = RadioLeadInPolicy(seedMood: .neutral, energyOverride: false)
        precondition(neutral.allows(.party) && neutral.allows(.romance))

        precondition(
            neutral.priority(intent: .familiar, score: 0.5)
                > neutral.priority(intent: .genre, score: 0.5)
        )
        precondition(
            neutral.priority(intent: .genre, score: 0.5)
                > neutral.priority(intent: .popular, score: 0.5)
        )
        precondition(
            neutral.priority(intent: .popular, score: 0.5)
                > neutral.priority(intent: .discover, score: 0.5)
        )
        print("RadioLeadInPolicyChecks passed")
    }
}
