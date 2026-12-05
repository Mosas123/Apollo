@main
struct PreviousSelectionFailureChecks {
    static func main() {
        var cases = 0
        for existing in [false, true] {
            for current in 0...7 {
                for previous in [nil, 0, 1, 2, 3, 4, 5, 6, 7] as [Int?] {
                    let result = PreviousSelectionFailurePolicy.allowsForwardSkip(
                        existingPolicyAllows: existing,
                        previousSelectionGeneration: previous,
                        currentGeneration: current
                    )
                    let expected = existing && (previous == nil || previous! != current)
                    precondition(result == expected, "generation or existing gate mismatch")
                    cases += 1
                }
            }
        }
        // A -> B -> Previous A: only the explicit Previous generation is protected.
        precondition(!PreviousSelectionFailurePolicy.allowsForwardSkip(existingPolicyAllows: true,
            previousSelectionGeneration: 3, currentGeneration: 3))
        cases += 1
        // A newer Next supersedes Previous; its existing forward-skip policy is preserved.
        precondition(PreviousSelectionFailurePolicy.allowsForwardSkip(existingPolicyAllows: true,
            previousSelectionGeneration: 3, currentGeneration: 4))
        cases += 1
        // Pause / failure budget / no successor remain governed by the original gate.
        precondition(!PreviousSelectionFailurePolicy.allowsForwardSkip(existingPolicyAllows: false,
            previousSelectionGeneration: 3, currentGeneration: 4))
        cases += 1
        print("PREVIOUS_SELECTION_FAILURE_POLICY_PASS cases=\(cases)")
    }
}
