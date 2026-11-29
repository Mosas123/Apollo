import Foundation

/// Pure rules for the first 6–8 tracks of a station. Kept separate from the
/// network/ranker so the lead-in can be tested deterministically.
struct RadioLeadInPolicy {
    let seedMood: RadioMood
    /// The user explicitly moved the energy control; allow the opposite mood.
    let energyOverride: Bool

    func allows(_ intent: StationIntent) -> Bool {
        guard !energyOverride else { return true }
        switch seedMood {
        case .calm: return intent != .party
        case .energetic: return intent != .romance
        case .neutral: return true
        }
    }

    func priority(intent: StationIntent, score: Double) -> Double {
        let bonus: Double
        switch intent {
        case .familiar: bonus = 1.0
        case .deepCuts: bonus = 0.9
        case .genre: bonus = 0.85
        case .popular: bonus = 0.6
        case .discover: bonus = 0.2
        case .romance, .party: bonus = 0.1
        }
        return score + bonus
    }
}
