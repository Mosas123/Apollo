import Foundation

struct RadioSessionDiagnostics: Identifiable, Sendable {
    let id = UUID()
    let seedTitle: String
    let elapsed: TimeInterval
    let phase: String
    let mode: String
    let tuning: RadioTuning
    let queueAhead: Int
    let refills: Int
    let likes: Int
    let skips: Int
    let uniqueArtists: Int
    let discoveryItems: Int
    let discoveryRatio: Double
    let fatigued: Bool
    let suppressedArtists: Int
    let boostedArtists: Int
    let isRefilling: Bool
}
