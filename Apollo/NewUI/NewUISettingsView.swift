import SwiftUI

struct NewUISettingsView: View {
    @Environment(SettingsStore.self) private var settings
    @ObservedObject private var downloadManager = DownloadManager.shared
    @State private var storageBytes: Int64 = 0

    private var accent: Color { settings.accentColor }

    var body: some View {
        @Bindable var settings = settings
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 18) {
                appearanceSection(settings: $settings)
                playbackSection(settings: $settings)
                lyricsSection(settings: $settings)
                downloadsSection(settings: $settings)
                contentSection(settings: $settings)
                advancedSection
                Color.clear.frame(height: 24)
            }
            .padding(.horizontal, 16)
            .padding(.top, 8)
        }
        .scrollIndicators(.hidden)
        .background(Mono.black.ignoresSafeArea())
        .navigationTitle("Settings")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Mono.black, for: .navigationBar)
        .task { await refreshStorage() }
        .onChange(of: downloadManager.persistedDownloadCount) { _, _ in
            Task { await refreshStorage() }
        }
    }

    // MARK: - Appearance

    private func appearanceSection(settings: Bindable<SettingsStore>) -> some View {
        NewUISettingsCard(title: "Appearance") {
            NewUISettingRow(icon: "circle.lefthalf.filled", tint: accent, title: "Theme", subtitle: settings.wrappedValue.themeMode.displayName) {
                HStack(spacing: 8) {
                    ForEach(ThemeMode.allCases) { mode in
                        NewUIChip(title: mode.displayName, selected: settings.wrappedValue.themeMode == mode) {
                            settings.wrappedValue.themeMode = mode
                        }
                    }
                }
            }
            NewUISettingsDivider()
            VStack(alignment: .leading, spacing: 10) {
                NewUISettingLabel(icon: "paintpalette.fill", tint: accent, title: "Accent Color", subtitle: settings.wrappedValue.accentName)
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(AccentPreset.all) { preset in
                            Button {
                                settings.wrappedValue.accentName = preset.name
                            } label: {
                                ZStack {
                                    Circle()
                                        .fill(preset.color)
                                        .frame(width: 34, height: 34)
                                    if settings.wrappedValue.accentName == preset.name {
                                        Image(systemName: "checkmark")
                                            .font(.system(size: 13, weight: .bold))
                                            .foregroundStyle(.white)
                                    }
                                }
                            }
                            .buttonStyle(PressStyle(scale: 0.9))
                            .accessibilityLabel(preset.name)
                        }
                    }
                    .padding(.vertical, 2)
                }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 12)
            NewUISettingsDivider()
            NewUISettingRow(icon: "photo", tint: accent, title: "Player Background", subtitle: settings.wrappedValue.playerBackgroundStyle.displayName) {
                HStack(spacing: 8) {
                    ForEach(PlayerBackgroundStyle.allCases) { style in
                        NewUIChip(title: style.displayName, selected: settings.wrappedValue.playerBackgroundStyle == style) {
                            settings.wrappedValue.playerBackgroundStyle = style
                        }
                    }
                }
            }
        }
    }

    // MARK: - Playback

    private func playbackSection(settings: Bindable<SettingsStore>) -> some View {
        NewUISettingsCard(title: "Playback") {
            NewUISettingLink(title: "Audio Quality", subtitle: settings.wrappedValue.wifiStreamingTier.displayName, icon: "waveform", tint: Color(hex: 0x38BDF8)) {
                AudioQualitySettingsView()
            }
            NewUISettingsDivider()
            NewUISettingLink(title: "Dolby Atmos", subtitle: settings.wrappedValue.atmosMode.displayName, icon: "spatial.audio", tint: Color(hex: 0xA78BFA)) {
                AtmosSettingsView()
            }
            NewUISettingsDivider()
            NewUISettingLink(title: "Equalizer", subtitle: settings.wrappedValue.equalizerEnabled ? "On" : "Off", icon: "slider.vertical.3", tint: Color(hex: 0xF59E0B)) {
                EqualizerView()
            }
            NewUISettingsDivider()
            NewUISettingLink(title: "Song Transitions", subtitle: settings.wrappedValue.gaplessPlayback ? "Gapless" : "Off", icon: "arrow.right.arrow.left", tint: Color(hex: 0x34D399)) {
                SongTransitionsSettingsView()
            }
            NewUISettingsDivider()
            Group {
                NewUISettingToggle(title: "Autoplay Similar", subtitle: "Keep playing similar songs when the queue ends", icon: "infinity", tint: accent, isOn: settings.autoplaySimilar, accent: accent)
                NewUISettingsDivider()
                NewUISettingToggle(title: "Persist Queue", subtitle: "Restore queue, shuffle and repeat after relaunch", icon: "clock.arrow.circlepath", tint: accent, isOn: settings.persistQueue, accent: accent)
                NewUISettingsDivider()
                NewUISettingToggle(title: "Swipe Artwork to Skip", subtitle: "Swipe the full player artwork left or right", icon: "hand.draw", tint: accent, isOn: settings.artworkSwipeNavigation, accent: accent)
            }
        }
    }

    // MARK: - Lyrics

    private func lyricsSection(settings: Bindable<SettingsStore>) -> some View {
        NewUISettingsCard(title: "Lyrics") {
            NewUISettingToggle(title: "Lyrics", subtitle: "Fetch and show lyrics in the player", icon: "music.quote", tint: accent, isOn: settings.lyricsEnabled, accent: accent)
            NewUISettingsDivider()
            NewUISettingToggle(title: "Romanize Current Track", subtitle: "Show a romanized reading under lyric lines", icon: "textformat.abc", tint: accent, isOn: settings.romanizeCurrentTrack, accent: accent)
            NewUISettingsDivider()
            NewUISettingRow(icon: "textformat.size", tint: accent, title: "Lyrics Font Size", subtitle: "\(Int(settings.wrappedValue.lyricsFontSize)) pt") {
                HStack(spacing: 8) {
                    NewUIIconButton(icon: "minus", size: 13, frame: 34) {
                        settings.wrappedValue.lyricsFontSize = max(12, settings.wrappedValue.lyricsFontSize - 1)
                    }
                    NewUIIconButton(icon: "plus", size: 13, frame: 34) {
                        settings.wrappedValue.lyricsFontSize = min(28, settings.wrappedValue.lyricsFontSize + 1)
                    }
                }
            }
            NewUISettingsDivider()
            NewUISettingRow(icon: "text.alignleft", tint: accent, title: "Lyrics Alignment", subtitle: settings.wrappedValue.lyricsAlignment.displayName) {
                HStack(spacing: 8) {
                    ForEach(LyricsAlignment.allCases) { alignment in
                        Button {
                            settings.wrappedValue.lyricsAlignment = alignment
                        } label: {
                            Image(systemName: alignment.iconName)
                                .font(.system(size: 14, weight: .semibold))
                                .foregroundStyle(settings.wrappedValue.lyricsAlignment == alignment ? Mono.black : Mono.text)
                                .frame(width: 34, height: 32)
                                .background(settings.wrappedValue.lyricsAlignment == alignment ? Mono.text : Mono.elevated, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                        .buttonStyle(PressStyle(scale: 0.92))
                        .accessibilityLabel(alignment.displayName)
                    }
                }
            }
            NewUISettingsDivider()
            NewUISettingLink(title: "Provider Order", subtitle: "Choose lyric sources", icon: "list.number", tint: Color(hex: 0xFB7185)) {
                LyricsProviderOrderView()
            }
        }
    }

    // MARK: - Downloads

    private func downloadsSection(settings: Bindable<SettingsStore>) -> some View {
        NewUISettingsCard(title: "Downloads") {
            NewUISettingRow(icon: "internaldrive.fill", tint: Color(hex: 0x38BDF8), title: "On this device", subtitle: storageSummary) {
                EmptyView()
            }
            NewUISettingsDivider()
            NewUISettingLink(title: "Download Quality", subtitle: settings.wrappedValue.downloadTier.displayName, icon: "waveform", tint: Color(hex: 0x38BDF8)) {
                DownloadTierPickerView(selection: settings.downloadTier)
            }
            NewUISettingsDivider()
            NewUISettingToggle(title: "Wi-Fi Only", subtitle: "Block downloads on cellular data", icon: "wifi", tint: accent, isOn: settings.wifiOnlyDownloads, accent: accent)
            NewUISettingsDivider()
            NewUISettingToggle(title: "Auto-Download on Like", subtitle: "Save liked songs for offline playback", icon: "heart.fill", tint: accent, isOn: settings.autoDownloadOnLike, accent: accent)
            NewUISettingsDivider()
            NewUISettingToggle(title: "Auto-Download New Episodes", subtitle: "Keep subscribed podcasts up to date", icon: "antenna.radiowaves.left.and.right", tint: accent, isOn: settings.autoDownloadNewEpisodes, accent: accent)
        }
    }

    // MARK: - Content & library

    private func contentSection(settings: Bindable<SettingsStore>) -> some View {
        NewUISettingsCard(title: "Library & Content") {
            NewUISettingToggle(title: "Hide Explicit Content", subtitle: "Skip explicit songs when browsing", icon: "eye.slash", tint: accent, isOn: settings.hideExplicit, accent: accent)
            NewUISettingsDivider()
            NewUISettingToggle(title: "Track Search History", subtitle: "Remember recent searches", icon: "magnifyingglass", tint: accent, isOn: settings.trackSearchHistory, accent: accent)
            NewUISettingsDivider()
            NewUISettingToggle(title: "Track Play History", subtitle: "Keep a list of recently played songs", icon: "clock.fill", tint: accent, isOn: settings.trackPlayHistory, accent: accent)
            NewUISettingsDivider()
            Group {
                NewUISettingLink(title: "Music Add-ons", subtitle: "Installed sources", icon: "puzzlepiece.extension.fill", tint: Color(hex: 0xA78BFA)) {
                    MusicAddonsSettingsView()
                }
                NewUISettingsDivider()
                NewUISettingLink(title: "Integrations", subtitle: "Accounts, AI and services", icon: "link", tint: Color(hex: 0x34D399)) {
                    IntegrationsSettingsView()
                }
                NewUISettingsDivider()
                NewUISettingLink(title: "Content", subtitle: "Country, podcasts and more", icon: "globe", tint: Color(hex: 0xF59E0B)) {
                    ContentSettingsView()
                }
            }
        }
    }

    // MARK: - Advanced

    private var advancedSection: some View {
        NewUISettingsCard(title: "Advanced") {
            NewUISettingLink(title: "Storage", subtitle: "Cache and local data", icon: "internaldrive", tint: Color(hex: 0x94A3B8)) {
                StorageSettingsView()
            }
            NewUISettingsDivider()
            NewUISettingLink(title: "History", subtitle: "Recently played", icon: "clock.arrow.circlepath", tint: Color(hex: 0x94A3B8)) {
                HistoryScreenView()
            }
            NewUISettingsDivider()
            NewUISettingLink(title: "About", subtitle: "Version and licences", icon: "info.circle.fill", tint: Color(hex: 0x94A3B8)) {
                AboutSettingsView()
            }
        }
    }

    private var storageSummary: String {
        let formatter = ByteCountFormatter()
        formatter.countStyle = .file
        let size = formatter.string(fromByteCount: storageBytes)
        return "\(newUIPlural(downloadManager.persistedDownloadCount, "track")) · \(size)"
    }

    private func refreshStorage() async {
        storageBytes = await downloadManager.totalStorageBytes()
    }
}

// MARK: - Components

private struct NewUISettingsCard<Content: View>: View {
    let title: String
    @ViewBuilder let content: () -> Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(title.uppercased())
                .mono(.labelSmall)
                .foregroundStyle(Mono.faint)
                .padding(.leading, 6)
            VStack(spacing: 0) {
                content()
            }
            .background(Mono.raised, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(Mono.line, lineWidth: 0.5))
        }
    }
}

private struct NewUISettingIcon: View {
    let icon: String
    let tint: Color

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .fill(tint.opacity(0.16))
            Image(systemName: icon)
                .font(.system(size: 14, weight: .semibold))
                .foregroundStyle(tint)
        }
        .frame(width: 32, height: 32)
    }
}

private struct NewUISettingLabel: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String?

    var body: some View {
        HStack(spacing: 12) {
            NewUISettingIcon(icon: icon, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .mono(.titleSmall)
                    .foregroundStyle(Mono.text)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .mono(.bodySmall)
                        .foregroundStyle(Mono.muted)
                }
            }
        }
    }
}

private struct NewUISettingRow<Trailing: View>: View {
    let icon: String
    let tint: Color
    let title: String
    let subtitle: String?
    @ViewBuilder let trailing: () -> Trailing

    var body: some View {
        HStack(spacing: 12) {
            NewUISettingIcon(icon: icon, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .mono(.titleSmall)
                    .foregroundStyle(Mono.text)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .mono(.bodySmall)
                        .foregroundStyle(Mono.muted)
                }
            }
            Spacer(minLength: 8)
            trailing()
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .frame(minHeight: 56)
    }
}

private struct NewUISettingToggle: View {
    let title: String
    var subtitle: String? = nil
    let icon: String
    let tint: Color
    @Binding var isOn: Bool
    let accent: Color

    var body: some View {
        HStack(spacing: 12) {
            NewUISettingIcon(icon: icon, tint: tint)
            VStack(alignment: .leading, spacing: 2) {
                Text(title)
                    .mono(.titleSmall)
                    .foregroundStyle(Mono.text)
                if let subtitle, !subtitle.isEmpty {
                    Text(subtitle)
                        .mono(.bodySmall)
                        .foregroundStyle(Mono.muted)
                }
            }
            Spacer(minLength: 8)
            Toggle("", isOn: $isOn)
                .labelsHidden()
                .tint(accent)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
        .frame(minHeight: 56)
    }
}

private struct NewUISettingLink<Destination: View>: View {
    let title: String
    var subtitle: String? = nil
    let icon: String
    let tint: Color
    @ViewBuilder let destination: () -> Destination

    var body: some View {
        NavigationLink(destination: destination) {
            HStack(spacing: 12) {
                NewUISettingIcon(icon: icon, tint: tint)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title)
                        .mono(.titleSmall)
                        .foregroundStyle(Mono.text)
                    if let subtitle, !subtitle.isEmpty {
                        Text(subtitle)
                            .mono(.bodySmall)
                            .foregroundStyle(Mono.muted)
                    }
                }
                Spacer(minLength: 8)
                Image(systemName: "chevron.right")
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(Mono.faint)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .frame(minHeight: 56)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.99))
    }
}

private struct NewUISettingsDivider: View {
    var body: some View {
        Rectangle()
            .fill(Mono.line)
            .frame(height: 0.5)
            .padding(.leading, 58)
    }
}
