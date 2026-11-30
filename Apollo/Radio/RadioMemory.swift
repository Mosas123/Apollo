import Foundation

/// What the radio remembers about one artist across sessions.
struct RadioArtistMemory: Codable, Equatable, Sendable {
    var score: Double
    var updatedAt: Date
}

/// The radio's long-term memory, kept only on the device.
struct RadioMemorySnapshot: Codable, Equatable, Sendable {
    var artists: [String: RadioArtistMemory] = [:]
    /// When each song was played by a radio, for the last week.
    var plays: [String: [Date]] = [:]
    /// Seed song → the songs that opened a radio from it, and when. Starting
    /// the same radio again opens with other safe picks.
    var openings: [String: [String: Date]] = [:]

    private enum CodingKeys: String, CodingKey {
        case artists, plays, openings
    }
}

extension RadioMemorySnapshot {
    /// Memory files written before `openings` existed still load.
    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        artists = try container.decodeIfPresent([String: RadioArtistMemory].self, forKey: .artists) ?? [:]
        plays = try container.decodeIfPresent([String: [Date]].self, forKey: .plays) ?? [:]
        openings = try container.decodeIfPresent([String: [String: Date]].self, forKey: .openings) ?? [:]
    }
}

/// Pure rules of the long-term memory. Likes and skips from past sessions
/// still count, but fade (half-life 30 days), and songs a radio played a lot
/// this week step back so it does not feel repetitive.
enum RadioMemoryPolicy {
    static let halfLife: TimeInterval = 30 * 24 * 60 * 60
    static let playWindow: TimeInterval = 7 * 24 * 60 * 60
    static let scoreLimit: Double = 5

    static let likeDelta: Double = 1
    static let completedDelta = 0.2
    static let lateSkipDelta = -0.3
    static let earlySkipDelta: Double = -1

    static func decayed(_ memory: RadioArtistMemory, now: Date) -> Double {
        let age = max(now.timeIntervalSince(memory.updatedAt), 0)
        return memory.score * pow(0.5, age / halfLife)
    }

    static func recording(_ delta: Double, into memory: RadioArtistMemory?, now: Date) -> RadioArtistMemory {
        let current = memory.map { decayed($0, now: now) } ?? 0
        let next = min(max(current + delta, -scoreLimit), scoreLimit)
        return RadioArtistMemory(score: next, updatedAt: now)
    }

    /// Multiplier for an artist's songs in a new session: a gentle push,
    /// never a ban (the session's own feedback handles strong reactions).
    static func artistWeight(_ memory: RadioArtistMemory?, now: Date) -> Double {
        guard let memory else { return 1 }
        return min(max(exp(decayed(memory, now: now) * 0.12), 0.55), 1.6)
    }

    /// Songs a radio already played this week step back.
    static func overplayFactor(plays: [Date]?, now: Date) -> Double {
        let recent = (plays ?? []).filter { now.timeIntervalSince($0) < playWindow }.count
        switch recent {
        case 0: return 1
        case 1: return 0.9
        case 2: return 0.8
        default: return 0.7
        }
    }

    /// How long the songs that opened a radio stay out of the next openings
    /// of a radio from the same seed.
    static let openingMemory: TimeInterval = 3 * 24 * 60 * 60

    /// Songs that opened a recent radio from the same seed step back (they
    /// can still play later), so starting it again doesn't show the same
    /// opening. Nil means the song never opened that radio.
    static func openingFactor(openedAt: Date?, now: Date) -> Double {
        guard let openedAt else { return 1 }
        let age = now.timeIntervalSince(openedAt)
        if age < openingMemory { return 0.7 }
        if age < playWindow { return 0.85 }
        return 1
    }

    /// Remembers the songs a radio from `seed` opened with.
    static func recordingOpening(
        _ keys: [String],
        seed: String,
        into snapshot: RadioMemorySnapshot,
        now: Date
    ) -> RadioMemorySnapshot {
        guard !seed.isEmpty else { return snapshot }
        var result = snapshot
        var opened = result.openings[seed] ?? [:]
        for key in keys where !key.isEmpty {
            opened[key] = now
        }
        result.openings[seed] = opened
        return result
    }

    /// Drops plays older than a week and artists whose memory has faded.
    static func pruned(_ snapshot: RadioMemorySnapshot, now: Date) -> RadioMemorySnapshot {
        var result = RadioMemorySnapshot()
        for (artist, memory) in snapshot.artists where abs(decayed(memory, now: now)) >= 0.05 {
            result.artists[artist] = memory
        }
        for (key, dates) in snapshot.plays {
            let recent = dates.filter { now.timeIntervalSince($0) < playWindow }
            if !recent.isEmpty {
                result.plays[key] = recent
            }
        }
        for (seed, opened) in snapshot.openings {
            let recent = opened.filter { now.timeIntervalSince($0.value) < playWindow }
            if !recent.isEmpty {
                result.openings[seed] = recent
            }
        }
        return result
    }
}
