import Foundation

/// What a skip/like sequence should change in the live station.
struct RadioFeedbackDecision: Equatable, Sendable {
    var suppressArtist: String?
    var boostArtist: String?
    var discoveryDelta: Double = 0
    var varietyDelta: Double = 0
    var reason: String?
}

/// Session-local learning. It is deliberately separate from the persistent
/// bandit: this only reacts to what the user is doing in the current station.
struct RadioFeedbackTracker {
    private var consecutiveSkips = 0
    private var consecutiveLikes = 0
    private var skipCounts: [String: Int] = [:]

    mutating func reset() {
        consecutiveSkips = 0
        consecutiveLikes = 0
        skipCounts.removeAll(keepingCapacity: true)
    }

    mutating func recordSkip(artist: String, early: Bool) -> RadioFeedbackDecision {
        consecutiveSkips += 1
        consecutiveLikes = 0
        if !artist.isEmpty {
            skipCounts[artist, default: 0] += 1
        }

        var decision = RadioFeedbackDecision()
        if consecutiveSkips >= 2 {
            decision.discoveryDelta = early ? 0.18 : 0.12
            decision.varietyDelta = 0.10
            decision.reason = "Más descubrimiento y variedad"
            consecutiveSkips = 0
        }
        if !artist.isEmpty, skipCounts[artist, default: 0] >= 2 {
            decision.suppressArtist = artist
            decision.reason = "Menos \(artist)"
            skipCounts[artist] = 0
        }
        return decision
    }

    mutating func recordLike(artist: String) -> RadioFeedbackDecision {
        consecutiveLikes += 1
        consecutiveSkips = 0
        if !artist.isEmpty { skipCounts[artist] = 0 }

        var decision = RadioFeedbackDecision()
        if !artist.isEmpty {
            decision.boostArtist = artist
        }
        if consecutiveLikes >= 2 {
            decision.discoveryDelta = -0.08
            decision.varietyDelta = -0.05
            decision.reason = "Más de lo que te gusta"
            consecutiveLikes = 0
        }
        return decision
    }

    var hasMeaningfulSignal: Bool {
        consecutiveSkips > 0 || consecutiveLikes > 0
    }
}
