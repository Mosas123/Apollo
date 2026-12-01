import Foundation

/// The places that recommend songs. A song one of them offered today is
/// not offered again by another one the same day.
enum BrainShelf: String, Codable, CaseIterable, Sendable {
    case dailyDiscover
    case forYou
    case surprise
    case radio
    case autoplay
    /// Not a shelf: songs that played, from anywhere. Tired for every shelf.
    case played
}

/// One song offered by a shelf (or played) at a moment.
struct BrainExposure: Codable, Equatable, Sendable {
    let key: String
    let shelf: BrainShelf
    let at: Date
}

/// Memory against repetition: what each shelf offered today and what was
/// played. Recommendation shelves skip songs another shelf already offered
/// today (or that played today); the radio only lowers their weight. Pure.
struct BrainFatigueMemory: Codable, Equatable, Sendable {
    var exposures: [BrainExposure] = []

    /// Kept for two days (enough for "today" in any time zone change), and
    /// never more than this many entries.
    static let retention: TimeInterval = 2 * 24 * 60 * 60
    static let maximumExposures = 5000
    /// Weight of a tired song in the radio pool: it can still play, later.
    static let radioWeight = 0.7

    /// Records songs offered by `shelf` (or played). A song already recorded
    /// for that shelf today isn't recorded twice.
    mutating func record(_ keys: [String], shelf: BrainShelf, at date: Date, calendar: Calendar) {
        var known = Set(
            exposures
                .filter { $0.shelf == shelf && calendar.isDate($0.at, inSameDayAs: date) }
                .map(\.key)
        )
        for key in keys where !key.isEmpty && known.insert(key).inserted {
            exposures.append(BrainExposure(key: key, shelf: shelf, at: date))
        }
        self = pruned(now: date)
    }

    /// Keys `shelf` should not offer today: what other shelves offered today
    /// and everything that played today. A shelf's own offers stay fresh for
    /// it, so rebuilding a shelf keeps it stable.
    func tiredKeys(for shelf: BrainShelf, now: Date, calendar: Calendar) -> Set<String> {
        Set(
            exposures
                .filter { exposure in
                    calendar.isDate(exposure.at, inSameDayAs: now)
                        && (exposure.shelf == .played || exposure.shelf != shelf)
                }
                .map(\.key)
        )
    }

    func pruned(now: Date) -> BrainFatigueMemory {
        let recent = exposures.filter { now.timeIntervalSince($0.at) < Self.retention }
        return BrainFatigueMemory(exposures: Array(recent.suffix(Self.maximumExposures)))
    }

    /// The keys a song is known by: its id, and its folded title + first
    /// artist, so the same song from Spotify and from YouTube meet.
    static func keys(id: String, title: String, artist: String) -> [String] {
        var keys: [String] = []
        if !id.isEmpty { keys.append(id) }
        let name = fold(title)
        if !name.isEmpty {
            keys.append("t:\(name)|\(fold(artist))")
        }
        return keys
    }

    /// Fresh items first, in their order. Tired ones are only appended when
    /// that leaves fewer than `minimum`, so a shelf never ends up empty.
    static func arrange<Item>(
        _ items: [Item],
        keys: (Item) -> [String],
        tired: Set<String>,
        minimum: Int
    ) -> [Item] {
        var fresh: [Item] = []
        var stale: [Item] = []
        for item in items {
            if keys(item).contains(where: { tired.contains($0) }) {
                stale.append(item)
            } else {
                fresh.append(item)
            }
        }
        let missing = max(minimum - fresh.count, 0)
        return fresh + stale.prefix(missing)
    }

    /// Lowercased, without accents, without anything in brackets and with
    /// single spaces: "Tití Me Preguntó (Remix)" → "titi me pregunto".
    static func fold(_ text: String) -> String {
        var depth = 0
        var kept = ""
        for character in text {
            if character == "(" || character == "[" {
                depth += 1
            } else if character == ")" || character == "]" {
                depth = max(depth - 1, 0)
            } else if depth == 0 {
                kept.append(character)
            }
        }
        let folded = kept
            .folding(options: [.caseInsensitive, .diacriticInsensitive], locale: Locale(identifier: "en_US_POSIX"))
            .lowercased()
        return folded
            .split { !($0.isLetter || $0.isNumber) }
            .joined(separator: " ")
    }
}
