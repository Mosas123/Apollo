import SwiftUI

struct NewUIMiniPlayer: View {
    let onExpand: () -> Void

    @State private var nowPlaying = NowPlaying.shared
    @State private var player = PlayerController.shared

    private var song: SongItem? {
        let queue = nowPlaying.queueSongs
        return queue.indices.contains(nowPlaying.queueIndex) ? queue[nowPlaying.queueIndex] : nil
    }

    private var accent: Color {
        nowPlaying.accentColor ?? Mono.defaultAccent
    }

    var body: some View {
        HStack(spacing: 10) {
            NewUIArtwork(url: song?.thumbnailUrl, size: 42, radius: 9)
            VStack(alignment: .leading, spacing: 1) {
                Text(nowPlaying.displayTitle.isEmpty ? (song?.title ?? "Not playing") : nowPlaying.displayTitle)
                    .mono(.titleSmall)
                    .foregroundStyle(Mono.text)
                    .lineLimit(1)
                Text(nowPlaying.displayArtist.isEmpty ? (song?.artists.map(\.name).joined(separator: ", ") ?? "") : nowPlaying.displayArtist)
                    .mono(.bodySmall)
                    .foregroundStyle(Mono.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 4)
            Button {
                player.togglePlayPause()
            } label: {
                Image(systemName: nowPlaying.isPlaying ? "pause.fill" : "play.fill")
                    .font(.system(size: 17, weight: .bold))
                    .foregroundStyle(Mono.text)
                    .frame(width: 40, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.86))
            Button {
                nowPlaying.playNext()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundStyle(nowPlaying.hasNext ? Mono.text : Mono.faint)
                    .frame(width: 38, height: 40)
                    .contentShape(Rectangle())
            }
            .buttonStyle(PressStyle(scale: 0.86))
            .disabled(!nowPlaying.hasNext)
        }
        .padding(.leading, 8)
        .padding(.trailing, 6)
        .frame(height: 58)
        .background(accent.newUIDarken(0.72), in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(alignment: .bottomLeading) {
            GeometryReader { geo in
                Capsule()
                    .fill(Mono.text.opacity(0.85))
                    .frame(width: max(0, geo.size.width * CGFloat(nowPlaying.progress)), height: 2)
            }
            .frame(height: 2)
            .padding(.horizontal, 14)
            .padding(.bottom, 1)
        }
        .contentShape(Rectangle())
        .onTapGesture(perform: onExpand)
        .accessibilityElement(children: .combine)
        .accessibilityLabel("Now playing")
        .accessibilityHint("Opens the player")
    }
}

private enum NewUIPlayerSheet: Identifiable {
    case queue
    case lyrics
    case addToPlaylist(SongItem)

    var id: String {
        switch self {
        case .queue: "queue"
        case .lyrics: "lyrics"
        case .addToPlaylist(let song): "playlist-\(song.videoId)"
        }
    }
}

struct NewUIFullPlayerView: View {
    @Environment(\.dismiss) private var dismiss
    @State private var nowPlaying = NowPlaying.shared
    @State private var player = PlayerController.shared
    @ObservedObject private var likeStore = LikeStore.shared
    @ObservedObject private var downloadManager = DownloadManager.shared
    @State private var activeSheet: NewUIPlayerSheet?
    @State private var isSeeking = false
    @State private var seekPosition: Double = 0
    @State private var dragOffset: CGFloat = 0

    private var song: SongItem? {
        let queue = nowPlaying.queueSongs
        return queue.indices.contains(nowPlaying.queueIndex) ? queue[nowPlaying.queueIndex] : nil
    }

    private var accent: Color {
        nowPlaying.accentColor ?? Mono.defaultAccent
    }

    private var artworkURL: String? {
        song?.thumbnailUrl ?? (nowPlaying.videoId.map { NowPlaying.artworkURL(for: $0) })
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [accent.newUIDarken(0.55), Mono.black],
                startPoint: .top,
                endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 0) {
                topBar
                Spacer(minLength: 8)
                artwork
                Spacer(minLength: 12)
                metadata
                seekBar
                    .padding(.top, 18)
                controls
                    .padding(.top, 8)
                bottomBar
                    .padding(.top, 10)
            }
            .padding(.horizontal, 24)
            .padding(.bottom, 8)
            .offset(y: max(0, dragOffset))
        }
        .gesture(
            DragGesture(minimumDistance: 24)
                .onChanged { value in
                    if value.translation.height > 0 { dragOffset = value.translation.height }
                }
                .onEnded { value in
                    if value.translation.height > 110 {
                        dismiss()
                    } else {
                        withAnimation(.spring(ratio: 0.85, stiffness: 420)) { dragOffset = 0 }
                    }
                }
        )
        .sheet(item: $activeSheet) { sheet in
            switch sheet {
            case .queue:
                NewUIQueueSheet()
                    .presentationDetents([.medium, .large])
                    .presentationDragIndicator(.visible)
            case .lyrics:
                NewUILyricsSheet()
                    .presentationDetents([.large])
                    .presentationDragIndicator(.visible)
            case .addToPlaylist(let song):
                NewUIAddToPlaylistSheet(song: song)
            }
        }
    }

    private var topBar: some View {
        ZStack {
            VStack(spacing: 2) {
                Text("Now Playing")
                    .mono(.labelSmall)
                    .foregroundStyle(Mono.muted)
                if let source = nowPlaying.currentSourceName, !source.isEmpty {
                    Text(source)
                        .mono(.labelSmall)
                        .foregroundStyle(Mono.faint)
                }
            }
            HStack(spacing: 0) {
                NewUIIconButton(icon: "chevron.down", size: 18) { dismiss() }
                    .accessibilityLabel("Close player")
                Spacer()
                NewUIIconButton(icon: "list.bullet", size: 18) {
                    activeSheet = .queue
                }
                .accessibilityLabel("Queue")
                Menu {
                    playerMenu
                } label: {
                    Image(systemName: "ellipsis.circle")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(Mono.text)
                        .frame(width: 44, height: 44)
                        .contentShape(Rectangle())
                }
                .accessibilityLabel("More options")
            }
        }
        .padding(.top, 8)
    }

    @ViewBuilder private var playerMenu: some View {
        Button {
            activeSheet = .lyrics
        } label: {
            Label("Lyrics", systemImage: "quote.bubble")
        }
        Menu {
            ForEach([SleepOption(minutes: 15), SleepOption(minutes: 30), SleepOption(minutes: 45), SleepOption(minutes: 60)]) { option in
                Button(option.title) {
                    nowPlaying.scheduleSleepTimer(minutes: Double(option.minutes))
                }
            }
            if nowPlaying.sleepTimerEndsAt != nil {
                Divider()
                Button("Turn Off", role: .destructive) {
                    nowPlaying.cancelSleepTimer()
                }
            }
        } label: {
            Label("Sleep Timer", systemImage: "moon")
        }
        if let song {
            Button {
                shareSong(song)
            } label: {
                Label("Share", systemImage: "square.and.arrow.up")
            }
            Button {
                insertNext(song)
            } label: {
                Label("Play Next", systemImage: "text.insert")
            }
            Button {
                appendToQueue(song)
            } label: {
                Label("Add to Queue", systemImage: "list.bullet")
            }
            Button {
                activeSheet = .addToPlaylist(song)
            } label: {
                Label("Add to Playlist", systemImage: "text.badge.plus")
            }
            Button {
                PlaybackQueue.startRadio(for: song)
            } label: {
                Label("Start Radio", systemImage: "dot.radiowaves.left.and.right")
            }
            Divider()
            downloadMenu(for: song)
        }
    }

    @ViewBuilder private func downloadMenu(for song: SongItem) -> some View {
        switch downloadManager.state(for: song.videoId) {
        case .completed:
            Button(role: .destructive) {
                Task { await downloadManager.delete(videoId: song.videoId) }
            } label: {
                Label("Remove Download", systemImage: "checkmark.circle.fill")
            }
        case .downloading(let progress):
            Button {
            } label: {
                Label("Downloading \(Int((progress * 100).rounded()))%", systemImage: "arrow.down.circle")
            }
            .disabled(true)
        case .preparing:
            Button {
            } label: {
                Label("Preparing download…", systemImage: "arrow.down.circle")
            }
            .disabled(true)
        case .failed:
            Button {
                Task { await downloadManager.download(song: song) }
            } label: {
                Label("Retry Download", systemImage: "arrow.down.circle")
            }
        case .notStarted:
            Button {
                Task { await downloadManager.download(song: song) }
            } label: {
                Label("Download", systemImage: "arrow.down.circle")
            }
        }
    }

    private func insertNext(_ song: SongItem) {
        let insertIndex = min(nowPlaying.queueIndex + 1, nowPlaying.queueSongs.count)
        nowPlaying.queueSongs.insert(song, at: insertIndex)
        nowPlaying.repairQueueIndex()
        nowPlaying.persistQueueState()
    }

    private func appendToQueue(_ song: SongItem) {
        nowPlaying.queueSongs.append(song)
        nowPlaying.persistQueueState()
    }

    private var artwork: some View {
        GeometryReader { geo in
            let side = min(geo.size.width, geo.size.height)
            ZStack {
                RoundedRectangle(cornerRadius: 22, style: .continuous)
                    .fill(accent.newUIDarken(0.45))
                    .blur(radius: 36)
                    .padding(18)
                NewUIArtwork(url: artworkURL, size: side, radius: 20)
                    .shadow(color: .black.opacity(0.5), radius: 26, y: 16)
                    .scaleEffect(nowPlaying.isPlaying ? 1 : 0.94)
                    .animation(.spring(ratio: 0.8, stiffness: 260), value: nowPlaying.isPlaying)
            }
            .frame(width: geo.size.width, height: geo.size.height)
        }
        .aspectRatio(1, contentMode: .fit)
        .frame(maxWidth: 420)
    }

    private var metadata: some View {
        HStack(alignment: .center, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) {
                Text(nowPlaying.displayTitle.isEmpty ? (song?.title ?? "Not playing") : nowPlaying.displayTitle)
                    .mono(.headlineSmall)
                    .foregroundStyle(Mono.text)
                    .lineLimit(2)
                Text(nowPlaying.displayArtist.isEmpty ? (song?.artists.map(\.name).joined(separator: ", ") ?? "") : nowPlaying.displayArtist)
                    .mono(.bodyLarge)
                    .foregroundStyle(Mono.muted)
                    .lineLimit(1)
            }
            Spacer(minLength: 8)
            if let badge = nowPlaying.losslessFormatLabel ?? nowPlaying.qualityBadgeLabel, !badge.isEmpty {
                Text(badge.uppercased())
                    .mono(.labelSmall)
                    .foregroundStyle(Mono.text.opacity(0.85))
                    .padding(.horizontal, 8)
                    .padding(.vertical, 4)
                    .background(Mono.text.opacity(0.12), in: RoundedRectangle(cornerRadius: 5))
            }
            if let song {
                Button {
                    Task { await likeStore.toggle(song: song) }
                } label: {
                    Image(systemName: likeStore.isLiked(videoId: song.videoId) ? "heart.fill" : "heart")
                        .font(.system(size: 19, weight: .semibold))
                        .foregroundStyle(likeStore.isLiked(videoId: song.videoId) ? Color(hex: 0xFF4D6D) : Mono.text)
                        .frame(width: 40, height: 40)
                        .contentShape(Rectangle())
                }
                .buttonStyle(PressStyle(scale: 0.88))
                .accessibilityLabel(likeStore.isLiked(videoId: song.videoId) ? "Remove from liked songs" : "Like song")
            }
        }
    }

    private var seekBar: some View {
        VStack(spacing: 4) {
            Slider(
                value: Binding(
                    get: { isSeeking ? seekPosition : min(max(nowPlaying.currentTime, 0), max(nowPlaying.duration, 1)) },
                    set: { seekPosition = $0 }
                ),
                in: 0...max(nowPlaying.duration, 1),
                onEditingChanged: { editing in
                    if editing {
                        seekPosition = nowPlaying.currentTime
                        isSeeking = true
                    } else {
                        isSeeking = false
                        player.seek(to: seekPosition)
                    }
                }
            )
            .tint(Mono.text)
            HStack {
                Text(newUIFormatTime(isSeeking ? seekPosition : nowPlaying.currentTime))
                Spacer()
                Text(newUIFormatTime(nowPlaying.duration))
            }
            .mono(.bodySmall)
            .foregroundStyle(Mono.muted)
            .monospacedDigit()
        }
    }

    private var controls: some View {
        HStack(spacing: 0) {
            Button {
                if nowPlaying.isShuffleOn { nowPlaying.disableShuffle() } else { nowPlaying.shuffleQueue() }
            } label: {
                Image(systemName: "shuffle")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(nowPlaying.isShuffleOn ? Mono.text : Mono.muted)
                    .frame(width: 48, height: 48)
            }
            .buttonStyle(PressStyle(scale: 0.86))

            Spacer()

            Button {
                nowPlaying.playPrevious()
            } label: {
                Image(systemName: "backward.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(nowPlaying.hasPrevious ? Mono.text : Mono.faint)
                    .frame(width: 56, height: 56)
            }
            .buttonStyle(PressStyle(scale: 0.86))
            .disabled(!nowPlaying.hasPrevious)

            Spacer()

            Button {
                player.togglePlayPause()
            } label: {
                ZStack {
                    Circle()
                        .fill(Mono.text)
                        .frame(width: 72, height: 72)
                    Image(systemName: nowPlaying.isPlaying ? "pause.fill" : "play.fill")
                        .font(.system(size: 28, weight: .bold))
                        .foregroundStyle(Mono.black)
                        .offset(x: nowPlaying.isPlaying ? 0 : 2)
                }
            }
            .buttonStyle(PressStyle(scale: 0.9))
            .accessibilityLabel(nowPlaying.isPlaying ? "Pause" : "Play")

            Spacer()

            Button {
                nowPlaying.playNext()
            } label: {
                Image(systemName: "forward.fill")
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundStyle(nowPlaying.hasNext ? Mono.text : Mono.faint)
                    .frame(width: 56, height: 56)
            }
            .buttonStyle(PressStyle(scale: 0.86))
            .disabled(!nowPlaying.hasNext)

            Spacer()

            Button {
                nowPlaying.isRepeatOn.toggle()
                nowPlaying.persistQueueState()
            } label: {
                Image(systemName: "repeat")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(nowPlaying.isRepeatOn ? Mono.text : Mono.muted)
                    .frame(width: 48, height: 48)
            }
            .buttonStyle(PressStyle(scale: 0.86))
        }
    }

    private var bottomBar: some View {
        HStack(spacing: 12) {
            Image(systemName: "speaker.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Mono.faint)
            PlayerVolumeSlider()
                .frame(height: 28)
            Image(systemName: "speaker.wave.3.fill")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(Mono.faint)
        }
        .padding(.top, 2)
    }
}

private struct SleepOption: Identifiable, Hashable {
    let minutes: Int
    var id: Int { minutes }
    var title: String { minutes == 60 ? "1 hour" : "\(minutes) minutes" }
}

struct NewUIQueueSheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var nowPlaying = NowPlaying.shared
    @State private var editMode: EditMode = .inactive

    private var song: SongItem? {
        let queue = nowPlaying.queueSongs
        return queue.indices.contains(nowPlaying.queueIndex) ? queue[nowPlaying.queueIndex] : nil
    }

    private var upcomingItems: [(offset: Int, song: SongItem)] {
        let start = nowPlaying.queueIndex + 1
        guard nowPlaying.queueSongs.indices.contains(start) else { return [] }
        return (start..<nowPlaying.queueSongs.count).map { ($0, nowPlaying.queueSongs[$0]) }
    }

    var body: some View {
        ZStack {
            Mono.black.ignoresSafeArea()
            VStack(spacing: 0) {
                header
                if nowPlaying.queueSongs.isEmpty {
                    NewUIMessageState(icon: "music.note.list", title: "Queue is empty", message: "Play a song to start a queue.")
                    Spacer()
                } else {
                    queueList
                }
            }
        }
        .onDisappear { editMode = .inactive }
    }

    private var header: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Up next")
                    .mono(.headlineSmall)
                    .foregroundStyle(Mono.text)
                Text(subtitle)
                    .mono(.bodySmall)
                    .foregroundStyle(Mono.muted)
            }
            Spacer(minLength: 8)
            if !upcomingItems.isEmpty {
                Button(editMode.isEditing ? "Done" : "Edit") {
                    withAnimation(.spring(ratio: 0.85, stiffness: 420)) {
                        editMode = editMode.isEditing ? .inactive : .active
                    }
                }
                .mono(.labelLarge)
                .foregroundStyle(Mono.text)
                .padding(.horizontal, 8)
                .frame(height: 44)
            }
            Menu {
                Menu("Sleep Timer") {
                    Button("15 minutes") { nowPlaying.scheduleSleepTimer(minutes: 15) }
                    Button("30 minutes") { nowPlaying.scheduleSleepTimer(minutes: 30) }
                    Button("45 minutes") { nowPlaying.scheduleSleepTimer(minutes: 45) }
                    Button("1 hour") { nowPlaying.scheduleSleepTimer(minutes: 60) }
                    if nowPlaying.sleepTimerEndsAt != nil {
                        Divider()
                        Button("Turn Off", role: .destructive) { nowPlaying.cancelSleepTimer() }
                    }
                }
                if !upcomingItems.isEmpty {
                    Divider()
                    Button("Clear Up Next", role: .destructive) {
                        clearUpNext()
                    }
                }
            } label: {
                Image(systemName: nowPlaying.sleepTimerEndsAt != nil ? "moon.fill" : "ellipsis.circle")
                    .font(.system(size: 19, weight: .semibold))
                    .foregroundStyle(Mono.text)
                    .frame(width: 44, height: 44)
                    .contentShape(Rectangle())
            }
            .accessibilityLabel("Queue options")
            NewUIIconButton(icon: "xmark", size: 16) { dismiss() }
                .accessibilityLabel("Close queue")
        }
        .padding(.leading, 20)
        .padding(.trailing, 8)
        .padding(.top, 18)
        .padding(.bottom, 6)
    }

    private var subtitle: String {
        var parts = [newUIPlural(max(nowPlaying.queueSongs.count - nowPlaying.queueIndex - 1, 0), "track")]
        if let ends = nowPlaying.sleepTimerEndsAt {
            parts.append("sleep at \(shortTime(ends))")
        }
        return parts.joined(separator: " · ")
    }

    private func shortTime(_ date: Date) -> String {
        let formatter = DateFormatter()
        formatter.dateStyle = .none
        formatter.timeStyle = .short
        return formatter.string(from: date)
    }

    private var queueList: some View {
        List {
            if let song {
                Section {
                    row(song: song, index: nil, isCurrent: true, onTap: { dismiss() })
                } header: {
                    sectionHeader("Now playing")
                }
            }
            let upcoming = upcomingItems
            if !upcoming.isEmpty {
                Section {
                    ForEach(upcoming, id: \.offset) { item in
                        row(song: item.song, index: nil, isCurrent: false, onTap: {
                            nowPlaying.queueIndex = item.offset
                            nowPlaying.playCurrentSong(logContext: "NewUI queue")
                        })
                        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
                            Button(role: .destructive) {
                                withAnimation(.spring(ratio: 0.85, stiffness: 420)) {
                                    removeSong(at: item.offset)
                                }
                            } label: {
                                Label("Remove", systemImage: "trash")
                            }
                        }
                    }
                    .onMove { source, destination in
                        let start = nowPlaying.queueIndex + 1
                        let mapped = IndexSet(source.map { $0 + start })
                        nowPlaying.moveQueueSongs(from: mapped, to: destination + start)
                    }
                    .onDelete { offsets in
                        let start = nowPlaying.queueIndex + 1
                        for offset in offsets.sorted(by: >) {
                            removeSong(at: start + offset)
                        }
                    }
                } header: {
                    sectionHeader("Next")
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .environment(\.editMode, $editMode)
    }

    private func sectionHeader(_ title: String) -> some View {
        Text(title)
            .mono(.labelSmall)
            .foregroundStyle(Mono.faint)
            .textCase(nil)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 20)
            .padding(.top, 8)
            .padding(.bottom, 2)
            .listRowInsets(EdgeInsets())
            .listRowBackground(Mono.black)
    }

    private func row(song: SongItem, index: Int?, isCurrent: Bool, onTap: @escaping () -> Void) -> some View {
        NewUITrackRow(
            song: song,
            index: index,
            isCurrent: isCurrent,
            isPlaying: nowPlaying.isPlaying,
            onTap: onTap
        )
        .listRowInsets(EdgeInsets())
        .listRowBackground(Mono.black)
        .listRowSeparator(.hidden)
    }

    private func removeSong(at index: Int) {
        guard nowPlaying.queueSongs.indices.contains(index) else { return }
        let wasCurrent = index == nowPlaying.queueIndex
        let removedVideoId = nowPlaying.queueSongs[index].videoId
        nowPlaying.queueSongs.remove(at: index)
        if wasCurrent {
            if nowPlaying.queueSongs.isEmpty {
                nowPlaying.queueIndex = 0
                nowPlaying.isPlaying = false
                nowPlaying.persistQueueState()
                Task { @MainActor in PlayerController.shared.setPaused(true) }
                return
            }
            let nextIndex = min(index, nowPlaying.queueSongs.count - 1)
            nowPlaying.queueIndex = nextIndex
            nowPlaying.playCurrentSong(logContext: "queueRemove")
        } else {
            nowPlaying.repairQueueIndex()
        }
        nowPlaying.persistQueueState()
        if !wasCurrent && removedVideoId == nowPlaying.videoId {
            nowPlaying.repairQueueIndex()
        }
        if upcomingItems.isEmpty { editMode = .inactive }
    }

    private func clearUpNext() {
        guard !upcomingItems.isEmpty else { return }
        let start = nowPlaying.queueIndex + 1
        nowPlaying.queueSongs.removeSubrange(start..<nowPlaying.queueSongs.count)
        nowPlaying.repairQueueIndex()
        nowPlaying.persistQueueState()
        editMode = .inactive
    }
}
