//
//  QueueView.swift
//  Apollo
//
//  Created by 686udjie on 16/07/2026.
//

import SwiftUI

struct QueueView<ProgressSlider: View>: View {
    private let np = NowPlaying.shared
    private let radio = RadioSession.shared
    private let player = PlayerController.shared
    @ObservedObject private var likeStore = LikeStore.shared

    @Binding var showQueue: Bool
    @Binding var isShuffleOn: Bool
    @Binding var isRepeatOn: Bool
    @Binding var editingProgress: Float
    @Binding var isEditingSlider: Bool
    let pendingRoute: Binding<DetailRoute?>
    @ViewBuilder var progressSlider: () -> ProgressSlider
    var isVideoMode: Bool = false

    @State private var showSongMenu = false

    var body: some View {
        queueContent
            .simultaneousGesture(backSwipeGesture)
    }

    private var backSwipeGesture: some Gesture {
        DragGesture(minimumDistance: 16)
            .onEnded { value in
                let isHorizontal = abs(value.translation.width) > abs(value.translation.height)
                guard value.startLocation.x <= 28,
                      isHorizontal,
                      value.translation.width > 80 else { return }
                withAnimation(.easeInOut(duration: 0.3)) {
                    if isVideoMode {
                        np.isVideoMode = false
                        showQueue = false
                    } else {
                        showQueue = false
                    }
                }
            }
    }

    // MARK: - Queue Content

    private var queueContent: some View {
        VStack(spacing: 0) {
            if !isVideoMode {
                queueHeader
                    .padding(.horizontal, 20)
                playbackPillsRow
            }

            queueListHeaderRow

            if radio.isActive {
                radioControlsRow
            }

            if let notice = radio.notice {
                radioNoticeRow(notice)
                    .transition(.opacity)
            }

            ScrollViewReader { proxy in
                List {
                    if np.queueSongs.isEmpty {
                        emptyQueueRow
                            .listRowInsets(EdgeInsets())
                            .listRowBackground(Color.clear)
                            .listRowSeparator(.hidden)
                    } else {
                        ForEach(Array(np.queueSongs.enumerated()), id: \.offset) { index, song in
                            queueRow(song: song, index: index)
                                .id(index)
                        }
                        .onMove(perform: np.moveQueueSongs)
                    }
                }
                .listStyle(.plain)
                .scrollContentBackground(.hidden)
                .environment(\.colorScheme, .dark)
                .scrollIndicators(.hidden)
                .layoutPriority(1)
                .onGeometryChange(for: CGRect.self) { geo in
                    geo.frame(in: .global)
                } action: { frame in
                    PlayerSheetState.shared.queueScrollFrame = frame
                }
                .onAppear {
                    if np.queueSongs.indices.contains(np.queueIndex) {
                        proxy.scrollTo(np.queueIndex, anchor: .center)
                    }
                }
            }

            if isVideoMode {
                playbackPillsRow
                PlayerTransportAirPlayFooter(
                    isPlaying: np.isPlaying,
                    hasPrevious: np.hasPrevious,
                    hasNext: np.hasNext,
                    onPrevious: { np.playPrevious() },
                    onPlayPause: { player.togglePlayPause() },
                    onNext: { np.playNext() }
                )
            } else {
                VStack(spacing: 16) {
                    progressSlider()
                        .padding(.top, 16)

                    PlaybackControlsRow(
                        isPlaying: np.isPlaying,
                        hasPrevious: np.hasPrevious,
                        hasNext: np.hasNext,
                        onPrevious: { np.playPrevious() },
                        onPlayPause: { player.togglePlayPause() },
                        onNext: { np.playNext() }
                    )
                    .animation(.spring(response: 0.3, dampingFraction: 0.7), value: np.isPlaying)

                    SecondaryActionsRow(
                        showQueue: $showQueue,
                        isRepeatOn: $isRepeatOn
                    )
                }
                .padding(.bottom, 16)
            }
        }
    }

    // MARK: - Radio notice

    /// Shown for a few seconds after the radio changed course, with an undo.
    private func radioNoticeRow(_ notice: RadioNotice) -> some View {
        HStack(spacing: 10) {
            Image(systemName: "dot.radiowaves.left.and.right")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.7))
            Text(notice.message)
                .font(.caption)
                .foregroundStyle(.white.opacity(0.85))
                .lineLimit(2)
            Spacer(minLength: 8)
            if notice.canUndo {
                Button("Undo") {
                    withAnimation(.easeInOut(duration: 0.2)) {
                        radio.undoLastAdjustment()
                    }
                }
                .font(.caption.weight(.semibold))
                .foregroundStyle(.white)
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .background(.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 10))
        .padding(.horizontal, 20)
        .padding(.bottom, 6)
        .animation(.easeInOut(duration: 0.2), value: notice.id)
    }

    // MARK: - Queue Header

    private var queueHeader: some View {
        HStack(spacing: 12) {
            if let uiImage = np.thumbnailUIImage {
                // Already center-cropped by NowPlaying.
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 64, height: 64)
                    .clipShape(RoundedRectangle(cornerRadius: 8))
            } else {
                Image(systemName: "music.note")
                    .font(.title2)
                    .foregroundStyle(.white.opacity(0.4))
                    .frame(width: 64, height: 64)
            }

            PlayerTitleBlock(title: np.displayTitle, artist: np.displayArtist)

            Spacer()

            if let song = np.queueSongs.indices.contains(np.queueIndex) ? np.queueSongs[np.queueIndex] : nil {
                GlassEffectContainer(spacing: 2) {
                    HStack(spacing: 8) {
                        PlayerLikeButton(isLiked: likeStore.isLiked(videoId: song.videoId)) {
                            Task { await likeStore.toggle(song: song) }
                        }
                        PlayerOptionsButton(color: .white.opacity(0.6)) {
                            showSongMenu = true
                        }
                        .sheet(isPresented: $showSongMenu) {
                            SongMenuSheet(
                                song: song,
                                onNavigate: { pendingRoute.wrappedValue = $0 }
                            )
                        }
                    }
                }
            }
        }
        .padding(.top, 12)
        .padding(.bottom, 8)
        .contentShape(Rectangle())
        .onTapGesture {
            withAnimation(.spring(response: 0.35, dampingFraction: 0.9)) {
                showQueue = false
            }
        }
    }

    // MARK: - Queue Sub-Views

    private var playbackPillsRow: some View {
        HStack(spacing: 8) {
            pillButton(isOn: $isShuffleOn, icon: "shuffle") {
                if isShuffleOn {
                    np.shuffleQueue()
                } else {
                    np.disableShuffle()
                }
            }
            pillButton(isOn: $isRepeatOn, icon: "repeat")
            sleepTimerPill
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    private var sleepTimerPill: some View {
        Menu {
            Button("Off") { np.cancelSleepTimer() }
            Button("15 minutes") { np.scheduleSleepTimer(minutes: 15) }
            Button("30 minutes") { np.scheduleSleepTimer(minutes: 30) }
            Button("45 minutes") { np.scheduleSleepTimer(minutes: 45) }
            Button("1 hour") { np.scheduleSleepTimer(minutes: 60) }
        } label: {
            Image(systemName: np.sleepTimerEndsAt != nil ? "moon.fill" : "moon")
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(
                    Capsule()
                        .fill(np.sleepTimerEndsAt != nil ? .white.opacity(0.15) : .white.opacity(0.07))
                )
        }
        .accessibilityLabel("Sleep timer")
    }

    private func pillButton(isOn: Binding<Bool>, icon: String, action: (() -> Void)? = nil) -> some View {
        Button {
            isOn.wrappedValue.toggle()
            action?()
        } label: {
            Image(systemName: icon)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(.white)
                .frame(maxWidth: .infinity)
                .frame(height: 34)
                .background(
                    Capsule()
                        .fill(isOn.wrappedValue ? .white.opacity(0.15) : .white.opacity(0.07))
                )
        }
        .sensoryFeedback(.selection, trigger: isOn.wrappedValue)
    }

    private var queueListHeaderRow: some View {
        HStack(spacing: 8) {
            if radio.isActive {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Radio")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                        .textCase(.uppercase)
                    if let seed = radio.seedTitle {
                        Text(String(localized: "Based on “\(seed)”"))
                            .font(.caption)
                            .foregroundStyle(.white.opacity(0.55))
                            .lineLimit(1)
                    }
                }
                if radio.isPreparing {
                    ProgressView()
                        .controlSize(.mini)
                        .tint(.white)
                }
            } else {
                Text("Queue")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.white)
                    .textCase(.uppercase)
            }

            Spacer()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }

    // MARK: - Radio controls

    /// Discovery, variety and energy of the running song radio. Changes only
    /// re-pick the upcoming radio songs, instantly and without network.
    private var radioControlsRow: some View {
        HStack(spacing: 8) {
            Menu {
                Picker("Discovery", selection: discoveryBinding) {
                    ForEach(RadioDiscovery.allCases) { option in
                        Text(Self.label(for: option)).tag(option)
                    }
                }
            } label: {
                radioPillLabel(icon: "sparkles", title: Self.label(for: radio.tuning.discovery))
            }
            .accessibilityLabel("Discovery")

            Menu {
                Picker("Variety", selection: varietyBinding) {
                    ForEach(RadioVariety.allCases) { option in
                        Text(Self.label(for: option)).tag(option)
                    }
                }
            } label: {
                radioPillLabel(icon: "person.2", title: Self.label(for: radio.tuning.variety))
            }
            .accessibilityLabel("Variety")

            if radio.hasEnergy {
                Menu {
                    Picker("Energy", selection: energyBinding) {
                        ForEach(RadioEnergyShift.allCases) { option in
                            Text(Self.label(for: option)).tag(option)
                        }
                    }
                } label: {
                    radioPillLabel(icon: "bolt", title: Self.label(for: radio.tuning.energy))
                }
                .accessibilityLabel("Energy")
            } else {
                // No energy reference yet: still tappable, so it can say why.
                Menu {
                    if radio.energyStatus == .unavailable {
                        Text("No energy data for this station yet")
                    } else {
                        Text("Measuring energy…")
                    }
                } label: {
                    radioPillLabel(icon: "bolt", title: "Energy", showsChevron: false)
                        .opacity(0.4)
                }
                .accessibilityLabel("Energy")
            }
        }
        .padding(.horizontal, 20)
        .padding(.bottom, 8)
        .sensoryFeedback(.selection, trigger: radio.tuning)
    }

    private var discoveryBinding: Binding<RadioDiscovery> {
        Binding(get: { radio.tuning.discovery }, set: { radio.setDiscovery($0) })
    }

    private var varietyBinding: Binding<RadioVariety> {
        Binding(get: { radio.tuning.variety }, set: { radio.setVariety($0) })
    }

    private var energyBinding: Binding<RadioEnergyShift> {
        Binding(get: { radio.tuning.energy }, set: { radio.setEnergy($0) })
    }

    private func radioPillLabel(
        icon: String,
        title: LocalizedStringKey,
        showsChevron: Bool = true
    ) -> some View {
        HStack(spacing: 5) {
            Image(systemName: icon)
                .font(.system(size: 11, weight: .semibold))
            Text(title)
                .font(.caption.weight(.semibold))
                .lineLimit(1)
                .minimumScaleFactor(0.8)
            if showsChevron {
                Image(systemName: "chevron.down")
                    .font(.system(size: 8, weight: .bold))
                    .opacity(0.6)
            }
        }
        .foregroundStyle(.white)
        .frame(maxWidth: .infinity)
        .frame(height: 30)
        .background(Capsule().fill(.white.opacity(0.07)))
    }

    private static func label(for discovery: RadioDiscovery) -> LocalizedStringKey {
        switch discovery {
        case .familiar: return "Familiar"
        case .balanced: return "Mixed"
        case .explore: return "Explore"
        }
    }

    private static func label(for energy: RadioEnergyShift) -> LocalizedStringKey {
        switch energy {
        case .calmer: return "Calmer"
        case .same: return "Same energy"
        case .more: return "More energy"
        }
    }

    private static func label(for variety: RadioVariety) -> LocalizedStringKey {
        switch variety {
        case .focused: return "Focused"
        case .balanced: return "Balanced"
        case .varied: return "Varied"
        }
    }

    private var emptyQueueRow: some View {
        HStack {
            Spacer()
            Text("Queue is empty")
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.4))
            Spacer()
        }
        .padding(.vertical, 24)
    }

    // MARK: - Actions

    private func queueRow(song: SongItem, index: Int) -> some View {
        let isCurrent = index == np.queueIndex

        return Button {
            playSong(at: index)
        } label: {
            QueueSongRow(
                song: song,
                isCurrent: isCurrent,
                isPlayed: index < np.queueIndex
            )
        }
        .buttonStyle(.plain)
        .listRowInsets(EdgeInsets())
        .listRowBackground(
            Group {
                if isCurrent {
                    RoundedRectangle(cornerRadius: 10)
                        .fill(Color.white.opacity(0.08))
                        .padding(.horizontal, 12)
                }
            }
        )
        .listRowSeparator(.hidden)
        .onDrag {
            NSItemProvider(object: song.videoId as NSString)
        }
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                withAnimation(.spring(response: 0.3)) {
                    removeSong(at: index)
                }
            } label: {
                Label("Remove", systemImage: "trash")
            }
        }
    }

    private func playSong(at index: Int) {
        guard np.queueSongs.indices.contains(index) else { return }
        np.lastManualSkipTime = Date()
        np.queueIndex = index
        np.playCurrentSong(logContext: "resolveAndPlay", manageResolvingFlag: false)
    }

    private func removeSong(at index: Int) {
        guard np.queueSongs.indices.contains(index) else { return }
        let wasCurrent = index == np.queueIndex
        let removedVideoId = np.queueSongs[index].videoId
        np.queueSongs.remove(at: index)
        if wasCurrent {
            if np.queueSongs.isEmpty {
                np.queueIndex = 0
                np.isPlaying = false
                np.persistQueueState()
                Task { @MainActor in PlayerController.shared.setPaused(true) }
                return
            }
            let nextIndex = min(index, np.queueSongs.count - 1)
            np.queueIndex = nextIndex
            // Handles Spotify catalogue ids instead of asking YouTube to
            // resolve spotify:track:… as if it were a video.
            np.playCurrentSong(logContext: "queueRemove")
        } else {
            np.repairQueueIndex()
        }
        np.persistQueueState()
        if !wasCurrent && removedVideoId == np.videoId {
            np.repairQueueIndex()
        }
    }
}

// MARK: - Queue Song Row

struct QueueSongRow: View {
    let song: SongItem
    var isCurrent = false
    var isPlayed = false
    @State private var canonicalMetadata: ResolvedMetadata?
    @State private var canonicalVideoID: String?

    private var displayMetadata: ResolvedMetadata? {
        canonicalVideoID == song.videoId ? canonicalMetadata : nil
    }

    private var playbackMetadata: PlaybackMetadataSnapshot? {
        NowPlaying.shared.metadataSnapshot(for: song.videoId)
    }

    var body: some View {
        HStack(spacing: 12) {
            SongArtworkView(song: song) { metadata in
                canonicalVideoID = song.videoId
                canonicalMetadata = metadata
            }
                .frame(width: 44, height: 44)
                .clipShape(RoundedRectangle(cornerRadius: 6))
                .opacity(isPlayed ? 0.5 : 1)

            VStack(alignment: .leading, spacing: 2) {
                MarqueeText(
                    text: playbackMetadata?.title ?? displayMetadata?.title ?? song.title,
                    font: .subheadline.weight(isCurrent ? .semibold : .medium),
                    frameHeight: 20,
                    textColor: titleColor
                )

                let artistStr = playbackMetadata?.artist ?? displayMetadata?.artist ?? song.artists.map(\.name).joined(separator: ", ")
                if !artistStr.isEmpty {
                    Text(artistStr)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(isPlayed ? 0.35 : 0.6))
                        .lineLimit(1)
                }

                if let attribution = song.sourceAttribution, !attribution.isEmpty {
                    Text(attribution)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(isPlayed ? 0.25 : 0.45))
                        .lineLimit(1)
                }

                if let reason = song.stationReason, !reason.isEmpty {
                    Text(reason)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(isPlayed ? 0.25 : 0.45))
                        .lineLimit(1)
                }
            }

            Spacer()

            Image(systemName: "line.3.horizontal")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.65))
                .padding(.leading, 4)
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .animation(.easeInOut(duration: 0.25), value: isCurrent)
    }

    private var titleColor: Color {
        isPlayed && !isCurrent ? Color.white.opacity(0.45) : .white
    }
}
