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
    /// Keys already queued/played in this radio session, passed to refills so
    /// the same station cache never returns duplicate tracks.
    var excludedSongs: Set<String> = []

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
