//
//  PlayerSettingsView.swift
//  Apollo
//
//  Created by 686udjie on 20/08/2026.
//

import SwiftUI

struct PlayerSettingsView: View {
    @Environment(\.settingsStore) private var settings

    private var audioQualitySummary: String {
        settings.wifiStreamingTier.displayName
    }

    var body: some View {
        @Bindable var settings = settings

        List {
            Section {
                LabeledContent("Playback engine", value: "ApoloEngine")
            } header: {
                Text("Experimental Playback")
            } footer: {
                Text("Music, podcasts and live radio use ApoloEngine. Alternate engine playback and music video mode are unavailable in this experimental branch.")
            }

            Section {
                SettingsNavigationRow(
                    "Dolby Atmos",
                    icon: "spatial.audio",
                    detail: settings.atmosMode.displayName
                ) {
                    AtmosSettingsView()
                }
                SettingsNavigationRow(
                    "Audio Quality",
                    icon: "waveform",
                    detail: audioQualitySummary
                ) {
                    AudioQualitySettingsView()
                }
                SettingsNavigationRow("Equalizer", icon: "slider.vertical.3") {
                    EqualizerView()
                }
                SettingsToggleRow(
                    "Sound Check",
                    icon: "checkmark.circle",
                    isOn: $settings.audioNormalization
                )
                SettingsNavigationRow(
                    "Song Transitions",
                    icon: "arrow.right.arrow.left",
                    detail: settings.gaplessPlayback ? "Gapless" : "Off"
                ) {
                    SongTransitionsSettingsView()
                }
            } header: {
                Text("Audio")
            } footer: {
                Text("Dolby Atmos and Lossless Audio need a music add-on. Automatic Atmos uses it only with capable outputs.")
            }

            Section {
                SettingsToggleRow("Autoplay Similar", icon: "infinity", isOn: $settings.autoplaySimilar)
                SettingsToggleRow("Persist Queue", icon: "clock.arrow.circlepath", isOn: $settings.persistQueue)
            } header: {
                Text("Queue")
            } footer: {
                Text("Persist Queue restores your queue, shuffle, and repeat state when the app relaunches.")
            }

            Section {
                SettingsToggleRow(
                    "YouTube Music co-listening",
                    icon: "dot.radiowaves.left.and.right",
                    isOn: $settings.radioYouTubeSignal
                )
                if settings.developerMode {
                    NavigationLink {
                        RadioDiagnosticsView()
                    } label: {
                        Label("Radio diagnostics", systemImage: "waveform.path.ecg")
                    }
                    NavigationLink {
                        BrainDiagnosticsView()
                    } label: {
                        Label("Brain diagnostics", systemImage: "brain")
                    }
                }
                Button("Forget radio memory", role: .destructive) {
                    Task {
                        await RadioMemoryStore.shared.reset()
                        await BrainSignalLog.shared.reset()
                        await BrainModelStore.shared.reset()
                        await BrainFatigueStore.shared.reset()
                    }
                }
            } header: {
                Text("Radio")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Song radios learn which songs people play together on YouTube Music. Only song names are used; nothing plays from YouTube.")
                    Text("Radios also remember your likes and skips on this device, fading over a month.")
                }
            }

            Section {
                SettingsToggleRow("Swipe Artwork to Skip", icon: "hand.draw", isOn: $settings.artworkSwipeNavigation)
            } header: {
                Text("Gestures")
            } footer: {
                Text("Swipe left or right on the artwork in the full player to play the next or previous song.")
            }
        }
        .navigationTitle("Player")
        .navigationBarTitleDisplayMode(.inline)
        .miniPlayerTracksScroll()
    }
}
