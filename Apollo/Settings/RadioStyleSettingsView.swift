import SwiftUI

/// "Song style from audio": the opt-in audio model for song radios, its
/// download and its licence.
struct RadioStyleSettingsView: View {
    @Environment(\.settingsStore) private var settings
    @State private var status = RadioStyleModelStatus.shared

    private static let licenseURL = URL(string: "https://creativecommons.org/licenses/by-nc-sa/4.0/")
    private static let modelsURL = URL(string: "https://essentia.upf.edu/models.html")

    var body: some View {
        @Bindable var settings = settings

        List {
            Section {
                SettingsToggleRow(
                    "Song style from audio",
                    icon: "waveform.badge.magnifyingglass",
                    isOn: $settings.radioAudioStyle
                )
            } footer: {
                Text(LocalizedStringKey(
                    "Song radios listen to a 30-second preview of the song you start from (about 0.5 MB) to tell its style, " +
                        "for example salsa or reggaeton, even when its artist usually plays something else. The analysis runs on this device."
                ))
            }

            if settings.radioAudioStyle {
                Section {
                    stateRow
                    switch status.state {
                    case .notInstalled, .failed:
                        Button("Download model") {
                            Task { await RadioStyleModel.shared.install() }
                        }
                    case .ready:
                        Button("Delete model", role: .destructive) {
                            Task { await RadioStyleModel.shared.remove() }
                        }
                    case .downloading:
                        EmptyView()
                    }
                } header: {
                    Text("Model")
                }
            }

            Section {
                Text(LocalizedStringKey(
                    "Discogs-EffNet by Pablo Alonso-Jiménez, Xavier Serra and Dmitry Bogdanov, Music Technology Group, " +
                        "Universitat Pompeu Fabra. Converted to Core ML by the Apollo project."
                ))
                .font(.footnote)
                if let url = Self.licenseURL {
                    Link("Licence: CC BY-NC-SA 4.0 (non-commercial)", destination: url)
                        .font(.footnote)
                }
                if let url = Self.modelsURL {
                    Link("Essentia models", destination: url)
                        .font(.footnote)
                }
            } header: {
                Text("Credits")
            } footer: {
                Text("The model is a separate download and is not part of Apollo's source code.")
            }
        }
        .navigationTitle("Song style from audio")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            await RadioStyleModel.shared.refreshState()
            // Turned on earlier with an older model: fetch the new one.
            if settings.radioAudioStyle, await RadioStyleModel.shared.needsUpdate {
                await RadioStyleModel.shared.install()
            }
        }
        .onChange(of: settings.radioAudioStyle) { _, isOn in
            guard isOn else { return }
            Task { await RadioStyleModel.shared.install() }
        }
    }

    @ViewBuilder
    private var stateRow: some View {
        switch status.state {
        case .notInstalled:
            LabeledContent("Status", value: String(localized: "Not downloaded"))
        case let .downloading(progress):
            VStack(alignment: .leading, spacing: 6) {
                Text("Downloading…")
                ProgressView(value: progress)
            }
        case let .ready(bytes):
            LabeledContent("Status", value: String(localized: "Ready") + " · " + Self.size(bytes))
        case let .failed(reason):
            LabeledContent("Status", value: String(localized: "Failed") + ": " + reason)
        }
    }

    private static func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }
}
