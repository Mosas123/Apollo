import SwiftUI

struct NewUILyricsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(SettingsStore.self) private var settings
    @State private var nowPlaying = NowPlaying.shared
    @State private var lyricsState = LyricsState.shared

    @State private var lines: [LyricLine] = []
    @State private var romanized: [String?] = []
    @State private var loadState: LoadState = .loading
    @State private var activeIndex: Int = -1
    @State private var timedIndices: [Int] = []
    @State private var timedStarts: [TimeInterval] = []
    @State private var generation = UUID()

    private enum LoadState: Equatable {
        case loading, loaded, unavailable, failed
    }

    var body: some View {
        ZStack {
            Mono.black.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                content
            }
        }
        .task(id: nowPlaying.videoId) { await load() }
        .onChange(of: nowPlaying.currentTime) { _, _ in updateActive() }
        .onChange(of: settings.lyricsOffsetSeconds) { _, _ in updateActive() }
        .onChange(of: settings.romanizeCurrentTrack) { _, _ in
            Task { await rebuildRomanization() }
        }
        .onChange(of: lyricsState.refreshToken) { _, _ in
            Task { await load() }
        }
    }

    private var header: some View {
        HStack(alignment: .top) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Lyrics")
                    .mono(.headlineSmall)
                    .foregroundStyle(Mono.text)
                Text(nowPlaying.displayTitle.isEmpty ? "Now playing" : nowPlaying.displayTitle)
                    .mono(.bodySmall)
                    .foregroundStyle(Mono.muted)
                    .lineLimit(1)
                if let provider = lyricsState.providerName, !provider.isEmpty {
                    Text(provider)
                        .mono(.labelSmall)
                        .foregroundStyle(Mono.faint)
                }
            }
            Spacer()
            NewUIIconButton(icon: "xmark", size: 16) { dismiss() }
                .accessibilityLabel("Close lyrics")
        }
        .padding(.horizontal, 20)
        .padding(.top, 18)
        .padding(.bottom, 8)
    }

    @ViewBuilder private var content: some View {
        switch loadState {
        case .loading:
            NewUILoadingState()
            Spacer()
        case .unavailable:
            NewUIMessageState(
                icon: "quote.bubble",
                title: "No lyrics found",
                message: "There are no lyrics available for this track yet."
            )
            Spacer()
        case .failed:
            NewUIMessageState(
                icon: "exclamationmark.triangle",
                title: "Couldn't load lyrics",
                message: "Check your connection and try again.",
                actionTitle: "Retry"
            ) {
                Task { await load() }
            }
            Spacer()
        case .loaded:
            lyricsList
        }
    }

    private var lyricsList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 4) {
                    ForEach(Array(lines.enumerated()), id: \.element.id) { index, line in
                        lyricLine(line, index: index)
                            .id(index)
                    }
                }
                .padding(.horizontal, 24)
                .padding(.top, 12)
                .padding(.bottom, 120)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .scrollIndicators(.hidden)
            .onChange(of: activeIndex) { _, newValue in
                guard newValue >= 0, newValue < lines.count else { return }
                withAnimation(.spring(ratio: 0.9, stiffness: 260)) {
                    proxy.scrollTo(newValue, anchor: .center)
                }
            }
        }
    }

    private func lyricLine(_ line: LyricLine, index: Int) -> some View {
        let isActive = index == activeIndex
        let hasTiming = line.startTime != nil
        return Button {
            if let start = line.startTime {
                PlayerController.shared.seek(to: max(0, start))
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(line.text)
                    .mono(isActive ? .headlineSmall : .titleMedium)
                    .foregroundStyle(isActive ? Mono.text : (hasTiming ? Mono.muted : Mono.text.opacity(0.86)))
                    .multilineTextAlignment(.leading)
                    .lineSpacing(4)
                if settings.romanizeCurrentTrack,
                   romanized.indices.contains(index),
                   let roman = romanized[index], !roman.isEmpty {
                    Text(roman)
                        .mono(.bodyMedium)
                        .foregroundStyle(isActive ? Mono.muted : Mono.faint)
                        .multilineTextAlignment(.leading)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 7)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!hasTiming)
        .animation(.spring(ratio: 0.85, stiffness: 380), value: isActive)
        .accessibilityLabel(line.text)
    }

    private func load() async {
        let generation = UUID()
        self.generation = generation
        loadState = .loading
        lines = []
        romanized = []
        activeIndex = -1
        timedIndices = []
        timedStarts = []

        guard let videoId = nowPlaying.videoId else {
            loadState = .unavailable
            return
        }
        do {
            let result = try await LyricsService.shared.fetchLyrics(videoId: videoId)
            guard !Task.isCancelled, self.generation == generation, nowPlaying.videoId == videoId else { return }
            guard !result.isEmpty else {
                loadState = .unavailable
                return
            }
            let withoutMarkers = result.filter { !Self.isInstrumentalMarker($0) }
            lines = withoutMarkers.isEmpty ? result : withoutMarkers
            rebuildLookups()
            if timedStarts.isEmpty && lines.first?.startTime == nil {
                activeIndex = -1
            } else {
                updateActive()
            }
            loadState = .loaded
            await rebuildRomanization()
        } catch {
            guard !Task.isCancelled, self.generation == generation, nowPlaying.videoId == videoId else { return }
            if error is CancellationError { return }
            loadState = .failed
        }
    }

    private static func isInstrumentalMarker(_ line: LyricLine) -> Bool {
        line.text.trimmingCharacters(in: CharacterSet(charactersIn: "♪*· ")).isEmpty
    }

    private func rebuildLookups() {
        var indices: [Int] = []
        var starts: [TimeInterval] = []
        for (i, line) in lines.enumerated() {
            if let start = line.startTime {
                indices.append(i)
                starts.append(start)
            }
        }
        timedIndices = indices
        timedStarts = starts
    }

    private func updateActive() {
        guard !timedStarts.isEmpty else {
            activeIndex = -1
            return
        }
        let t = nowPlaying.currentTime + settings.lyricsOffsetSeconds
        var lo = 0
        var hi = timedStarts.count
        while lo < hi {
            let mid = (lo + hi) / 2
            if timedStarts[mid] <= t { lo = mid + 1 } else { hi = mid }
        }
        let idx = lo > 0 ? timedIndices[lo - 1] : timedIndices.first ?? 0
        if idx != activeIndex { activeIndex = idx }
    }

    private func rebuildRomanization() async {
        guard settings.romanizeCurrentTrack, !lines.isEmpty else {
            romanized = []
            return
        }
        let expected = generation
        let texts = lines.map(\.text)
        let mapped = await Task.detached(priority: .userInitiated) {
            texts.map { LyricsRomanizer.romanize($0) }
        }.value
        guard expected == generation else { return }
        romanized = mapped
    }
}
