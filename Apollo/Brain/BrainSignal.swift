import Foundation

/// Where a play came from. The brain learns differently from what the
/// listener chose (search, library) and from what we recommended (radio,
/// Home picks, Surprise me).
enum BrainSurface: String, Codable, CaseIterable, Sendable {
    case home
    case search
    case library
    case album
    case artist
    case playlist
    case radio
    case autoplay
    case liveRadio
    case explore
    case surprise
    case recommendation
    case other

    /// We picked it, not the listener.
    var isRecommended: Bool {
        switch self {
        case .home, .radio, .autoplay, .surprise, .recommendation: return true
        default: return false
        }
    }

    /// The queue's surface from the caller's context label (see
    /// `PlaybackQueue`) and, when the label says nothing, the tab it was
    /// started from (0 Home, 1 Radio, 2 Library, 3 Search, 4 Explore).
    static func classify(context: String?, tabIndex: Int) -> BrainSurface {
        let label = (context ?? "").lowercased()
        let hints: [(String, BrainSurface)] = [
            ("surprise", .surprise),
            ("similarto", .recommendation),
            ("quick picks", .home),
            ("search", .search),
            ("library", .library),
            ("history", .library),
            ("album", .album),
            ("artist", .artist),
            ("top songs", .artist),
            ("playlist", .playlist)
        ]
        for (hint, surface) in hints where label.contains(hint) {
            return surface
        }
        switch tabIndex {
        case 0: return .home
        case 1: return .liveRadio
        case 2: return .library
        case 3: return .search
        case 4: return .explore
        default: return .other
        }
    }
}

/// What happened.
enum BrainSignalKind: String, Codable, Sendable {
    case play
    case complete
    /// Skipped before `BrainSignalPolicy.earlySkipSeconds`: a clear "not this".
    case earlySkip
    /// Skipped later: a weak signal (often just "enough of this one").
    case lateSkip
    case like
    case unlike
    /// A radio control changed (Discovery, Variety, Energy): `detail` says which.
    case control
}

/// Part of the day, so the brain can learn "moments" (mornings vs nights).
enum BrainTimeSlot: String, Codable, CaseIterable, Sendable {
    case morning
    case afternoon
    case night
    case lateNight

    static func of(hour: Int) -> BrainTimeSlot {
        switch hour {
        case 5..<12: return .morning
        case 12..<18: return .afternoon
        case 18..<24: return .night
        default: return .lateNight
        }
    }
}

/// One thing the listener did, with the context the brain learns from.
/// Kept only on the device.
struct BrainSignal: Codable, Equatable, Sendable {
    let kind: BrainSignalKind
    let at: Date
    /// `catalogID ?? videoId` of the song; empty for control changes.
    let songKey: String
    /// Every credited act, normalised, primary first.
    let artistKeys: [String]
    let surface: BrainSurface
    let slot: BrainTimeSlot
    let weekend: Bool
    /// False when the listener said "don't learn from this session": the
    /// signal is kept for diagnostics but teaches nothing.
    let counts: Bool
    /// Radio context: the song's ring (0 anchor, 1 near, 2 discovery),
    /// whether it was part of the opening, and the energy jump from the
    /// previous song when both were known.
    var ring: Int?
    var inOpening = false
    var energyJump: Double?
    /// Control changes: "discovery=explore", "variety=varied"…
    var detail: String?
}

/// Pure rules for turning playback facts into signals.
enum BrainSignalPolicy {
    static let earlySkipSeconds: TimeInterval = 30

    static func skipKind(at position: TimeInterval) -> BrainSignalKind {
        position.isFinite && position < earlySkipSeconds ? .earlySkip : .lateSkip
    }

    /// Time slot and weekend flag of `date` in `calendar`'s time zone.
    static func moment(of date: Date, calendar: Calendar) -> (slot: BrainTimeSlot, weekend: Bool) {
        let hour = calendar.component(.hour, from: date)
        return (BrainTimeSlot.of(hour: hour), calendar.isDateInWeekend(date))
    }

    /// Signals older than this are dropped from the on-device log.
    static let retention: TimeInterval = 90 * 24 * 60 * 60
    /// The log never keeps more than this many signals.
    static let maximumSignals = 20_000

    /// Drops old signals and keeps the newest `maximumSignals`.
    static func pruned(_ signals: [BrainSignal], now: Date) -> [BrainSignal] {
        let recent = signals.filter { now.timeIntervalSince($0.at) < retention }
        return Array(recent.suffix(maximumSignals))
    }
}
