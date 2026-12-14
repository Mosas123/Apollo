#!/usr/bin/env python3
"""D1.9 branch inventory, offline. Candidate matches, not semantic proof."""
import re
import subprocess
from pathlib import Path

BASE = "e86ea446f801f5a1e7ab4af5fabf1676a127fd81"
PATTERNS = {
    "provider": r"\bSpotify(?:CatalogProvider|HomeService|DetailService|CatalogMapper|AudioResolver|AnonymousSession|PathfinderClient|StationSource|TOTP)\b",
    "identity": r"SpotifyCatalogID|spotify:|forSpotifyTrackID|spotify_id|spotifyID",
    "source": r"\bCatalogSource\b|case\s+\.spotify\b|switch\s+[^\n]*(?:source|Source)",
}
ANCHORS = {
    "Apollo/Search/SearchViewModel.swift": ("SpotifyCatalogProvider", "SpotifyCatalogMapper"),
    "Apollo/Home/HomeViewModel.swift": ("SpotifyHomeService",),
    "Apollo/Explore/ExploreViewModel.swift": ("SpotifyHomeService", "SpotifyCatalogMapper"),
    "Apollo/Audio/PlaybackManager.swift": ("SpotifyCatalogID", "SpotifyAudioResolver"),
    "Apollo/Services/DownloadManager.swift": ("SpotifyAudioResolver",),
    "Apollo/Core/LibrarySync/PlaylistImportService.swift": ("SpotifyCatalogID",),
    "Apollo/Detail/AlbumDetailView.swift": ("SpotifyDetailService",),
    "Apollo/Detail/ArtistDetailView.swift": ("SpotifyDetailService",),
    "Apollo/Detail/PlaylistDetailView.swift": ("SpotifyDetailService",),
    "Apollo/Radio/RadioPoolBuilder.swift": ("SpotifyCatalogProvider",),
}

def git(*args):
    return subprocess.check_output(["git", *args])

def main():
    files = [p for p in git("ls-files", "-z", "--", "Apollo").decode().split("\0") if p.endswith(".swift")]
    assert files, "missing Apollo Swift source"
    count = {k: 0 for k in PATTERNS}
    for file in sorted(files):
        data = Path(file).read_text(encoding="utf-8")
        for line_no, line in enumerate(data.splitlines(), 1):
            tags = [k for k, pattern in PATTERNS.items() if re.search(pattern, line)]
            if tags:
                for tag in tags:
                    count[tag] += 1
                print(f"{file}:{line_no} [{','.join(tags)}] {line.strip()[:240]}")
    for file, needles in ANCHORS.items():
        source = Path(file).read_text(encoding="utf-8")
        for needle in needles:
            assert needle in source, f"anchor changed: {file}: {needle}"
    print(f"Scanned {len(files)} tracked Apollo Swift files; candidate line counts: {count}")
    print(f"PASS {len(ANCHORS)} known integration anchors")
    changed = git("diff", "--name-only", "-z", BASE, "HEAD").decode().split("\0")
    allowed = (
        "scripts/deezer", "docs/DEEZER_", ".github/workflows/deezer-",
    )
    integration_files = {
        "Apollo/Catalog/Deezer/DeezerCataloguePolicy.swift",
        "Apollo/Catalog/Deezer/DeezerCatalogueCore.swift",
        "Apollo/Catalog/Deezer/DeezerAdvancedSearch.swift",
        "Apollo/Catalog/Deezer/DeezerDiscovery.swift",
        "Apollo/Catalog/Deezer/DeezerApolloSearchAdapter.swift",
        "Apollo/Catalog/Deezer/DeezerRecordingEvidence.swift",
        "Apollo/Catalog/CatalogueCarrierMatching.swift",
        "Apollo/Catalog/CatalogueAddonShortlist.swift",
        "Apollo/Catalog/CatalogueAddonResolution.swift",
        "Apollo/Catalog/CatalogueAddonCorroboration.swift",
        "Apollo/Catalog/Deezer/DeezerPlaybackBoundary.swift",
        "Apollo/Catalog/Deezer/DeezerCarrierHandoff.swift",
        "Apollo/Catalog/Deezer/DeezerLibraryIdentity.swift",
        "Apollo/Catalog/Deezer/DeezerLibraryReferences.swift",
        "Apollo/Catalog/Deezer/DeezerLibrarySnapshot.swift",
        "Apollo/Catalog/Deezer/DeezerScreenComposition.swift",
        "Apollo/Catalog/Deezer/DeezerDetailComposition.swift",
        "Apollo/Catalog/Deezer/DeezerNavigation.swift",
        "Apollo/Catalog/Deezer/DeezerNativeTransport.swift",
        "Apollo/Catalog/Deezer/DeezerRecommendations.swift",
        "Apollo/Catalog/Deezer/DeezerProgressiveDiscovery.swift",
        "Apollo/Catalog/Deezer/DeezerLibraryTransactions.swift",
        "Apollo/Catalog/Deezer/DeezerLibraryDatabase.swift",
        "Apollo/Catalog/Deezer/DeezerLibraryExport.swift",
        "Apollo/Detail/AlbumDetailView.swift",
        "Apollo/Detail/ArtistDetailView.swift",
        "Apollo/Detail/PlaylistDetailView.swift",
        "Apollo/Detail/PodcastDetailView.swift",
        "Apollo/Explore/ExploreViewModel.swift",
        "Apollo/Explore/ExploreView.swift",
        "Apollo/Home/HomeViewModel.swift",
        "Apollo/Home/HomeScreenView.swift",
        "Apollo/Search/SearchViewModel.swift",
        "Apollo/Search/SearchView.swift",
        "Apollo/Detail/DetailRoute.swift",
        "Apollo/Components/AlbumContextMenu.swift",
        "Apollo/Networking/Models/YTItem.swift",
        "Apollo/Audio/PlaybackManager.swift",
        "Apollo/Services/DownloadManager.swift",
        "Apollo/Catalog/Deezer/DeezerCatalogueUIMapper.swift",
        "Apollo/Catalog/CatalogModels.swift",
    }
    unexpected = [p for p in changed if p and not p.startswith(allowed) and p not in integration_files]
    assert not unexpected, f"Unexpected changed paths since S5 base: {unexpected}"
    guard_only = {
        "Apollo/Audio/PlaybackManager.swift": [
            ("            guard !DeezerPlaybackBoundary.blocksLegacyPlayback(playbackID: song.videoId, catalogueID: song.catalogID) else { continue }\n", 1),
            ("        guard !DeezerPlaybackBoundary.blocksLegacyPlayback(playbackID: song.videoId, catalogueID: song.catalogID) else { return nil }\n", 2),
            ("        guard !DeezerPlaybackBoundary.blocksLegacyPlayback(playbackID: videoId) else { throw MusicCatalogError.unavailableTrack }\n", 3),
            ("        guard !DeezerPlaybackBoundary.blocksLegacyPlayback(playbackID: videoId, catalogueID: song?.catalogID),\n              !DeezerPlaybackBoundary.reserves(song?.videoId) else { throw MusicCatalogError.unavailableTrack }\n", 1),
        ],
        "Apollo/Services/DownloadManager.swift": [("        guard !DeezerPlaybackBoundary.blocksLegacyPlayback(playbackID: inputSong.videoId, catalogueID: inputSong.catalogID) else {\n            Log.downloadManager.error(\"Deezer catalogue playback is not enabled\")\n            return\n        }\n", 1)],
    }
    guard_only.update({
        "Apollo/Detail/AlbumDetailView.swift": [
            ("        if DeezerPlaybackBoundary.reserves(browseId) {\n            album = nil\n            error = CatalogError.unsupported\n            isLoading = false\n            return\n        }\n\n", 1),
        ],
        "Apollo/Detail/ArtistDetailView.swift": [
            ("        if DeezerPlaybackBoundary.reserves(browseId) {\n            artist = nil\n            error = CatalogError.unsupported\n            isLoading = false\n            return\n        }\n\n", 1),
        ],
        "Apollo/Detail/PlaylistDetailView.swift": [
            ("        if DeezerPlaybackBoundary.reserves(playlistId) {\n            playlist = nil\n            error = CatalogError.unsupported\n            isLoading = false\n            return\n        }\n\n", 1),
        ],
        "Apollo/Detail/PodcastDetailView.swift": [
            ("        if DeezerPlaybackBoundary.reserves(browseId) {\n            podcast = nil\n            error = CatalogError.unsupported\n            isLoading = false\n            return\n        }\n\n", 1),
        ],
        "Apollo/Explore/ExploreViewModel.swift": [
            ("    // Explicit dependency for experimental composition; ordinary app callers\n    // still construct the unchanged legacy path. No live factory here.\n    private let deezerDiscovery: DeezerProgressiveDiscovery?\n    private var deezerLoading = false\n\n    init(deezerDiscovery: DeezerProgressiveDiscovery? = nil) {\n        self.deezerDiscovery = deezerDiscovery\n    }\n\n", 1),
            ("        if let deezerDiscovery {\n            await fetchDeezer(deezerDiscovery)\n            return\n        }\n", 1),
            ("    /// Serialize refreshes in this path; the shared catalogue intentionally\n    /// rejects duplicate in-flight requests. Keep completed shelves on error.\n    private func fetchDeezer(_ discovery: DeezerProgressiveDiscovery) async {\n        guard !deezerLoading, !Task.isCancelled else { return }\n        deezerLoading = true\n        defer { deezerLoading = false }\n        phase = .loading\n        error = nil\n        sections = []\n        hasLoaded = false\n        do {\n            try await discovery.load(editorialID: 0, asOf: Date()) { update in\n                guard !Task.isCancelled else { return }\n                switch update {\n                case .shelf(_, let shelf):\n                    guard !shelf.items.isEmpty else { return }\n                    sections.append(ExploreSection(title: shelf.title,\n                        kind: shelf.isSongsOnly ? .rows : .cards,\n                        items: shelf.items, moods: []))\n                case .genres(let moods):\n                    guard !moods.isEmpty else { return }\n                    sections.append(ExploreSection(title: \"Genres\", kind: .moods,\n                        items: [], moods: moods))\n                }\n                phase = .loaded\n            }\n            try Task.checkCancellation()\n            phase = sections.isEmpty ? .empty : .loaded\n            hasLoaded = true\n        } catch is CancellationError {\n            phase = sections.isEmpty ? .idle : .loaded\n        } catch {\n            self.error = error\n            phase = sections.isEmpty ? .failed : .loaded\n        }\n    }\n\n", 1),
            ("        guard !DeezerPlaybackBoundary.reserves(mood.params) else { return [] }\n", 1),
        ],
        "Apollo/Explore/ExploreView.swift": [
            ("    init(deezerDiscovery: DeezerProgressiveDiscovery? = nil) {\n        _viewModel = State(initialValue: ExploreViewModel(deezerDiscovery: deezerDiscovery))\n    }\n\n", 1),
            ("            if viewModel.error != nil {\n                Text(\"Some Explore sections could not be loaded.\")\n                    .font(.footnote)\n                    .foregroundStyle(.secondary)\n                    .padding(.horizontal)\n            }\n", 1),
        ],
        "Apollo/Detail/DetailRoute.swift": [
            ("        guard !DeezerNavigation.blocksItem(item) else { return }\n", 1),
        ],
        "Apollo/Components/AlbumContextMenu.swift": [
            ("        guard !DeezerPlaybackBoundary.reserves(album.browseId) else { return [] }\n", 1),
            ("        if DeezerPlaybackBoundary.reserves(album.browseId) {\n            return DeezerNavigation.shareURL(album.browseId, kind: .album)\n        }\n", 1),
        ],
        "Apollo/Networking/Models/YTItem.swift": [
            ("        if DeezerNavigation.blocksSong(self) {\n            return DeezerNavigation.songShareURL(self)?.absoluteString ?? \"\"\n        }\n", 1),
            ("        if DeezerNavigation.blocksItem(self) {\n            switch self {\n            case .song(let song): return DeezerNavigation.songShareURL(song)?.absoluteString\n            case .album(let album): return DeezerNavigation.shareURL(album.browseId, kind: .album)?.absoluteString\n            case .artist(let artist): return DeezerNavigation.shareURL(artist.browseId, kind: .artist)?.absoluteString\n            case .playlist(let playlist): return DeezerNavigation.shareURL(playlist.id, kind: .playlist)?.absoluteString\n            case .podcast, .episode: return nil\n            }\n        }\n", 1),
        ],
    })
    for file, additions in guard_only.items():
        source = Path(file).read_text(encoding="utf-8")
        for addition, count in additions:
            assert source.count(addition) == count, f"Deezer guard changed: {file}"
            source = source.replace(addition, "")
        assert source == git("show", BASE + ":" + file).decode(), f"Non-guard edit since S5: {file}"
    screen_replacements = {
        "Apollo/Home/HomeViewModel.swift": [
            ("    func loadMoreIfNeeded(currentIndex: Int, total: Int) {\n        guard !usesDeezerCatalogue else { return }\n", "    func loadMoreIfNeeded(currentIndex: Int, total: Int) {\n"),
            ("    func toggleChip(_ chip: HomePage.Chip?) {\n        guard !usesDeezerCatalogue else { return }\n", "    func toggleChip(_ chip: HomePage.Chip?) {\n"),
            ("    // Read local display rows without launching legacy remote enrichment.\n    private func storeDeezerLocalSections() async {\n        let db = DatabaseService.shared\n        let settings = SettingsStore.shared\n        let liked = settings.showQuickPicks\n            ? (try? await db.fetchLikedSongs()) ?? [] : []\n        let recent = (try? await db.fetchRecentSongs(days: 30, limit: 6)) ?? []\n        let forgotten = (try? await db.fetchForgottenFavorites(days: 60, limit: 10)) ?? []\n        let picks = Array(liked.shuffled().prefix(max(1, settings.topListsLength)))\n        cachedLocalSections = [\n            .quickPicks(items: picks.toSongItems().map(YTItem.song)),\n            .keepListening(items: recent.toSongItems().map(YTItem.song)),\n            .forgottenFavorites(items: forgotten.toSongItems().map(YTItem.song))\n        ].filter { !$0.items.isEmpty }\n    }\n\n    private func loadDeezer(_ discovery: DeezerProgressiveDiscovery) async {\n        guard !deezerLoading, !Task.isCancelled else { return }\n        deezerLoading = true\n        defer { deezerLoading = false; isLoading = false }\n        loadGeneration += 1\n        cleanup.chipTask?.cancel()\n        previousHomePage = nil\n        selectedChip = nil\n        isLoading = true\n        error = nil\n        cachedPhase2Sections = []\n        homePage = HomePage(chips: [], sections: [], continuation: nil)\n        await storeDeezerLocalSections()\n        mergeSections()\n        if !homeSections.isEmpty { isLoading = false }\n        do {\n            try Task.checkCancellation()\n            try await discovery.load(editorialID: 0, includeGenres: false, asOf: Date()) { update in\n                guard !Task.isCancelled else { return }\n                if case .shelf(_, let shelf) = update, !shelf.items.isEmpty {\n                    homePage?.sections.append(shelf)\n                    mergeSections()\n                    if !homeSections.isEmpty { isLoading = false }\n                }\n            }\n            try Task.checkCancellation()\n        } catch is CancellationError {\n            // Keep only completed rows; cancellation is not a provider error.\n        } catch {\n            self.error = error\n        }\n        mergeSections()\n    }\n\n    private func ensureQuickPicksAvailable(generation: Int) async {\n", "    private func ensureQuickPicksAvailable(generation: Int) async {\n"),
            ("    private func load() async {\n        if let deezerDiscovery {\n            await loadDeezer(deezerDiscovery)\n            return\n        }\n", "    private func load() async {\n"),
            ("    func refresh() async {\n        if usesDeezerCatalogue && deezerLoading { return }\n        guard !isRefreshing else { return }", "    func refresh() async {\n        guard !isRefreshing else { return }"),
            ("            guard let self else { return }\n            if self.usesDeezerCatalogue {\n                await self.storeDeezerLocalSections()\n                self.mergeSections()\n                return\n            }\n            let settings", "            guard let self else { return }\n            let settings"),
            ("    private let cleanup = HomeViewModelCleanup()\n\n    // Explicit experimental composition only. No default live client.\n    private var deezerDiscovery: DeezerProgressiveDiscovery?\n    private var deezerLoading = false\n    var usesDeezerCatalogue: Bool { deezerDiscovery != nil }\n\n    convenience init(deezerDiscovery: DeezerProgressiveDiscovery) {\n        self.init()\n        self.deezerDiscovery = deezerDiscovery\n    }\n\n", "    private let cleanup = HomeViewModelCleanup()\n"),
        ],
        "Apollo/Home/HomeScreenView.swift": [
            ("                    if viewModel.usesDeezerCatalogue && viewModel.error != nil {\n                        Text(\"Some Home sections could not be loaded.\")\n                            .font(.footnote)\n                            .foregroundStyle(.secondary)\n                            .padding(.horizontal)\n                    }\n\n                    Text(viewModel.usesDeezerCatalogue ? \"Music metadata from Deezer · Independent audio sources\" : \"Catalogue data from Spotify · Audio by YouTube\")", "                    Text(\"Catalogue data from Spotify · Audio by YouTube\")"),
            ("                    } else if let error = viewModel.error, !viewModel.usesDeezerCatalogue || viewModel.homeSections.isEmpty {\n                        errorView(error)", "                    } else if let error = viewModel.error {\n                        errorView(error)"),
            ("    init(deezerDiscovery: DeezerProgressiveDiscovery? = nil) {\n        _viewModel = State(initialValue: deezerDiscovery.map { HomeViewModel(deezerDiscovery: $0) } ?? HomeViewModel())\n    }\n\n    var body: some View {\n        NavigationStack", "    var body: some View {\n        NavigationStack"),
            ("    @State private var viewModel: HomeViewModel", "    @State private var viewModel = HomeViewModel()"),
        ],
        "Apollo/Search/SearchViewModel.swift": [
            ("    private func cancelTasks() {\n        if usesDeezerCatalogue {\n            deezerRequestID = UUID()\n            isFetching = false\n        }\n", "    private func cancelTasks() {\n"),
            ("        heroSongs = []\n        // Deezer artist rows are ordinary results, not a provider-declared hero.\n        guard !usesDeezerCatalogue else { return }\n        guard let index = results.firstIndex", "        heroSongs = []\n        guard let index = results.firstIndex"),
            ("    private func fetchDeezerResults(for query: String, screen: DeezerScreenComposition) async {\n        guard !Task.isCancelled, query == submittedQuery else { return }\n        let requestID = UUID()\n        deezerRequestID = requestID\n        isFetching = true\n        isFallbackMode = false\n        defer {\n            if deezerRequestID == requestID { isFetching = false }\n        }\n        async let localResults = try? SearchService.shared.localSearch(query: query)\n        do {\n            let sections = try await screen.search(query: query)\n            guard !Task.isCancelled, deezerRequestID == requestID, query == submittedQuery else { return }\n            resultCache[query] = sections\n            cacheOrder.removeAll { $0 == query }\n            cacheOrder.append(query)\n            if cacheOrder.count > 20 {\n                resultCache.removeValue(forKey: cacheOrder.removeFirst())\n            }\n            results = sections\n            error = nil\n        } catch {\n            guard !Task.isCancelled, deezerRequestID == requestID, query == submittedQuery else { return }\n            self.error = error\n        }\n        let local = await localResults\n        guard !Task.isCancelled, deezerRequestID == requestID, query == submittedQuery else { return }\n        if let local {\n            localSongs = local.songs\n            localArtists = local.artists\n            localAlbums = local.albums\n            localPlaylists = local.playlists\n        }\n        // A real local match remains accessible even when the remote music\n        // catalogue is unavailable. It is not an alternate remote catalogue.\n        let hasLocal = !localSongs.isEmpty || !localArtists.isEmpty ||\n            !localAlbums.isEmpty || !localPlaylists.isEmpty\n        if results.isEmpty && hasLocal {\n            isShowingLibrary = true\n            phase = .results\n        } else {\n            updateResultPhase()\n        }\n    }\n\n    /// Music Add-ons (Stremio, read-only): search every enabled addon and map\n", "    /// Music Add-ons (Stremio, read-only): search every enabled addon and map\n"),
            ("    private func fetchResults(for query: String) async {\n        if let deezerScreen {\n            await fetchDeezerResults(for: query, screen: deezerScreen)\n            return\n        }\n", "    private func fetchResults(for query: String) async {\n"),
            ("    private var deezerScreen: DeezerScreenComposition?\n    private var deezerRequestID = UUID()\n    var usesDeezerCatalogue: Bool { deezerScreen != nil }\n\n    convenience init(deezerScreen: DeezerScreenComposition) {\n        self.init()\n        self.deezerScreen = deezerScreen\n    }\n\n    init() {\n        let raw", "    init() {\n        let raw"),
        ],
        "Apollo/Search/SearchView.swift": [
            ("                if viewModel.usesDeezerCatalogue && viewModel.error != nil {\n                    Text(\"Music catalogue unavailable · local or previously loaded results\")\n                        .font(.caption)\n                        .foregroundStyle(.secondary)\n                        .padding(.horizontal, 20)\n                        .padding(.bottom, 8)\n                }\n                if viewModel.isFallbackMode {", "                if viewModel.isFallbackMode {"),
            ("    init(deezerScreen: DeezerScreenComposition? = nil) {\n        _viewModel = State(initialValue: deezerScreen.map { SearchViewModel(deezerScreen: $0) } ?? SearchViewModel())\n    }\n\n    var body: some View {\n        NavigationStack", "    var body: some View {\n        NavigationStack"),
            ("    @State private var viewModel: SearchViewModel", "    @State private var viewModel = SearchViewModel()"),
        ],
    }
    for file, replacements in screen_replacements.items():
        source = Path(file).read_text(encoding="utf-8")
        for after, before in replacements:
            assert source.count(after) == 1, f"Deezer screen dispatch changed: {file}"
            source = source.replace(after, before)
        assert source == git("show", BASE + ":" + file).decode(), f"Non-Deezer edit since S5: {file}"
    print("PASS exact Deezer guards and injected Explore/Home/Search edits; existing base reconstructed")
    print("PASS branch isolation: Deezer labs, docs, workflows, disabled catalogue files and exact Deezer-only additions")
    print("D1.9 inventory PASS; semantic review and production integration still pending")

if __name__ == "__main__":
    main()
