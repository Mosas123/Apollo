// Exercise the actual dispatch outcome policy used by PlaybackManager.
@main struct PlaybackDispatchOutcomeChecks {
    static func main() {
        let expected: [(PlaybackDispatchOutcome, PlaybackDispatchOutcome.RecallAction)] = [
            (.accepted, .publish), (.rejected, .reject),
            (.superseded, .stop), (.failureHandled, .stop)
        ]
        precondition(PlaybackDispatchOutcome.allCases.count == expected.count)
        for (outcome, action) in expected {
            precondition(outcome.recallAction == action)
        }
        print("PLAYBACK_DISPATCH_OUTCOME_PASS cases=5")
    }
}
