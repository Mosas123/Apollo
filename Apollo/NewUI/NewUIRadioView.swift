import SwiftUI

struct NewUIRadioView: View {
    @Environment(SettingsStore.self) private var settings
    @State private var nowPlaying = NowPlaying.shared

    @State private var stations: [RadioStation] = []
    @State private var isLoading = false
    @State private var errorMessage: String?
    @State private var query = ""
    @State private var selectedTag = "Top"
    @FocusState private var focused: Bool

    private let tags = [
        "Top", "Pop", "Rock", "Jazz", "Classical", "Electronic",
        "Hip-Hop", "Chillout", "Latin", "News"
    ]

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                searchField
                tagChips
                content
                Color.clear.frame(height: 112)
            }
        }
        .scrollDismissesKeyboard(.interactively)
        .scrollIndicators(.hidden)
        .background(Mono.black.ignoresSafeArea())
        .navigationTitle("Radio")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Mono.black, for: .navigationBar)
        .task(id: loadKey) {
            if !query.trimmingCharacters(in: .whitespaces).isEmpty {
                try? await Task.sleep(for: .milliseconds(400))
                guard !Task.isCancelled else { return }
            }
            await load()
        }
    }

    private var loadKey: String {
        let term = query.trimmingCharacters(in: .whitespaces)
        return term.isEmpty ? "tag:\(selectedTag)" : "search:\(term)"
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 16, weight: .semibold))
                .foregroundStyle(Mono.muted)
            TextField("", text: $query, prompt: Text("Search stations").foregroundStyle(Mono.faint))
                .mono(.bodyLarge)
                .foregroundStyle(Mono.text)
                .tint(Mono.text)
                .focused($focused)
                .submitLabel(.search)
                .autocorrectionDisabled()
                .textInputAutocapitalization(.never)
            if !query.isEmpty {
                Button {
                    query = ""
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .font(.system(size: 16))
                        .foregroundStyle(Mono.faint)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear search")
            }
        }
        .padding(.horizontal, 14)
        .frame(height: 46)
        .background(Mono.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Mono.line, lineWidth: 0.5))
        .padding(.horizontal, 16)
        .padding(.top, 12)
        .padding(.bottom, 10)
    }

    private var tagChips: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) {
                ForEach(tags, id: \.self) { tag in
                    NewUIChip(title: tag, selected: selectedTag == tag && query.isEmpty) {
                        selectedTag = tag
                        query = ""
                    }
                }
            }
            .padding(.horizontal, 16)
            .padding(.bottom, 12)
        }
        .scrollClipDisabled()
    }

    @ViewBuilder private var content: some View {
        if isLoading && stations.isEmpty {
            NewUILoadingState()
        } else if let errorMessage {
            NewUIMessageState(
                icon: "wifi.exclamationmark",
                title: "Couldn't load stations",
                message: errorMessage,
                actionTitle: "Try again"
            ) {
                Task { await load() }
            }
        } else if stations.isEmpty {
            NewUIMessageState(icon: "dot.radiowaves.left.and.right", title: "No stations found", message: "Try another search or category.")
        } else {
            ForEach(stations, id: \.stationuuid) { station in
                stationRow(station)
            }
        }
    }

    private func stationRow(_ station: RadioStation) -> some View {
        let isCurrent = nowPlaying.videoId == NowPlaying.radioPrefix + station.stationuuid
        return Button {
            play(station)
        } label: {
            HStack(spacing: 12) {
                NewUIArtwork(url: station.iconURL, size: 56, radius: 11)
                VStack(alignment: .leading, spacing: 3) {
                    Text(station.name)
                        .mono(.titleSmall)
                        .foregroundStyle(Mono.text)
                        .lineLimit(1)
                    Text(station.subtitle)
                        .mono(.bodySmall)
                        .foregroundStyle(Mono.muted)
                        .lineLimit(1)
                }
                Spacer(minLength: 8)
                if isCurrent {
                    NewUIEqualizerBars(playing: nowPlaying.isPlaying, color: Mono.text, size: 18)
                        .frame(width: 28)
                } else {
                    Image(systemName: "play.circle.fill")
                        .font(.system(size: 26, weight: .semibold))
                        .foregroundStyle(Mono.text.opacity(0.9))
                        .frame(width: 28)
                }
            }
            .padding(.horizontal, 20)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
        }
        .buttonStyle(PressStyle(scale: 0.985))
    }

    private func load() async {
        isLoading = true
        errorMessage = nil
        let term = query.trimmingCharacters(in: .whitespaces)
        do {
            let loaded: [RadioStation]
            if !term.isEmpty {
                loaded = try await RadioBrowser.search(term)
            } else if selectedTag == "Top" {
                loaded = try await RadioBrowser.topStations()
            } else {
                loaded = try await RadioBrowser.stations(tag: selectedTag.lowercased())
            }
            guard !Task.isCancelled else { return }
            stations = loaded
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = error.localizedDescription
        }
        isLoading = false
    }

    private func play(_ station: RadioStation) {
        guard let stream = station.streamURL else { return }
        Task { @MainActor in
            Log.player.info("RADIO_UI selection stationId=\(station.stationuuid)")
            NowPlaying.shared.bumpPlaybackIntent()
            let generation = NowPlaying.shared.playbackGeneration
            let hint = await RadioTransportResolver.shared.hint(for: station)
            guard generation == NowPlaying.shared.playbackGeneration else { return }
            await PlayerController.shared.play(
                url: stream,
                title: station.name,
                artist: station.subtitle.isEmpty ? nil : station.subtitle,
                videoId: NowPlaying.radioPrefix + station.stationuuid,
                duration: nil,
                thumbnailUrl: station.iconURL,
                sourceMIMEType: hint
            )
        }
    }
}
