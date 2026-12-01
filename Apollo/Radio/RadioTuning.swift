import Foundation

/// Familiar ↔ Explore. Sets how picks are shared between the three rings and
/// whether well-known or lesser-known tracks win inside a ring.
enum RadioDiscovery: String, CaseIterable, Identifiable, Sendable {
    case familiar
    case balanced
    case explore

    var id: String { rawValue }

    /// Target share of picks for rings 0 / 1 / 2. Soft targets: the artist
    /// rule always wins when a ring has nothing eligible.
    var ringShares: [Double] {
        switch self {
        case .familiar: return [0.5, 0.4, 0.1]
        case .balanced: return [0.25, 0.5, 0.25]
        case .explore: return [0.1, 0.4, 0.5]
        }
    }

    /// Score bonus for popular (+) or lesser-known (−) tracks inside a ring.
    var popularityBias: Double {
        switch self {
        case .familiar: return 0.15
        case .balanced: return 0
        case .explore: return -0.15
        }
    }
}

/// Focused ↔ Varied. Maps to the single artist rule of the station.
enum RadioVariety: String, CaseIterable, Identifiable, Sendable {
    case focused
    case balanced
    case varied

    var id: String { rawValue }

    var rule: RadioArtistRule {
        switch self {
        case .focused: return RadioArtistRule(minGap: 3, windowSize: 20, maxPerWindow: 4)
        case .balanced: return RadioArtistRule(minGap: 5, windowSize: 20, maxPerWindow: 3)
        case .varied: return RadioArtistRule(minGap: 8, windowSize: 20, maxPerWindow: 2)
        }
    }

    /// Songs of another known subgenre (salsa on a bachata station) allowed
    /// among the last 8 before the next one must be of the station's
    /// subgenre, or unknown, while one is left.
    var otherSubgenres: Int {
        switch self {
        case .focused: return 1
        case .balanced: return 3
        case .varied: return 5
        }
    }
}

/// Calmer ↔ more energy, relative to the seed. Shown in the queue now,
/// active once energy data exists (roadmap phase 4).
enum RadioEnergyShift: String, CaseIterable, Identifiable, Sendable {
    case calmer
    case same
    case more

    var id: String { rawValue }
}

/// Live, session-only controls of a song radio.
struct RadioTuning: Equatable, Sendable {
    var discovery: RadioDiscovery = .balanced
    var variety: RadioVariety = .balanced
    var energy: RadioEnergyShift = .same
}
