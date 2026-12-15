#!/usr/bin/env python3
"""D1.9 branch inventory, offline. Candidate matches, not semantic proof."""
import re
import subprocess
from pathlib import Path

BASE = "e86ea446f801f5a1e7ab4af5fabf1676a127fd81"
# User-approved gapless integration, frozen by exact commit and path.
# Do not broaden the Deezer allowlist or relax guards for subsequent edits.
PRE_GAPLESS = "ca12c7585edc0764e1b8ee19bf24fa089b45910e"
GAPLESS_BASE = "df2443e946a5cf892551c66ed999f14a818abd8e"
GAPLESS_PATHS = {
    "Apollo/Audio/Apolo/ApoloAudioBackend.swift",
    "Apollo/Audio/NowPlaying.swift",
    "Apollo/Audio/PlaybackManager.swift",
    "Apollo/Audio/PlayerController/PlayerController.swift",
}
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
        "Apollo/ApolloApp.swift",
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
    gapless_changed = set(git("diff", "--name-only", "-z", PRE_GAPLESS, GAPLESS_BASE).decode().split("\0")) - {""}
    assert gapless_changed == GAPLESS_PATHS, f"Unexpected approved gapless scope: {gapless_changed}"
    for file in sorted(GAPLESS_PATHS):
        assert Path(file).read_bytes() == git("show", GAPLESS_BASE + ":" + file), f"Gapless file changed after reconciliation: {file}"
    print("PASS four exact user-approved gapless files preserved")
    unexpected = [p for p in changed if p and not p.startswith(allowed) and p not in integration_files and p not in GAPLESS_PATHS]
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
    # Reverse only the new exact read-only screen additions before older checks.
    detail_dispatch = {
        "Apollo/Detail/DetailRoute.swift": [
            [
                "\n\n// An explicitly injected catalogue client is shared with the parent screen.\n// No default factory, account session, playback, downloads or library mutations.\nprivate struct DeezerDetailsKey: EnvironmentKey {\n    static let defaultValue: DeezerDetailComposition? = nil\n}\nextension EnvironmentValues {\n    var deezerDetails: DeezerDetailComposition? {\n        get { self[DeezerDetailsKey.self] }\n        set { self[DeezerDetailsKey.self] = newValue }\n    }\n}\n\nprivate struct DeezerReadOnlyDetailView: View {\n    let target: DeezerDetailTarget\n    let composition: DeezerDetailComposition\n    @State private var page: DeezerDetailPage?\n    @State private var failed = false\n\n    var body: some View {\n        Group {\n            if let page {\n                List {\n                    Text(\"Music metadata only · Playback not enabled\")\n                        .font(.footnote).foregroundStyle(.secondary)\n                    if page.isPartial {\n                        Text(\"Showing the first page of results\")\n                            .font(.footnote).foregroundStyle(.secondary)\n                    }\n                    switch page {\n                    case .album(let p):\n                        if let year = p.value.year { Text(String(year)) }\n                        Section(\"Artists\") {\n                            ForEach(p.value.artists.indices, id: \\.self) { i in\n                                let artist = p.value.artists[i]\n                                if let id = artist.id, DeezerDetailTarget(key: id, kind: .artist) != nil {\n                                    NavigationLink(artist.name, value: DetailRoute.artist(browseId: id))\n                                } else { Text(artist.name) }\n                            }\n                        }\n                        tracks(p.value.songs)\n                    case .playlist(let p):\n                        tracks(p.value.songs)\n                    case .artist(let p):\n                        tracks(p.value.songs)\n                        albums(p.value.albums, title: \"Albums\")\n                        albums(p.value.singles, title: \"Singles\")\n                        Section(\"Related artists\") {\n                            ForEach(p.value.relatedArtists.indices, id: \\.self) { i in\n                                let a = p.value.relatedArtists[i]\n                                NavigationLink(a.name, value: DetailRoute.artist(browseId: a.browseId))\n                            }\n                        }\n                        Section(\"Playlists\") {\n                            ForEach(p.value.playlists.indices, id: \\.self) { i in\n                                let list = p.value.playlists[i]\n                                NavigationLink(list.title, value: DetailRoute.playlist(playlistId: list.id))\n                            }\n                        }\n                    }\n                }\n            } else if failed {\n                ContentUnavailableView(\"Catalogue unavailable\", systemImage: \"exclamationmark.triangle\",\n                                       description: Text(\"Could not load the Deezer metadata.\"))\n            } else {\n                ProgressView()\n            }\n        }\n        .navigationTitle(page?.title ?? \"Deezer\")\n        .task(id: target) {\n            page = nil\n            failed = false\n            do {\n                let loaded = try await composition.load(target)\n                try Task.checkCancellation()\n                page = loaded\n            } catch is CancellationError {\n                // A disappearing or replaced view must not publish stale data.\n            } catch {\n                if !Task.isCancelled { failed = true }\n            }\n        }\n    }\n\n    private func tracks(_ rows: [SongItem]) -> some View {\n        Section(\"Tracks\") {\n            if rows.isEmpty { Text(\"No tracks found\").foregroundStyle(.secondary) }\n            ForEach(rows.indices, id: \\.self) { i in\n                VStack(alignment: .leading) {\n                    Text(rows[i].title)\n                    Text(rows[i].artistNamesDisplay).font(.caption).foregroundStyle(.secondary)\n                }\n            }\n        }\n    }\n\n    private func albums(_ rows: [AlbumItem], title: String) -> some View {\n        Section(title) {\n            ForEach(rows.indices, id: \\.self) { i in\n                let a = rows[i]\n                NavigationLink(a.title, value: DetailRoute.album(browseId: a.browseId))\n            }\n        }\n    }\n}\n",
                ""
            ],
            [
                "        if DeezerNavigation.blocksItem(item) {\n            switch item {\n            case .album(let a) where DeezerDetailTarget(key: a.browseId, kind: .album) != nil:\n                appendRoute(.album(browseId: a.browseId))\n            case .artist(let a) where DeezerDetailTarget(key: a.browseId, kind: .artist) != nil:\n                appendRoute(.artist(browseId: a.browseId))\n            case .playlist(let p) where DeezerDetailTarget(key: p.id, kind: .playlist) != nil:\n                appendRoute(.playlist(playlistId: p.id))\n            default: break\n            }\n            return\n        }\n        switch item {",
                "        guard !DeezerNavigation.blocksItem(item) else { return }\n        switch item {"
            ],
            [
                "    }\n\n    @ViewBuilder\n    private func collection<Legacy: View>(_ key: String, kind: DeezerSearchKind,\n                                           @ViewBuilder legacy: () -> Legacy) -> some View {\n        if DeezerPlaybackBoundary.reserves(key) {\n            if let target = DeezerDetailTarget(key: key, kind: kind), let deezerDetails {\n                DeezerReadOnlyDetailView(target: target, composition: deezerDetails)\n            } else { deezerUnavailable }\n        } else { legacy() }\n    }\n\n    private var deezerUnavailable: some View {\n        ContentUnavailableView(\"Catalogue unavailable\", systemImage: \"music.note\",\n                               description: Text(\"This Deezer destination is not enabled.\"))\n    }\n}\n\nenum AutoPlaylistRoute: Hashable {",
                "    }\n}\n\nenum AutoPlaylistRoute: Hashable {"
            ],
            [
                "    let route: DetailRoute\n    @Environment(\\.deezerDetails) private var deezerDetails\n\n    var body: some View {\n        switch route {\n        case .songDetails(let song):\n            if DeezerNavigation.blocksSong(song) { deezerUnavailable }\n            else { SongDetailsView(song: song) }\n        case .songAlbum(let song):\n            if DeezerNavigation.blocksSong(song) {\n                if let key = song.albumId, DeezerDetailTarget(key: key, kind: .album) != nil {\n                    collection(key, kind: .album) { deezerUnavailable }\n                } else { deezerUnavailable }\n            } else { SongAlbumDestinationView(song: song) }\n        case .songArtist(let song, let name):\n            if DeezerNavigation.blocksSong(song) { deezerUnavailable }\n            else { SongArtistDestinationView(song: song, artistName: name) }\n        case .album(let browseId):\n            collection(browseId, kind: .album) { AlbumDetailView(browseId: browseId) }\n        case .artist(let browseId):\n            collection(browseId, kind: .artist) { ArtistDetailView(browseId: browseId) }\n        case .playlist(let playlistId):\n            collection(playlistId, kind: .playlist) { PlaylistDetailView(playlistId: playlistId) }",
                "    let route: DetailRoute\n\n    var body: some View {\n        switch route {\n        case .songDetails(let song):\n            SongDetailsView(song: song)\n        case .songAlbum(let song):\n            SongAlbumDestinationView(song: song)\n        case .songArtist(let song, let name):\n            SongArtistDestinationView(song: song, artistName: name)\n        case .album(let browseId):\n            AlbumDetailView(browseId: browseId)\n        case .artist(let browseId):\n            ArtistDetailView(browseId: browseId)\n        case .playlist(let playlistId):\n            PlaylistDetailView(playlistId: playlistId)"
            ]
        ],
        "Apollo/Home/HomeScreenView.swift": [
            [
                "                await warmHomeSongs()\n            }\n        }\n        .environment(\\.deezerDetails, deezerDetails)\n    }\n",
                "                await warmHomeSongs()\n            }\n        }\n    }\n"
            ],
            [
                "    private let deezerDetails: DeezerDetailComposition?\n\n    init(deezerDiscovery: DeezerProgressiveDiscovery? = nil) {\n        deezerDetails = deezerDiscovery.map { DeezerDetailComposition(client: $0.client) }\n",
                "    init(deezerDiscovery: DeezerProgressiveDiscovery? = nil) {\n"
            ]
        ],
        "Apollo/Search/SearchView.swift": [
            [
                "                _ = await (preloadArt, warmSongs)\n            }\n        }\n        .environment(\\.deezerDetails, deezerDetails)\n    }\n",
                "                _ = await (preloadArt, warmSongs)\n            }\n        }\n    }\n"
            ],
            [
                "    private let deezerDetails: DeezerDetailComposition?\n\n    init(deezerScreen: DeezerScreenComposition? = nil) {\n        deezerDetails = deezerScreen.map { DeezerDetailComposition(client: $0.client) }\n",
                "    init(deezerScreen: DeezerScreenComposition? = nil) {\n"
            ]
        ],
        "Apollo/Explore/ExploreView.swift": [
            [
                "                await ImagePreloader.shared.preload(urls)\n            }\n        }\n        .environment(\\.deezerDetails, deezerDetails)\n    }\n",
                "                await ImagePreloader.shared.preload(urls)\n            }\n        }\n    }\n"
            ],
            [
                "    private let deezerDetails: DeezerDetailComposition?\n\n    init(deezerDiscovery: DeezerProgressiveDiscovery? = nil) {\n        deezerDetails = deezerDiscovery.map { DeezerDetailComposition(client: $0.client) }\n",
                "    init(deezerDiscovery: DeezerProgressiveDiscovery? = nil) {\n"
            ]
        ]
    }
    def before_detail_dispatch(file):
        source = Path(file).read_text(encoding="utf-8")
        if file == "Apollo/Detail/DetailRoute.swift":
            after = "private struct DeezerReadOnlyDetailView: View {\n    let target: DeezerDetailTarget\n    let composition: DeezerDetailComposition\n    @State private var page: DeezerDetailPage?\n    @State private var failed = false\n    @State private var additionalTracks: [SongItem] = []\n    @State private var nextOffset: Int?\n    @State private var reachedBound = false\n    @State private var moreRequest: UUID?\n    @State private var moreFailed = false\n\n    var body: some View {\n        Group {\n            if let page {\n                List {\n                    Text(\"Music metadata only · Playback not enabled\")\n                        .font(.footnote).foregroundStyle(.secondary)\n                    if case .artist = page, page.isPartial {\n                        Text(\"Showing the first page of artist results\")\n                            .font(.footnote).foregroundStyle(.secondary)\n                    }\n                    switch page {\n                    case .album(let p):\n                        if let year = p.value.year { Text(String(year)) }\n                        Section(\"Artists\") {\n                            ForEach(p.value.artists.indices, id: \\.self) { i in\n                                let artist = p.value.artists[i]\n                                if let id = artist.id, DeezerDetailTarget(key: id, kind: .artist) != nil {\n                                    NavigationLink(artist.name, value: DetailRoute.artist(browseId: id))\n                                } else { Text(artist.name) }\n                            }\n                        }\n                        tracks(p.value.songs + additionalTracks)\n                        continuation\n                    case .playlist(let p):\n                        tracks(p.value.songs + additionalTracks)\n                        continuation\n                    case .artist(let p):\n                        tracks(p.value.songs)\n                        albums(p.value.albums, title: \"Albums\")\n                        albums(p.value.singles, title: \"Singles\")\n                        Section(\"Related artists\") {\n                            ForEach(p.value.relatedArtists.indices, id: \\.self) { i in\n                                let a = p.value.relatedArtists[i]\n                                NavigationLink(a.name, value: DetailRoute.artist(browseId: a.browseId))\n                            }\n                        }\n                        Section(\"Playlists\") {\n                            ForEach(p.value.playlists.indices, id: \\.self) { i in\n                                let list = p.value.playlists[i]\n                                NavigationLink(list.title, value: DetailRoute.playlist(playlistId: list.id))\n                            }\n                        }\n                    }\n                }\n            } else if failed {\n                ContentUnavailableView(\"Catalogue unavailable\", systemImage: \"exclamationmark.triangle\",\n                                       description: Text(\"Could not load the Deezer metadata.\"))\n            } else {\n                ProgressView()\n            }\n        }\n        .navigationTitle(page?.title ?? \"Deezer\")\n        .task(id: target) {\n            page = nil\n            failed = false\n            additionalTracks = []\n            nextOffset = nil\n            reachedBound = false\n            moreRequest = nil\n            moreFailed = false\n            do {\n                let loaded = try await composition.load(target)\n                try Task.checkCancellation()\n                page = loaded\n                switch loaded {\n                case .album(let p): nextOffset = p.nextOffset; reachedBound = p.reachedOffsetBound\n                case .playlist(let p): nextOffset = p.nextOffset; reachedBound = p.reachedOffsetBound\n                case .artist: break\n                }\n            } catch is CancellationError {\n                // A disappearing or replaced view must not publish stale data.\n            } catch {\n                if !Task.isCancelled { failed = true }\n            }\n        }\n        .task(id: moreRequest) {\n            guard let request = moreRequest, let page, let offset = nextOffset else { return }\n            defer { if moreRequest == request { moreRequest = nil } }\n            do {\n                let loaded = try await composition.moreTracks(target,initial:page,offset:offset)\n                try Task.checkCancellation()\n                guard moreRequest == request, nextOffset == offset else { return }\n                additionalTracks.append(contentsOf:loaded.value)\n                nextOffset = loaded.nextOffset\n                reachedBound = loaded.reachedOffsetBound\n            } catch is CancellationError {\n                // Keep the previous pages; a replaced view cannot append.\n            } catch {\n                if !Task.isCancelled && moreRequest == request { moreFailed = true }\n            }\n        }\n    }\n\n    @ViewBuilder\n    private var continuation: some View {\n        if reachedBound {\n            Text(\"Catalogue page limit reached\")\n                .font(.footnote).foregroundStyle(.secondary)\n        } else if nextOffset != nil {\n            if moreFailed {\n                Text(\"Could not load more tracks. Previous results are preserved.\")\n                    .font(.footnote).foregroundStyle(.secondary)\n            }\n            if moreRequest != nil {\n                ProgressView()\n            } else {\n                Button(moreFailed ? \"Retry\" : \"Load more tracks\") {\n                    moreFailed = false\n                    moreRequest = UUID()\n                }\n            }\n        }\n    }\n\n    private func tracks(_ rows: [SongItem]) -> some View {\n        Section(\"Tracks\") {\n            if rows.isEmpty { Text(\"No tracks found\").foregroundStyle(.secondary) }\n            ForEach(rows.indices, id: \\.self) { i in\n                VStack(alignment: .leading) {\n                    Text(rows[i].title)\n                    Text(rows[i].artistNamesDisplay).font(.caption).foregroundStyle(.secondary)\n                }\n            }\n        }\n    }\n\n    private func albums(_ rows: [AlbumItem], title: String) -> some View {\n        Section(title) {\n            ForEach(rows.indices, id: \\.self) { i in\n                let a = rows[i]\n                NavigationLink(a.title, value: DetailRoute.album(browseId: a.browseId))\n            }\n        }\n    }\n}\n"
            before = "private struct DeezerReadOnlyDetailView: View {\n    let target: DeezerDetailTarget\n    let composition: DeezerDetailComposition\n    @State private var page: DeezerDetailPage?\n    @State private var failed = false\n\n    var body: some View {\n        Group {\n            if let page {\n                List {\n                    Text(\"Music metadata only · Playback not enabled\")\n                        .font(.footnote).foregroundStyle(.secondary)\n                    if page.isPartial {\n                        Text(\"Showing the first page of results\")\n                            .font(.footnote).foregroundStyle(.secondary)\n                    }\n                    switch page {\n                    case .album(let p):\n                        if let year = p.value.year { Text(String(year)) }\n                        Section(\"Artists\") {\n                            ForEach(p.value.artists.indices, id: \\.self) { i in\n                                let artist = p.value.artists[i]\n                                if let id = artist.id, DeezerDetailTarget(key: id, kind: .artist) != nil {\n                                    NavigationLink(artist.name, value: DetailRoute.artist(browseId: id))\n                                } else { Text(artist.name) }\n                            }\n                        }\n                        tracks(p.value.songs)\n                    case .playlist(let p):\n                        tracks(p.value.songs)\n                    case .artist(let p):\n                        tracks(p.value.songs)\n                        albums(p.value.albums, title: \"Albums\")\n                        albums(p.value.singles, title: \"Singles\")\n                        Section(\"Related artists\") {\n                            ForEach(p.value.relatedArtists.indices, id: \\.self) { i in\n                                let a = p.value.relatedArtists[i]\n                                NavigationLink(a.name, value: DetailRoute.artist(browseId: a.browseId))\n                            }\n                        }\n                        Section(\"Playlists\") {\n                            ForEach(p.value.playlists.indices, id: \\.self) { i in\n                                let list = p.value.playlists[i]\n                                NavigationLink(list.title, value: DetailRoute.playlist(playlistId: list.id))\n                            }\n                        }\n                    }\n                }\n            } else if failed {\n                ContentUnavailableView(\"Catalogue unavailable\", systemImage: \"exclamationmark.triangle\",\n                                       description: Text(\"Could not load the Deezer metadata.\"))\n            } else {\n                ProgressView()\n            }\n        }\n        .navigationTitle(page?.title ?? \"Deezer\")\n        .task(id: target) {\n            page = nil\n            failed = false\n            do {\n                let loaded = try await composition.load(target)\n                try Task.checkCancellation()\n                page = loaded\n            } catch is CancellationError {\n                // A disappearing or replaced view must not publish stale data.\n            } catch {\n                if !Task.isCancelled { failed = true }\n            }\n        }\n    }\n\n    private func tracks(_ rows: [SongItem]) -> some View {\n        Section(\"Tracks\") {\n            if rows.isEmpty { Text(\"No tracks found\").foregroundStyle(.secondary) }\n            ForEach(rows.indices, id: \\.self) { i in\n                VStack(alignment: .leading) {\n                    Text(rows[i].title)\n                    Text(rows[i].artistNamesDisplay).font(.caption).foregroundStyle(.secondary)\n                }\n            }\n        }\n    }\n\n    private func albums(_ rows: [AlbumItem], title: String) -> some View {\n        Section(title) {\n            ForEach(rows.indices, id: \\.self) { i in\n                let a = rows[i]\n                NavigationLink(a.title, value: DetailRoute.album(browseId: a.browseId))\n            }\n        }\n    }\n}\n"
            assert source.count(after) == 1, "Unexpected Deezer pagination view change"
            source = source.replace(after, before)
        for after, before in detail_dispatch.get(file, []):
            assert source.count(after) == 1, f"Deezer detail dispatch changed: {file}"
            source = source.replace(after, before)
        return source
    for file, additions in guard_only.items():
        source = before_detail_dispatch(file)
        for addition, count in additions:
            assert source.count(addition) == count, f"Deezer guard changed: {file}"
            source = source.replace(addition, "")
        if file in GAPLESS_PATHS:
            # Exact gapless bytes already checked above; all original Deezer
            # guard counts were also checked before this branch.
            continue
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
        source = before_detail_dispatch(file)
        for after, before in replacements:
            assert source.count(after) == 1, f"Deezer screen dispatch changed: {file}"
            source = source.replace(after, before)
        assert source == git("show", BASE + ":" + file).decode(), f"Non-Deezer edit since S5: {file}"
    # Exact simulator smoke root additions only; reconstruct the untouched
    # normal launch. The engine and four pinned gapless files stay frozen.
    smoke_root = Path("Apollo/ApolloApp.swift").read_text()
    for after, before in [
        ("        Log.player.info(\"APP_LOG_SESSION_START build=\\(build)\")\n        if DeezerOwnedEngineSmoke.isRequested { return }\n        configureNuke()", "        Log.player.info(\"APP_LOG_SESSION_START build=\\(build)\")\n        configureNuke()"),
        ("            if DeezerOwnedEngineSmoke.isRequested {\n                DeezerOwnedEngineSmokeView()\n            } else {\n                ContentView()\n                    .preferredColorScheme(settings.preferredColorScheme)\n                    .tint(settings.accentColor)\n                    .environment(settings)\n                    .environment(\\.downloadManager, DownloadManager.shared)\n            }", "            ContentView()\n                .preferredColorScheme(settings.preferredColorScheme)\n                .tint(settings.accentColor)\n                .environment(settings)\n                .environment(\\.downloadManager, DownloadManager.shared)"),
    ]:
        assert smoke_root.count(after) == 1, "Unexpected Deezer simulator launch change"
        smoke_root = smoke_root.replace(after, before)
    assert smoke_root == git("show", BASE + ":Apollo/ApolloApp.swift").decode(), "Non-lab ApolloApp edit"
    print("PASS isolated simulator smoke launch; normal root reconstructed")
    print("PASS exact Deezer guards and injected Explore/Home/Search edits; existing base reconstructed")
    print("PASS branch isolation: Deezer additions and exact pinned user gapless integration")
    print("D1.9 inventory PASS; semantic review and production integration still pending")

if __name__ == "__main__":
    main()
