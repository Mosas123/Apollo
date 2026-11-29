import Foundation

/// What a sequence of session interactions should change. One decision may
/// update several axes, but only one retune should be requested.
struct RadioFeedbackDecision: Equatable, Sendable {
    var suppressArtists: Set<String> = []
    var boostArtists: Set<String> = []
    var suppressStyles: Set<String> = []
    var boostStyles: Set<String> = []
    var discoveryDelta: Double = 0
    var varietyDelta: Double = 0
    var energyDelta: Double = 0
    var shouldRetune = false
    var reason: String?

    var isEmpty: Bool {
        suppressArtists.isEmpty && boostArtists.isEmpty
            && suppressStyles.isEmpty && boostStyles.isEmpty
            && discoveryDelta == 0 && varietyDelta == 0 && energyDelta == 0
    }
}

/// Short-term session memory. Old interactions decay; the latest 8 events are
/// what can trigger a course correction.
struct RadioFeedbackTracker {
    private enum Kind { case like, skip }

    private struct Event {
        let kind: Kind
        let artist: String
        let style: String
        let weight: Double
    }

    private var events: [Event] = []
    private let window = 8

    mutating func reset() {
        events.removeAll(keepingCapacity: true)
    }

    var hasMeaningfulSignal: Bool { !events.isEmpty }

    mutating func recordLike(artist: String, style: String) -> RadioFeedbackDecision {
        append(Event(kind: .like, artist: artist, style: style, weight: 1.0))
        var decision = RadioFeedbackDecision()

        let artistWeight = weightedSum(kind: .like, artist: artist)
        if artistWeight >= 0.8, !artist.isEmpty {
            decision.boostArtists.insert(artist)
        }
        let styleWeight = weightedSum(kind: .like, style: style)
        if styleWeight >= 0.8, !style.isEmpty {
            decision.boostStyles.insert(style)
        }

        let streak = consecutive(.like)
        if streak >= 3 {
            decision.discoveryDelta = -0.10
            decision.varietyDelta = -0.05
            decision.shouldRetune = true
            decision.reason = "Modo refuerzo"
        } else if artistWeight >= 1.8 || styleWeight >= 1.8 {
            decision.shouldRetune = true
            decision.reason = "Más de lo que te gusta"
        }
        return decision
    }

    mutating func recordSkip(
        artist: String,
        style: String,
        early: Bool,
        progress: Double
    ) -> RadioFeedbackDecision {
        let weight: Double
        if early {
            weight = 1.5
        } else if progress < 0.8 {
            weight = 0.8
        } else {
            weight = 0.35
        }
        append(Event(kind: .skip, artist: artist, style: style, weight: weight))
        var decision = RadioFeedbackDecision()

        let artistSkips = weightedSum(kind: .skip, artist: artist)
        let styleSkips = weightedSum(kind: .skip, style: style)
        let likedStyles = events
            .filter { $0.kind == .like && $0.artist == artist }
            .map(\.style)
            .filter { !$0.isEmpty }

        if artistSkips >= 2.0, !artist.isEmpty {
            if let liked = likedStyles.first, liked != style {
                // The user liked this artist's other sound; punish the style,
                // not the whole artist.
                if !style.isEmpty { decision.suppressStyles.insert(style) }
                decision.reason = "Menos este estilo"
            } else {
                decision.suppressArtists.insert(artist)
                decision.reason = "Menos \(artist)"
            }
        }
        if styleSkips >= 2.0, !style.isEmpty {
            decision.suppressStyles.insert(style)
        }

        let streak = consecutive(.skip)
        if streak >= 3 {
            decision.discoveryDelta = 0.18
            decision.varietyDelta = 0.12
            decision.energyDelta = -0.06
            decision.shouldRetune = true
            decision.reason = "Cambiando el rumbo"
        } else if artistSkips >= 2.0 || styleSkips >= 2.0 {
            decision.shouldRetune = true
        }
        return decision
    }

    private mutating func append(_ event: Event) {
        events.append(event)
        if events.count > window {
            events.removeFirst(events.count - window)
        }
    }

    private func weightedSum(kind: Kind, artist: String? = nil, style: String? = nil) -> Double {
        var total = 0.0
        let reversed = Array(events.reversed())
        for (index, event) in reversed.enumerated() {
            guard event.kind == kind else { continue }
            if let artist, event.artist != artist { continue }
            if let style, event.style != style { continue }
            total += event.weight * pow(0.8, Double(index))
        }
        return total
    }

    private func consecutive(_ kind: Kind) -> Int {
        var count = 0
        for event in events.reversed() {
            guard event.kind == kind else { break }
            count += 1
        }
        return count
    }
}
