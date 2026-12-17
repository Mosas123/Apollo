import SwiftUI

struct NewUIDownloadsView: View {
    @ObservedObject private var downloadManager = DownloadManager.shared
    @State private var nowPlaying = NowPlaying.shared
    @State private var showingImporter = false
    @State private var importErrorMessage: String?

    private var songs: [SongItem] {
        downloadManager.tracks.map { SongItem(entity: $0) }
    }

    private var activeDownloads: [(videoId: String, progress: Double)] {
        downloadManager.activeDownloads
    }

    var body: some View {
        Group {
            if !downloadManager.isLoaded {
                NewUILoadingState()
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if songs.isEmpty && activeDownloads.isEmpty {
                emptyState
            } else {
                content
            }
        }
        .background(Mono.black.ignoresSafeArea())
        .navigationTitle("Downloads")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Mono.black, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button {
                    showingImporter = true
                } label: {
                    Image(systemName: "square.and.arrow.down")
                }
                .accessibilityLabel("Import audio from Files")
            }
        }
        .documentImporter(isPresented: $showingImporter, allowsMultipleSelection: true) { urls in
            Task { @MainActor in
                for url in urls {
                    do {
                        try await downloadManager.importLocalAudio(from: url)
                    } catch {
                        importErrorMessage = error.localizedDescription
                        break
                    }
                }
            }
        }
        .alert(
            "Could not import audio",
            isPresented: Binding(
                get: { importErrorMessage != nil },
                set: { if !$0 { importErrorMessage = nil } }
            )
        ) {
            Button("OK", role: .cancel) { importErrorMessage = nil }
        } message: {
            Text(importErrorMessage ?? "")
        }
        .refreshable { await downloadManager.reload() }
        .task {
            if !downloadManager.isLoaded { await downloadManager.reload() }
        }
    }

    private var emptyState: some View {
        NewUIMessageState(
            icon: "arrow.down.circle",
            title: "No downloads yet",
            message: "Save songs for offline listening from the player menu, or import audio from Files.",
            actionTitle: "Import audio from Files"
        ) {
            showingImporter = true
        }
    }

    private var content: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                if !songs.isEmpty {
                    HStack(spacing: 10) {
                        NewUIPillButton(title: "Play", icon: "play.fill", filled: true) {
                            NewUIData.play(songs, index: 0, context: "Downloads")
                        }
                        NewUIPillButton(title: "Shuffle", icon: "shuffle") {
                            NewUIData.playShuffled(songs, context: "Downloads shuffle")
                        }
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 12)
                    .padding(.bottom, 8)
                }

                if !activeDownloads.isEmpty {
                    Text("Downloading")
                        .mono(.labelSmall)
                        .foregroundStyle(Mono.faint)
                        .padding(.horizontal, 20)
                        .padding(.top, 8)
                        .padding(.bottom, 4)
                    ForEach(activeDownloads, id: \.videoId) { item in
                        activeRow(videoId: item.videoId, progress: item.progress)
                    }
                }

                if !songs.isEmpty {
                    if !activeDownloads.isEmpty {
                        Text("On this device")
                            .mono(.labelSmall)
                            .foregroundStyle(Mono.faint)
                            .padding(.horizontal, 20)
                            .padding(.top, 14)
                            .padding(.bottom, 4)
                    }
                    ForEach(Array(songs.enumerated()), id: \.element.videoId) { index, song in
                        NewUITrackRow(
                            song: song,
                            index: nil,
                            isCurrent: nowPlaying.videoId == song.videoId,
                            isPlaying: nowPlaying.isPlaying,
                            removeAction: {
                                Task { await downloadManager.delete(videoId: song.videoId) }
                            },
                            removeIcon: "trash",
                            removeLabel: "Delete download",
                            onTap: { NewUIData.play(songs, index: index, context: "Downloads") }
                        )
                    }
                }
                Color.clear.frame(height: 112)
            }
        }
        .scrollIndicators(.hidden)
    }

    private func activeRow(videoId: String, progress: Double) -> some View {
        let title = nowPlaying.queueSongs.first(where: { $0.videoId == videoId })?.title
        return HStack(spacing: 12) {
            ZStack {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Mono.elevated)
                Image(systemName: "arrow.down.circle")
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(Mono.muted)
            }
            .frame(width: 46, height: 46)
            VStack(alignment: .leading, spacing: 5) {
                Text(title ?? "Preparing track")
                    .mono(.titleSmall)
                    .foregroundStyle(Mono.text)
                    .lineLimit(1)
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Mono.elevated)
                        Capsule()
                            .fill(Mono.text.opacity(0.85))
                            .frame(width: max(4, geo.size.width * CGFloat(min(max(progress, 0), 1))))
                    }
                }
                .frame(height: 3)
            }
            Text("\(Int((min(max(progress, 0), 1) * 100).rounded()))%")
                .mono(.bodySmall)
                .foregroundStyle(Mono.muted)
                .monospacedDigit()
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 8)
    }
}

struct NewUIDownloadAllButton: View {
    let songs: [SongItem]

    @ObservedObject private var downloadManager = DownloadManager.shared
    @State private var showRemoveConfirm = false
    @State private var errorText: String?

    private var completedCount: Int {
        songs.reduce(0) { count, song in
            if case .completed = downloadManager.state(for: song.videoId) { count + 1 } else { count }
        }
    }

    private var activeCount: Int {
        songs.reduce(0) { count, song in
            switch downloadManager.state(for: song.videoId) {
            case .downloading, .preparing: count + 1
            default: count
            }
        }
    }

    var body: some View {
        if songs.isEmpty {
            EmptyView()
        } else if completedCount == songs.count {
            NewUIPillButton(title: "Downloaded", icon: "checkmark.circle.fill") {
                showRemoveConfirm = true
            }
            .confirmationDialog("Remove downloads?", isPresented: $showRemoveConfirm, titleVisibility: .visible) {
                Button("Remove \(songs.count) Downloads", role: .destructive) {
                    Task { await removeAll() }
                }
                Button("Cancel", role: .cancel) {}
            } message: {
                Text("The audio files will be removed from this device. Your library and playlists stay as they are.")
            }
            .alert(
                "Download error",
                isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })
            ) {
                Button("OK", role: .cancel) { errorText = nil }
            } message: {
                Text(errorText ?? "")
            }
        } else {
            NewUIPillButton(
                title: activeCount > 0 ? "Downloading \(completedCount)/\(songs.count)" : "Download",
                icon: activeCount > 0 ? "arrow.down.circle.fill" : "arrow.down.circle"
            ) {
                Task { await downloadRemaining() }
            }
            .disabled(activeCount > 0)
            .alert(
                "Download error",
                isPresented: Binding(get: { errorText != nil }, set: { if !$0 { errorText = nil } })
            ) {
                Button("OK", role: .cancel) { errorText = nil }
            } message: {
                Text(errorText ?? "")
            }
        }
    }

    private func downloadRemaining() async {
        errorText = nil
        let remaining = songs.filter { song in
            if case .completed = downloadManager.state(for: song.videoId) { return false }
            return true
        }
        await downloadManager.downloadAll(remaining)
    }

    private func removeAll() async {
        errorText = nil
        for song in songs where downloadManager.isDownloaded(videoId: song.videoId) {
            await downloadManager.delete(videoId: song.videoId)
        }
    }
}

struct NewUIPlaylistImportView: View {
    @State private var isPickingFile = false
    @State private var isImporting = false
    @State private var summary: PlaylistImportSummary?
    @State private var errorMessage: String?

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 0) {
                Text("Choose a playlist CSV with song title and artist columns. Album, duration and ISRC help identify recordings. The file is read on your device; track metadata is queried against the catalogue.")
                    .mono(.bodyMedium)
                    .foregroundStyle(Mono.muted)
                    .padding(.horizontal, 20)
                    .padding(.top, 14)

                NewUIPillButton(
                    title: isImporting ? "Importing…" : "Choose CSV file",
                    icon: "doc.badge.plus",
                    filled: true
                ) {
                    isPickingFile = true
                }
                .disabled(isImporting)
                .padding(.horizontal, 20)
                .padding(.top, 16)

                if let summary {
                    VStack(alignment: .leading, spacing: 10) {
                        Text("Imported")
                            .mono(.labelSmall)
                            .foregroundStyle(Mono.faint)
                        Text(summary.playlistName)
                            .mono(.titleMedium)
                            .foregroundStyle(Mono.text)
                        HStack(spacing: 16) {
                            Label(newUIPlural(summary.imported, "song"), systemImage: "checkmark.circle.fill")
                                .mono(.bodySmall)
                                .foregroundStyle(Mono.muted)
                            if summary.skipped > 0 {
                                Label("\(summary.skipped) skipped", systemImage: "minus.circle")
                                    .mono(.bodySmall)
                                    .foregroundStyle(Mono.muted)
                            }
                        }
                        NavigationLink(value: NewUIRoute.playlist(summary.playlistID)) {
                            Text("Open playlist")
                                .mono(.labelLarge)
                                .foregroundStyle(Mono.black)
                                .padding(.horizontal, 18)
                                .padding(.vertical, 11)
                                .background(Mono.text, in: Capsule())
                        }
                        .buttonStyle(PressStyle())
                        .padding(.top, 4)
                    }
                    .padding(16)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .background(Mono.raised, in: RoundedRectangle(cornerRadius: 14, style: .continuous))
                    .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).stroke(Mono.line, lineWidth: 0.5))
                    .padding(.horizontal, 20)
                    .padding(.top, 18)
                }

                if let errorMessage {
                    Text(errorMessage)
                        .mono(.bodyMedium)
                        .foregroundStyle(Mono.error)
                        .padding(.horizontal, 20)
                        .padding(.top, 16)
                }
                Color.clear.frame(height: 112)
            }
        }
        .scrollIndicators(.hidden)
        .background(Mono.black.ignoresSafeArea())
        .navigationTitle("Import playlist")
        .navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Mono.black, for: .navigationBar)
        .documentImporter(isPresented: $isPickingFile, allowsMultipleSelection: false) { urls in
            handlePickedURLs(urls)
        }
    }

    private func handlePickedURLs(_ urls: [URL]) {
        guard let url = urls.first else { return }
        let ext = url.pathExtension.lowercased()
        guard ext == "csv" || ext == "txt" || ext == "tsv" || ext.isEmpty else {
            errorMessage = ext == "zip"
                ? "Choose a single playlist CSV file. Unzip the archive first."
                : "Choose a CSV playlist file (.csv or .txt)."
            return
        }
        isImporting = true
        errorMessage = nil
        summary = nil
        Task {
            do {
                let imported = try await PlaylistImportService().importFile(at: url)
                await MainActor.run {
                    summary = imported
                    isImporting = false
                    NewUIData.notifyPlaylistsChanged()
                }
            } catch {
                await MainActor.run {
                    errorMessage = error.localizedDescription
                    isImporting = false
                }
            }
        }
    }
}
