//
//  RadioOptions.swift
//  Apollo
//
//  Created by 686udjie on 26/09/2026.
//

import Foundation

enum RadioStyle: String, CaseIterable, Identifiable {
    case similar
    case variety
    case deepCuts

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .similar: return "Similar"
        case .variety: return "Variety"
        case .deepCuts: return "Deep Cuts"
        }
    }

    var description: String {
        switch self {
        case .similar: return "Closest matches to this song"
        case .variety: return "Wider mix around this song"
        case .deepCuts: return "Lesser-known related tracks"
        }
    }
}

enum RadioUsageMode: String, CaseIterable, Identifiable, Sendable {
    case balanced
    case sleep
    case store
    case work
    case party

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .balanced: return "Balanced"
        case .sleep: return "Sleep"
        case .store: return "Store"
        case .work: return "Work"
        case .party: return "Party"
        }
    }

    func applied(to tuning: RadioTuning) -> RadioTuning {
        var result = tuning
        switch self {
        case .balanced:
            break
        case .sleep:
            result.discovery = max(0, result.discovery - 0.1)
            result.artistVariety = max(0, result.artistVariety - 0.1)
            result.energy = max(-1, result.energy - 0.3)
        case .store:
            result.discovery = min(1, result.discovery + 0.15)
            result.artistVariety = min(1, result.artistVariety + 0.2)
        case .work:
            result.artistVariety = min(1, result.artistVariety + 0.05)
        case .party:
            result.energy = min(1, result.energy + 0.25)
            result.discovery = min(1, result.discovery + 0.05)
        }
        return result
    }
}

enum RadioPreset: String, CaseIterable, Identifiable, Sendable {
    case stay
    case explore
    case surprise

    var id: String { rawValue }
    var displayName: String {
        switch self {
        case .stay: return "Quedarme aquí"
        case .explore: return "Explorar un poco"
        case .surprise: return "Sorpréndeme"
        }
    }

    func applied(to tuning: RadioTuning) -> RadioTuning {
        var result = tuning
        switch self {
        case .stay:
            result.discovery = 0.20
            result.artistVariety = 0.35
            result.energy = -0.05
            result.pure = false
        case .explore:
            result.discovery = 0.70
            result.artistVariety = 0.65
            result.energy = 0
            result.pure = false
        case .surprise:
            result.discovery = 0.90
            result.artistVariety = 0.80
            result.energy = 0.15
            result.pure = false
        }
        return result
    }
}

/// Live, session-only radio controls. These are not persisted; they describe
/// how the current station should feel right now.
struct RadioTuning: Equatable, Sendable {
    /// 0 = familiar, 1 = exploratory.
    var discovery: Double = 0.5
    /// 0 = focused on the seed artist, 1 = wider artist variety.
    var artistVariety: Double = 0.5
    /// -1 = calmer, 0 = neutral, 1 = more energetic.
    var energy: Double = 0
    /// Pure radio uses only the seed + co-listening signals, not the user's
    /// personal affinity/history.
    var pure: Bool = false
    var mode: RadioUsageMode = .balanced
}

struct RadioOptions {
    var style: RadioStyle = .similar
    var tuning: RadioTuning = RadioTuning()
    var limit: Int = 25
    var allowExplicit: Bool = true
    /// 0 = use the style default.
    var maxPerArtist: Int = 0
    /// 0 = use the style default.
    var maxPerAlbum: Int = 0
    /// Session-only negative/positive artist signals from skips and likes.
    var suppressedArtists: Set<String> = []
    var boostedArtists: Set<String> = []
    var suppressedStyles: Set<String> = []
    var boostedStyles: Set<String> = []
    /// Keys already queued/played in this radio session, passed to refills so
    /// the same station cache never returns duplicate tracks.
    var excludedSongs: Set<String> = []
    /// Number of tracks already in the session before this batch; drives the
    /// 12-track arc instead of restarting at position 0 on every refill.
    var positionOffset: Int = 0

    static let `default` = RadioOptions()
}

extension RadioOptions {
    static var saved: RadioOptions {
        let settings = SettingsStore.shared
        return RadioOptions(
            style: settings.lastRadioStyle,
            limit: settings.lastRadioLimit,
            allowExplicit: settings.lastRadioAllowExplicit,
            maxPerArtist: settings.lastRadioMaxPerArtist,
            maxPerAlbum: settings.lastRadioMaxPerAlbum
        )
    }

    func save() {
        let settings = SettingsStore.shared
        settings.lastRadioStyle = style
        settings.lastRadioLimit = limit
        settings.lastRadioAllowExplicit = allowExplicit
        settings.lastRadioMaxPerArtist = maxPerArtist
        settings.lastRadioMaxPerAlbum = maxPerAlbum
    }
}
