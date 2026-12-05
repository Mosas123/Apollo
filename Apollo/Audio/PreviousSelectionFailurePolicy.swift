// A source failure must not reverse an explicit Previous selection.
// This policy only narrows an existing automatic forward-skip decision.
enum PreviousSelectionFailurePolicy {
    static func allowsForwardSkip(
        existingPolicyAllows: Bool,
        previousSelectionGeneration: Int?,
        currentGeneration: Int
    ) -> Bool {
        guard existingPolicyAllows else { return false }
        return previousSelectionGeneration != currentGeneration
    }
}
