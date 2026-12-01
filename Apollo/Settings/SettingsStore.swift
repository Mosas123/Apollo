//
//  SettingsStore.swift
//  Apollo
//
//  Created by 686udjie on 20/08/2026.
//

import SwiftUI

extension UserDefaults: @unchecked Sendable {}

protocol SettingsOption: CaseIterable, Hashable, Identifiable, RawRepresentable where RawValue == String {
    var displayName: String { get }
}

enum ThemeMode: String, CaseIterable, Identifiable, SettingsOption {
    case system
    case light
    case dark

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .system: return "System"
        case .light: return "Light"
        case .dark: return "Dark"
        }
    }
}

enum PlayerBackgroundStyle: String, CaseIterable, Identifiable, SettingsOption {
    case dynamic
    case solid

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .dynamic: return "Album Art"
        case .solid: return "Solid"
        }
    }
}

enum LyricsAlignment: String, CaseIterable, Identifiable, SettingsOption {
    case left
    case center
    case right

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .left: return "Left"
        case .center: return "Center"
        case .right: return "Right"
        }
    }

    var iconName: String {
        switch self {
        case .left: return "text.alignleft"
        case .center: return "text.aligncenter"
        case .right: return "text.alignright"
        }
    }

    var textAlignment: Alignment {
        switch self {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }

    var multilineTextAlignment: TextAlignment {
        switch self {
        case .left: return .leading
        case .center: return .center
        case .right: return .trailing
        }
    }
}

extension AudioQuality: SettingsOption {
    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .high: return "High"
        case .medium: return "Medium"
        case .low: return "Low"
        }
    }
}

extension DownloadQuality: SettingsOption {
    public var displayName: String {
        switch self {
        case .auto: return "Auto"
        case .lossless: return "Lossless (FLAC)"
        case .high: return "High (128–192 kbps)"
        case .standard: return "Standard (64–96 kbps)"
        }
    }
}

struct AccentPreset: Identifiable, Hashable {
    let name: String
    let color: Color

    var id: String { name }

    /// The pre-baked alternate app icon matching this accent, or nil when
    /// the accent equals the default.
    var alternateIconName: String? {
        nil
    }

    static let all: [AccentPreset] = [
        // Apple Music's signature pink-red, used as the default accent.
        AccentPreset(name: "Apple Music", color: Color(red: 0.98, green: 0.18, blue: 0.28)),
        AccentPreset(name: "Red", color: Color(red: 0.91, green: 0.22, blue: 0.22)),
        AccentPreset(name: "Blue", color: Color(red: 0, green: 0.48, blue: 1)),
        AccentPreset(name: "Orange", color: Color(red: 0.95, green: 0.45, blue: 0.13)),
        AccentPreset(name: "Amber", color: Color(red: 0.98, green: 0.70, blue: 0.15)),
        AccentPreset(name: "Green", color: Color(red: 0.18, green: 0.72, blue: 0.32)),
        AccentPreset(name: "Teal", color: Color(red: 0.12, green: 0.65, blue: 0.60)),
        AccentPreset(name: "Cyan", color: Color(red: 0.15, green: 0.70, blue: 0.90)),
        AccentPreset(name: "Purple", color: Color(red: 0.60, green: 0.35, blue: 0.90)),
        AccentPreset(name: "Pink", color: Color(red: 0.94, green: 0.35, blue: 0.66)),
        AccentPreset(name: "Indigo", color: Color(red: 0.33, green: 0.40, blue: 0.95)),
        AccentPreset(name: "Lime", color: Color(red: 0.55, green: 0.75, blue: 0.20)),
        AccentPreset(name: "Brown", color: Color(red: 0.62, green: 0.43, blue: 0.30))
    ]
}

/// How the player's floating chips render (iOS 26/27 Liquid Glass).
enum GlassStyle: String, CaseIterable, Identifiable, SettingsOption {
    case clear
    case regular
    case opaque

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .clear: return "Clear"
        case .regular: return "Regular"
        case .opaque: return "Opaque"
        }
    }
}

@Observable
final class SettingsStore: @unchecked Sendable {
    static let shared = SettingsStore()

    // MARK: - Appearance

    var themeMode: ThemeMode {
        didSet { Self.defaults.set(themeMode.rawValue, forKey: Keys.themeMode) }
    }

    var accentColor: Color = AccentPreset.all[0].color

    var accentName: String {
        didSet {
            Self.defaults.set(accentName, forKey: Keys.accentName)
            accentColor = AccentPreset.all.first { $0.name == accentName }?.color ?? AccentPreset.all[0].color
        }
    }

    var playerBackgroundStyle: PlayerBackgroundStyle {
        didSet { Self.defaults.set(playerBackgroundStyle.rawValue, forKey: Keys.playerBackgroundStyle) }
    }

    var preferredColorScheme: ColorScheme? {
        switch themeMode {
        case .system: return nil
        case .light: return .light
        case .dark: return .dark
        }
    }

    var defaultTab: Int {
        didSet { Self.defaults.set(defaultTab, forKey: Keys.defaultTab) }
    }

    // MARK: - Tab bar customization

    /// Shows the Radio tab (Radio Browser).
    var showRadioTab: Bool {
        didSet { Self.defaults.set(showRadioTab, forKey: Keys.showRadioTab) }
    }

    /// Shows the Explore tab (YouTube moods/genres/charts).
    var showExploreTab: Bool {
        didSet { Self.defaults.set(showExploreTab, forKey: Keys.showExploreTab) }
    }

    // MARK: - AI recommendations ("For You")

    /// AI provider raw value (off / gemini / deepSeek / openRouter).
    var aiProvider: String {
        didSet { Self.defaults.set(aiProvider, forKey: Keys.aiProvider) }
    }

    var aiKey: String {
        didSet { KeychainSecret.set(aiKey, for: Keys.aiKey) }
    }

    var aiModel: String {
        didSet { Self.defaults.set(aiModel, forKey: Keys.aiModel) }
    }

    // MARK: - Podcasts

    /// Podcast Index API key (https://api.podcastindex.org). Optional; empty
    /// disables Podcast Index and the app falls back to iTunes podcast search.
    var podcastIndexKey: String {
        didSet { Self.defaults.set(podcastIndexKey, forKey: Keys.podcastIndexKey) }
    }

    var podcastIndexSecret: String {
        didSet { KeychainSecret.set(podcastIndexSecret, for: Keys.podcastIndexSecret) }
    }

    /// Source preference for a track: Auto / High / Lossless. Upgrades are
    /// prefetched at track boundaries and never block playback.
    var musicQualityMode: MusicQualityMode {
        didSet { Self.defaults.set(musicQualityMode.rawValue, forKey: Keys.musicQualityMode) }
    }

    /// Mirrors whether any music add-on is enabled. FLAC/CD/Atmos need one as
    /// their search engine, so they are hidden and ignored without it.
    var hasMusicAddons: Bool = false

    /// Resolve and prefer 24-bit copies. Off by default: hi-res needs an
    /// external DAC and is several times larger than CD.
    var preferHiRes: Bool {
        didSet { Self.defaults.set(preferHiRes, forKey: Keys.preferHiRes) }
    }

    /// Apple Music-style Atmos choice. `preferAtmos` below turns it into the
    /// boolean the resolver expects, checking the current output for Automatic.
    var atmosMode: AtmosMode {
        didSet { Self.defaults.set(atmosMode.rawValue, forKey: Keys.atmosMode) }
    }

    /// Take the Dolby Atmos copy (E-AC3 5.1, downmixed to stereo by iOS) when an
    /// addon offers one and the current setting allows it.
    var preferAtmos: Bool {
        switch atmosMode {
        case .off: return false
        case .alwaysOn: return true
        case .automatic: return SpatialAudioRoute.shared.isSpatialCapable
        }
    }

    /// Cellular tier (Apple Music-style). Lossless tiers only survive while
    /// Lossless Audio is on.
    var cellularStreaming: StreamingTier {
        didSet { Self.defaults.set(cellularStreaming.rawValue, forKey: Keys.cellularStreaming) }
    }

    /// 5G & Wi-Fi tier, derived from the existing Auto/High/Lossless mode so
    /// playback keeps one source of truth.
    var wifiStreamingTier: StreamingTier {
        get {
            if musicQualityMode == .high || musicQualityMode == .off { return .highQuality }
            return preferHiRes ? .hiRes : .lossless
        }
        set {
            switch newValue {
            case .highEfficiency, .highQuality:
                musicQualityMode = .high
                preferHiRes = false
            case .lossless:
                musicQualityMode = .auto
                preferHiRes = false
            case .hiRes:
                musicQualityMode = .lossless
                preferHiRes = true
            }
        }
    }

    /// Download tier. Reuses Lossless When Available plus a separate Hi-Res
    /// flag so downloads stay independent from streaming.
    var downloadTier: DownloadTier {
        get {
            guard losslessDownloads else { return .highQuality }
            return downloadPreferHiRes ? .hiRes : .lossless
        }
        set {
            switch newValue {
            case .highQuality:
                losslessDownloads = false
                downloadQuality = .high
                downloadPreferHiRes = false
            case .lossless:
                losslessDownloads = true
                // YouTube cannot serve FLAC; keep its fallback at AAC 256.
                downloadQuality = .high
                downloadPreferHiRes = false
            case .hiRes:
                losslessDownloads = true
                downloadQuality = .high
                downloadPreferHiRes = true
            }
        }
    }

    /// Master "Lossless Audio" switch. Turning it off collapses streaming to
    /// lossy; turning it on only reveals the lossless tiers (the chosen tier
    /// may still be High Quality, like Apple Music).
    var losslessEnabled: Bool {
        didSet {
            Self.defaults.set(losslessEnabled, forKey: Keys.losslessEnabled)
            guard !losslessEnabled else { return }
            if wifiStreamingTier.requiresLossless { wifiStreamingTier = .highQuality }
            if cellularStreaming.requiresLossless { cellularStreaming = .highQuality }
        }
    }

    /// Tier in effect for this playback; cellular overrides 5G & Wi-Fi.
    var activeStreamingTier: StreamingTier {
        NetworkStatus.shared.isCellular ? cellularStreaming : wifiStreamingTier
    }

    var activeStreamingMode: MusicQualityMode {
        switch activeStreamingTier {
        case .highEfficiency, .highQuality: return .high
        case .lossless: return .auto
        case .hiRes: return .lossless
        }
    }

    var activeStreamingPreferHiRes: Bool {
        activeStreamingTier == .hiRes
    }

    /// Lossy quality for streaming requests. Downloads keep using
    /// `downloadQuality` directly.
    var effectiveAudioQuality: AudioQuality {
        switch activeStreamingTier {
        case .highEfficiency: return .medium
        case .highQuality: return .high
        case .lossless, .hiRes: return .auto
        }
    }

    /// When on, the app may switch to a better source *during* playback. The
    /// user hears a very short fade while the stream reloads.
    var upgradeDuringPlayback: Bool {
        didSet { Self.defaults.set(upgradeDuringPlayback, forKey: Keys.upgradeDuringPlayback) }
    }

    /// Experimental, audio-only ApoloEngine. Changes apply on the next track.
    /// Default OFF: the stable mpv playback path remains unchanged.
    var apoloBetaEnabled: Bool {
        didSet { Self.defaults.set(apoloBetaEnabled, forKey: Keys.apoloBetaEnabled) }
    }

    /// Independent Apolo route for podcast episodes. On upgrade, preserve
    /// the old beta behavior (podcasts followed the music toggle); users can
    /// then enable or disable each category without affecting the other.
    var apoloPodcastsBetaEnabled: Bool {
        didSet { Self.defaults.set(apoloPodcastsBetaEnabled, forKey: Keys.apoloPodcastsBetaEnabled) }
    }

    /// Opt-in Apolo live radio, independent of the music beta. Default OFF;
    /// enabling/disabling it applies to the next station selection.
    var apoloRadioBetaEnabled: Bool {
        didSet { Self.defaults.set(apoloRadioBetaEnabled, forKey: Keys.apoloRadioBetaEnabled) }
    }

    // MARK: - Liquid Glass

    /// Translucency of the player's floating glass chips (iOS 27 style control).
    var glassStyle: GlassStyle {
        didSet { Self.defaults.set(glassStyle.rawValue, forKey: Keys.glassStyle) }
    }

    // MARK: - Lyrics appearance

    var lyricsFontSize: Double {
        didSet { Self.defaults.set(lyricsFontSize, forKey: Keys.lyricsFontSize) }
    }

    var lyricsAlignment: LyricsAlignment {
        didSet { Self.defaults.set(lyricsAlignment.rawValue, forKey: Keys.lyricsAlignment) }
    }

    /// Shifts lyric timing by this many seconds (positive = later, negative = earlier).
    var lyricsOffsetSeconds: Double {
        didSet { Self.defaults.set(lyricsOffsetSeconds, forKey: Keys.lyricsOffsetSeconds) }
    }

    /// Shows a progress ring during long instrumental gaps in synced lyrics.
    var showIntervalIndicator: Bool {
        didSet { Self.defaults.set(showIntervalIndicator, forKey: Keys.showIntervalIndicator) }
    }

    /// Displays romanized lyrics for Japanese/Korean/Cyrillic lines when available.
    var romanizeCurrentTrack: Bool {
        didSet { Self.defaults.set(romanizeCurrentTrack, forKey: Keys.romanizeCurrentTrack) }
    }

    /// Master switch: when off, lyrics are not fetched or shown anywhere.
    var lyricsEnabled: Bool {
        didSet { Self.defaults.set(lyricsEnabled, forKey: Keys.lyricsEnabled) }
    }

    // MARK: - Playback

    var equalizerEnabled: Bool {
        didSet { Self.defaults.set(equalizerEnabled, forKey: Keys.equalizerEnabled) }
    }

    /// The id of the selected preset, or "custom" when the user edited bands manually.
    var equalizerPresetID: String {
        didSet { Self.defaults.set(equalizerPresetID, forKey: Keys.equalizerPresetID) }
    }

    /// Current band gains in dB, one per `equalizerFrequencies`.
    var equalizerGains: [Double] {
        didSet { Self.defaults.set(equalizerGains, forKey: Keys.equalizerGains) }
    }

    var audioQuality: AudioQuality {
        didSet { Self.defaults.set(audioQuality.rawValue, forKey: Keys.audioQuality) }
    }

    var audioNormalization: Bool {
        didSet { Self.defaults.set(audioNormalization, forKey: Keys.audioNormalization) }
    }

    var gaplessPlayback: Bool {
        didSet { Self.defaults.set(gaplessPlayback, forKey: Keys.gaplessPlayback) }
    }

    var autoplaySimilar: Bool {
        didSet { Self.defaults.set(autoplaySimilar, forKey: Keys.autoplaySimilar) }
    }

    /// Song radios use YouTube Music's song radio as a co-listening signal
    /// (names only; nothing plays from YouTube).
    var radioYouTubeSignal: Bool {
        didSet { Self.defaults.set(radioYouTubeSignal, forKey: Keys.radioYouTubeSignal) }
    }

    /// Song radios listen to a 30 s preview of the seed with an on-device
    /// model to tell its style (salsa vs reggaeton). Opt-in: the model is a
    /// separate, non-commercial download.
    var radioAudioStyle: Bool {
        didSet { Self.defaults.set(radioAudioStyle, forKey: Keys.radioAudioStyle) }
    }

    /// Hidden technical screens (radio and brain diagnostics). Toggled by
    /// tapping the version in About seven times.
    var developerMode: Bool {
        didSet { Self.defaults.set(developerMode, forKey: Keys.developerMode) }
    }

    var persistQueue: Bool {
        didSet { Self.defaults.set(persistQueue, forKey: Keys.persistQueue) }
    }

    var playerVolume: Double {
        didSet { Self.defaults.set(playerVolume, forKey: Keys.playerVolume) }
    }

    var artworkSwipeNavigation: Bool {
        didSet { Self.defaults.set(artworkSwipeNavigation, forKey: Keys.artworkSwipeNavigation) }
    }

    // MARK: - Content

    var hideExplicit: Bool {
        didSet { Self.defaults.set(hideExplicit, forKey: Keys.hideExplicit) }
    }

    var showQuickPicks: Bool {
        didSet { Self.defaults.set(showQuickPicks, forKey: Keys.showQuickPicks) }
    }

    var topListsLength: Int {
        didSet { Self.defaults.set(topListsLength, forKey: Keys.topListsLength) }
    }

    var contentCountry: String {
        didSet {
            Self.defaults.set(contentCountry, forKey: Keys.contentCountry)
            Task { await InnerTubeClient.apolloShared.syncApolloLocale() }
        }
    }

    // MARK: - Lyrics providers

    var disabledLyricsProviders: Set<String> {
        didSet { Self.defaults.set(disabledLyricsProviders.sorted(), forKey: Keys.disabledLyricsProviders) }
    }

    // MARK: - Privacy

    var trackSearchHistory: Bool {
        didSet { Self.defaults.set(trackSearchHistory, forKey: Keys.trackSearchHistory) }
    }

    var trackPlayHistory: Bool {
        didSet { Self.defaults.set(trackPlayHistory, forKey: Keys.trackPlayHistory) }
    }

    // MARK: - Downloads & storage

    var downloadQuality: DownloadQuality {
        didSet { Self.defaults.set(downloadQuality.rawValue, forKey: Keys.downloadQuality) }
    }

    /// Try the installed add-ons before the YouTube stream so downloads can be FLAC.
    var losslessDownloads: Bool {
        didSet { Self.defaults.set(losslessDownloads, forKey: Keys.losslessDownloads) }
    }

    /// Separate Hi-Res opt-in for downloads (streaming has its own tier).
    var downloadPreferHiRes: Bool {
        didSet { Self.defaults.set(downloadPreferHiRes, forKey: Keys.downloadPreferHiRes) }
    }

    var wifiOnlyDownloads: Bool {
        didSet { Self.defaults.set(wifiOnlyDownloads, forKey: Keys.wifiOnlyDownloads) }
    }

    var autoDownloadOnLike: Bool {
        didSet { Self.defaults.set(autoDownloadOnLike, forKey: Keys.autoDownloadOnLike) }
    }

    var autoDownloadNewEpisodes: Bool {
        didSet { Self.defaults.set(autoDownloadNewEpisodes, forKey: Keys.autoDownloadNewEpisodes) }
    }

    // MARK: - Sync

    var syncArtists: Bool {
        didSet { Self.defaults.set(syncArtists, forKey: Keys.syncArtists) }
    }

    var syncPlaylists: Bool {
        didSet { Self.defaults.set(syncPlaylists, forKey: Keys.syncPlaylists) }
    }

    var syncAlbums: Bool {
        didSet { Self.defaults.set(syncAlbums, forKey: Keys.syncAlbums) }
    }

    var syncPodcasts: Bool {
        didSet { Self.defaults.set(syncPodcasts, forKey: Keys.syncPodcasts) }
    }

    var syncSongs: Bool {
        didSet { Self.defaults.set(syncSongs, forKey: Keys.syncSongs) }
    }

    // MARK: - Keys

    private enum Keys {
        static let themeMode = "settings.themeMode"
        static let accentName = "settings.accentName"
        static let playerBackgroundStyle = "settings.playerBackgroundStyle"
        static let defaultTab = "settings.defaultTab"
        static let defaultTabMigrated = "settings.defaultTabMigrated"
        static let showRadioTab = "settings.showRadioTab"
        static let showExploreTab = "settings.showExploreTab"
        static let glassStyle = "settings.glassStyle"
        static let podcastIndexKey = "settings.podcastIndexKey"
        static let musicQualityMode = "settings.musicQualityMode"
        static let apoloBetaEnabled = "settings.apoloBetaEnabled"
        static let apoloPodcastsBetaEnabled = "settings.apoloPodcastsBetaEnabled"
        static let apoloRadioBetaEnabled = "settings.apoloRadioBetaEnabled"
        static let preferAtmos = "settings.preferAtmos"
        static let atmosMode = "settings.atmosMode"
        static let cellularStreaming = "settings.cellularStreaming"
        static let losslessEnabled = "settings.losslessEnabled"
        static let preferHiRes = "settings.preferHiRes"
        static let legacyPreferLossless = "settings.preferLossless"
        static let upgradeDuringPlayback = "settings.upgradeDuringPlayback"
        static let aiProvider = "settings.aiProvider"
        static let aiKey = "settings.aiKey"
        static let aiModel = "settings.aiModel"
        static let podcastIndexSecret = "settings.podcastIndexSecret"
        static let lyricsFontSize = "settings.lyricsFontSize"
        static let lyricsAlignment = "settings.lyricsAlignment"
        static let lyricsOffsetSeconds = "settings.lyricsOffsetSeconds"
        static let showIntervalIndicator = "settings.showIntervalIndicator"
        static let romanizeCurrentTrack = "settings.romanizeCurrentTrack"
        static let lyricsEnabled = "settings.lyricsEnabled"
        static let equalizerEnabled = "settings.equalizerEnabled"
        static let equalizerPresetID = "settings.equalizerPresetID"
        static let equalizerGains = "settings.equalizerGains"
        static let audioQuality = "settings.audioQuality"
        static let audioNormalization = "settings.audioNormalization"
        static let gaplessPlayback = "settings.gaplessPlayback"
        static let autoplaySimilar = "settings.autoplaySimilar"
        static let radioYouTubeSignal = "settings.radioYouTubeSignal"
        static let radioAudioStyle = "settings.radioAudioStyle"
        static let developerMode = "settings.developerMode"
        static let persistQueue = "settings.persistQueue"
        static let playerVolume = "settings.playerVolume"
        static let artworkSwipeNavigation = "settings.artworkSwipeNavigation"
        static let hideExplicit = "settings.hideExplicit"
        static let showQuickPicks = "settings.showQuickPicks"
        static let topListsLength = "settings.topListsLength"
        static let contentCountry = "settings.contentCountry"
        static let disabledLyricsProviders = "settings.disabledLyricsProviders"
        static let trackSearchHistory = "settings.trackSearchHistory"
        static let trackPlayHistory = "settings.trackPlayHistory"
        static let downloadQuality = "settings.downloadQuality"
        static let losslessDownloads = "settings.losslessDownloads"
        static let downloadPreferHiRes = "settings.downloadPreferHiRes"
        static let wifiOnlyDownloads = "settings.wifiOnlyDownloads"
        static let autoDownloadOnLike = "settings.autoDownloadOnLike"
        static let autoDownloadNewEpisodes = "settings.autoDownloadNewEpisodes"
        static let syncArtists = "settings.syncArtists"
        static let syncPlaylists = "settings.syncPlaylists"
        static let syncAlbums = "settings.syncAlbums"
        static let syncPodcasts = "settings.syncPodcasts"
        static let syncSongs = "settings.syncSongs"
    }

    private static let defaults: UserDefaults = .standard

    private static func resetSettingsKeepingAddons(in defaults: UserDefaults = .standard) {
        for key in defaults.dictionaryRepresentation().keys where key.hasPrefix("settings.") {
            defaults.removeObject(forKey: key)
        }
        KeychainSecret.set("", for: Keys.aiKey)
        KeychainSecret.set("", for: Keys.podcastIndexSecret)
        defaults.synchronize()
        Log.player.info("SETTINGS_RESET_KEEPING_ADDONS addonsPresent=\(defaults.data(forKey: "apollo.musicAddons.declarative.v1") != nil)")
    }

    private static func load<T>(_ key: String, default defaultValue: T) -> T {
        defaults.object(forKey: key) as? T ?? defaultValue
    }

    /// API secrets are Keychain-backed. Migrate a value left by older builds
    /// in UserDefaults and delete the plaintext copy.
    private static func loadSecret(_ key: String) -> String {
        if let stored = KeychainSecret.string(for: key) { return stored }
        let legacy = Self.defaults.string(forKey: key) ?? ""
        if !legacy.isEmpty {
            KeychainSecret.set(legacy, for: key)
            Self.defaults.removeObject(forKey: key)
        }
        return legacy
    }

    private static func loadString(_ key: String, default defaultValue: String) -> String {
        defaults.string(forKey: key) ?? defaultValue
    }

    private static func loadEnum<E: RawRepresentable>(_ key: String, default defaultValue: E) -> E where E.RawValue == String {
        E(rawValue: defaults.string(forKey: key) ?? "") ?? defaultValue
    }

    private init() {
        let d = Self.defaults
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--reset-settings") {
            Self.resetSettingsKeepingAddons(in: d)
        }
        #endif
        themeMode = Self.loadEnum(Keys.themeMode, default: .system)
        accentColor = AccentPreset.all
            .first { $0.name == (d.string(forKey: Keys.accentName) ?? AccentPreset.all[0].name) }?
            .color ?? AccentPreset.all[0].color
        accentName = d.string(forKey: Keys.accentName) ?? AccentPreset.all[0].name
        playerBackgroundStyle = Self.loadEnum(Keys.playerBackgroundStyle, default: .dynamic)
        // One-time migration: when Explore took index 2 (was Search), stored 2 → 3.
        if !Self.defaults.bool(forKey: Keys.defaultTabMigrated) {
            let storedTab = Self.load(Keys.defaultTab, default: 0)
            if storedTab == 2 {
                Self.defaults.set(3, forKey: Keys.defaultTab)
            }
            Self.defaults.set(true, forKey: Keys.defaultTabMigrated)
        }
        defaultTab = Self.load(Keys.defaultTab, default: 0)
        showRadioTab = Self.load(Keys.showRadioTab, default: true)
        showExploreTab = Self.load(Keys.showExploreTab, default: false)
        glassStyle = Self.loadEnum(Keys.glassStyle, default: .regular)
        podcastIndexKey = Self.loadString(Keys.podcastIndexKey, default: "")
        musicQualityMode = Self.loadEnum(Keys.musicQualityMode, default: .high)
        apoloBetaEnabled = Self.load(Keys.apoloBetaEnabled, default: false)
        apoloPodcastsBetaEnabled = Self.load(
            Keys.apoloPodcastsBetaEnabled,
            default: Self.load(Keys.apoloBetaEnabled, default: false)
        )
        apoloRadioBetaEnabled = Self.load(Keys.apoloRadioBetaEnabled, default: false)
        // Migrate the old On/Off Atmos flag: an explicit choice is preserved;
        // fresh installs start on Apple-style Automatic (capable output only).
        if let stored = d.string(forKey: Keys.atmosMode),
           let mode = AtmosMode(rawValue: stored) {
            atmosMode = mode
        } else if d.object(forKey: Keys.preferAtmos) != nil {
            atmosMode = d.bool(forKey: Keys.preferAtmos) ? .alwaysOn : .off
        } else {
            atmosMode = .automatic
        }
        cellularStreaming = Self.loadEnum(Keys.cellularStreaming, default: .highEfficiency)
        // Hi-Res is a SEPARATE opt-in from the old Lossless preference.
        // Never turn on 24-bit/hi-rate files merely because a previous build
        // saved "preferLossless". Preserve an explicit modern choice.
        preferHiRes = Self.load(Keys.preferHiRes, default: false)
        if d.object(forKey: Keys.losslessEnabled) != nil {
            losslessEnabled = d.bool(forKey: Keys.losslessEnabled)
        } else {
            // Read the raw value: referencing self.musicQualityMode here is not
            // allowed until every stored property has been initialized.
            let storedMode = d.string(forKey: Keys.musicQualityMode)
            losslessEnabled = storedMode == MusicQualityMode.auto.rawValue
                || storedMode == MusicQualityMode.cd.rawValue
                || storedMode == MusicQualityMode.lossless.rawValue
        }
        upgradeDuringPlayback = Self.load(Keys.upgradeDuringPlayback, default: true)
        aiProvider = Self.loadString(Keys.aiProvider, default: AIProvider.off.rawValue)
        aiKey = Self.loadSecret(Keys.aiKey)
        aiModel = Self.loadString(Keys.aiModel, default: "")
        podcastIndexSecret = Self.loadSecret(Keys.podcastIndexSecret)
        lyricsFontSize = Self.load(Keys.lyricsFontSize, default: 28)
        lyricsAlignment = Self.loadEnum(Keys.lyricsAlignment, default: .left)
        lyricsOffsetSeconds = Self.load(Keys.lyricsOffsetSeconds, default: 0)
        showIntervalIndicator = Self.load(Keys.showIntervalIndicator, default: true)
        romanizeCurrentTrack = Self.load(Keys.romanizeCurrentTrack, default: true)
        lyricsEnabled = Self.load(Keys.lyricsEnabled, default: true)
        equalizerEnabled = Self.load(Keys.equalizerEnabled, default: false)
        equalizerPresetID = Self.loadString(Keys.equalizerPresetID, default: "flat")
        if let saved = d.array(forKey: Keys.equalizerGains) as? [Double], saved.count == equalizerFrequencies.count {
            equalizerGains = saved
        } else {
            equalizerGains = EqualizerPresets.all.first?.gains ?? Array(repeating: 0, count: equalizerFrequencies.count)
        }
        audioQuality = Self.loadEnum(Keys.audioQuality, default: .auto)
        audioNormalization = Self.load(Keys.audioNormalization, default: false)
        gaplessPlayback = Self.load(Keys.gaplessPlayback, default: true)
        autoplaySimilar = Self.load(Keys.autoplaySimilar, default: true)
        radioYouTubeSignal = Self.load(Keys.radioYouTubeSignal, default: true)
        radioAudioStyle = Self.load(Keys.radioAudioStyle, default: false)
        developerMode = Self.load(Keys.developerMode, default: false)
        persistQueue = Self.load(Keys.persistQueue, default: false)
        playerVolume = Self.load(Keys.playerVolume, default: 1)
        artworkSwipeNavigation = Self.load(Keys.artworkSwipeNavigation, default: true)
        hideExplicit = Self.load(Keys.hideExplicit, default: false)
        showQuickPicks = Self.load(Keys.showQuickPicks, default: true)
        topListsLength = Self.load(Keys.topListsLength, default: 8)
        contentCountry = Self.loadString(Keys.contentCountry, default: "US")
        disabledLyricsProviders = Set(d.stringArray(forKey: Keys.disabledLyricsProviders) ?? [])
        trackSearchHistory = Self.load(Keys.trackSearchHistory, default: true)
        trackPlayHistory = Self.load(Keys.trackPlayHistory, default: true)
        downloadQuality = Self.loadEnum(Keys.downloadQuality, default: .auto)
        losslessDownloads = Self.load(Keys.losslessDownloads, default: true)
        downloadPreferHiRes = Self.load(Keys.downloadPreferHiRes, default: false)
        wifiOnlyDownloads = Self.load(Keys.wifiOnlyDownloads, default: false)
        autoDownloadOnLike = Self.load(Keys.autoDownloadOnLike, default: false)
        autoDownloadNewEpisodes = Self.load(Keys.autoDownloadNewEpisodes, default: false)
        syncArtists = Self.load(Keys.syncArtists, default: true)
        syncPlaylists = Self.load(Keys.syncPlaylists, default: true)
        syncAlbums = Self.load(Keys.syncAlbums, default: true)
        syncPodcasts = Self.load(Keys.syncPodcasts, default: true)
        syncSongs = Self.load(Keys.syncSongs, default: true)
    }
}

// MARK: - Environment Key

private struct SettingsStoreKey: EnvironmentKey {
    static let defaultValue: SettingsStore = .shared
}

extension EnvironmentValues {
    var settingsStore: SettingsStore {
        get { self[SettingsStoreKey.self] }
        set { self[SettingsStoreKey.self] = newValue }
    }
}
