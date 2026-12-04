//
//  PersonalizationService.swift
//  Apollo
//
//  Created by 686udjie on 01/07/2026.
//

@preconcurrency import ApolloTube
import Foundation

actor PersonalizationService {
    nonisolated static let shared = PersonalizationService()
    private let db = DatabaseService.shared
    private let innerTube = InnerTubeClient.apolloShared

    private var enrichmentTasks: [Task<Void, Never>] = []

    // MARK: - Phase 1: Local sections (fast, load immediately)

    func buildQuickPicks(limit: Int = 12) async -> HomeSection {
        guard let songs = try? await db.fetchLikedSongs(), !songs.isEmpty else {
            return .quickPicks(items: [])
        }
        let picked = songs.shuffled().prefix(max(limit, 1))
        let initialItems = picked.toSongItems().map(YTItem.song)
        let section = HomeSection.quickPicks(items: Array(initialItems))
        let task = Task { [weak self] in
            guard let self else { return }
            await self.enrichLikedSongs(songs: Array(picked))
        }
        recordEnrichment(task)
        return section
    }

    func buildKeepListening() async -> HomeSection {
        var items: [YTItem] = []
        var recentSongs: [SongEntity] = []

        if let fetched = try? await db.fetchRecentSongs(days: 30, limit: 6) {
            recentSongs = fetched
            for song in fetched where items.count < 8 {
                items.append(.song(SongItem(entity: song)))
            }
        }

        if let albums = try? await db.fetchAlbums(limit: 4) {
            for album in albums where items.count < 12 {
                items.append(.album(AlbumItem(entity: album)))
            }
        }

        if let artists = try? await db.fetchArtists(limit: 4) {
            for artist in artists where items.count < 16 {
                items.append(.artist(ArtistItem(entity: artist)))
            }
        }

        let section = HomeSection.keepListening(items: items)
        let task = Task { [weak self] in
            guard let self else { return }
            await self.enrichLikedSongs(songs: recentSongs)
        }
        recordEnrichment(task)
        return section
    }

    private func needsTitleRepair(_ entity: SongEntity) -> Bool {
        let trimmed = entity.title.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty || trimmed == entity.id || trimmed == "Unknown"
    }

    private func enrichLikedSongs(songs: [SongEntity]) async {
        var didEnrich = false
        for entity in songs where needsTitleRepair(entity) {
            guard let metadata = try? await fetchSongMetadata(videoId: entity.id),
                  !metadata.title.isEmpty else { continue }
            var patched = entity
            if patched.title == patched.id || patched.title == "Unknown" {
                patched.title = ""
            }
            let enriched = SongEntity(sync: SyncSong.merging(patched.toSync(), with: metadata))
            try? await db.save(enriched)
            didEnrich = true
        }
        if didEnrich {
            await MainActor.run {
                NotificationCenter.default.post(name: .personalizationDataUpdated, object: nil)
            }
        }
    }

    func buildForgottenFavorites() async -> HomeSection {
        guard let songs = try? await db.fetchForgottenFavorites(days: 60, limit: 10), !songs.isEmpty else {
            return .forgottenFavorites(items: [])
        }
        let initialItems = songs.toSongItems().map(YTItem.song)
        let section = HomeSection.forgottenFavorites(items: initialItems)
        let task = Task { [weak self] in
            guard let self else { return }
            await self.enrichForgottenFavorites()
        }
        recordEnrichment(task)
        return section
    }

    private func enrichForgottenFavorites() async {
        guard let songs = try? await db.fetchForgottenFavorites(days: 60, limit: 10) else { return }
        let toEnrich = songs.filter(needsTitleRepair).prefix(3)
        guard !toEnrich.isEmpty else { return }
        var didEnrich = false
        for entity in toEnrich {
            guard let metadata = try? await fetchSongMetadata(videoId: entity.id),
                  !metadata.title.isEmpty else { continue }
            var patched = entity
            if patched.title == patched.id || patched.title == "Unknown" {
                patched.title = ""
            }
            let enriched = SongEntity(sync: SyncSong.merging(patched.toSync(), with: metadata))
            try? await db.save(enriched)
            didEnrich = true
        }
        if didEnrich {
            await MainActor.run {
                NotificationCenter.default.post(name: .personalizationDataUpdated, object: nil)
            }
        }
    }

    // MARK: - Phase 2: API-based sections (load in background)

    func buildAccountPlaylists() async -> HomeSection {
        guard await isLoggedIn() else { return .accountPlaylists(items: []) }
        do {
            let json = try await innerTube.browse(browseId: "FEmusic_liked_playlists").value
            let playlists = LibraryBrowseParser.parsePlaylists(from: json)
            let items = playlists.map {
                YTItem.playlist(PlaylistItem(
                    id: $0.browseId, title: $0.title,
                    author: nil, thumbnailUrl: $0.thumbnailUrl,
                    songCount: $0.songCount
                ))
            }
            return .accountPlaylists(items: items)
        } catch {
            return .accountPlaylists(items: [])
        }
    }

    func buildDailyDiscover() async -> HomeSection {
        guard await isLoggedIn() else { return .dailyDiscover(items: []) }
        guard let likedSongs = try? await db.fetchLikedSongs(), !likedSongs.isEmpty else {
            return .dailyDiscover(items: [])
        }

        // Songs close to several liked songs at once rise; blocks, the
        // memory against repetition and variety rules come from the engine.
        let seeds = likedSongs.shuffled().prefix(3).map { SongItem(entity: $0) }
        let discovered = await Brain.recommend(.dailyDiscover, seeds: seeds)
        return .dailyDiscover(items: discovered.map { YTItem.song($0) })
    }

    func buildSimilarRecommendations() async -> [HomeSection] {
        guard await isLoggedIn() else { return [] }
        guard let topArtists = try? await db.fetchArtists(limit: 3), !topArtists.isEmpty else {
            return []
        }

        var sections: [HomeSection] = []
        for artist in topArtists.prefix(3) {
            guard sections.count < 3 else { break }
            guard let related = try? await innerTube.browse(browseId: artist.id).value,
                  let items = parseRelatedItems(from: related), !items.isEmpty else { continue }
            let title = String(
                format: NSLocalizedString("Similar to %@", comment: "Similar artist section title"),
                artist.name
            )
            sections.append(.similarRecommendation(items: items, title: title))
        }
        return sections
    }

    func buildFromTheCommunity() async -> HomeSection {
        guard await isLoggedIn() else { return .fromTheCommunity(items: []) }
        guard let topArtists = try? await db.fetchArtists(limit: 3), !topArtists.isEmpty else {
            return .fromTheCommunity(items: [])
        }

        var seenIds = Set<String>()
        var communityPlaylists: [YTItem] = []

        for artist in topArtists {
            guard communityPlaylists.count < 5 else { break }
            guard let json = try? await innerTube.browse(browseId: artist.id).value else { continue }
            let playlists = LibraryBrowseParser.extractCommunityPlaylists(from: json)
            for playlist in playlists {
                let pid = LibraryBrowseParser.normalizePlaylistId(playlist.browseId)
                guard !seenIds.contains(pid) else { continue }
                seenIds.insert(pid)
                communityPlaylists.append(.playlist(PlaylistItem(
                    id: pid, title: playlist.title,
                    author: nil, thumbnailUrl: playlist.thumbnailUrl,
                    songCount: playlist.songCount
                )))
                if communityPlaylists.count >= 5 { break }
            }
        }

        return .fromTheCommunity(items: communityPlaylists)
    }

    // MARK: - Helpers

    /// Tracks a background enrichment task so `drainEnrichments()` can
    /// wait for it to complete.
    private func recordEnrichment(_ task: Task<Void, Never>) {
        enrichmentTasks.append(task)
        Task { [weak self] in
            await task.value
            await self?.removeEnrichment(task)
        }
    }

    private func removeEnrichment(_ task: Task<Void, Never>) {
        enrichmentTasks.removeAll { $0 == task }
    }

    /// Awaits all in-flight background enrichment tasks. Use this before
    /// re-reading derived state so the next query sees freshly-saved data.
    func drainEnrichments() async {
        let tasks = enrichmentTasks
        for task in tasks { await task.value }
    }

    private func fetchSongMetadata(videoId: String) async throws -> SongMetadata? {
        let json: [String: Any]
        do {
            json = try await innerTube.player(videoId: videoId).value
        } catch {
            return nil
        }
        guard let videoDetails = json["videoDetails"] as? [String: Any] else { return nil }
        let title = videoDetails["title"] as? String ?? ""
        let author = videoDetails["author"] as? String
        let lengthSeconds = videoDetails["lengthSeconds"] as? String
        let duration = lengthSeconds.flatMap { Int($0) } ?? 0
        var thumbnailUrl: String?
        if let thumbs = videoDetails["thumbnail"] as? [String: Any],
           let list = thumbs["thumbnails"] as? [[String: Any]] {
            thumbnailUrl = list.last?["url"] as? String
        }
        guard !title.isEmpty else { return nil }
        return SongMetadata(title: title, artistName: author, thumbnailUrl: thumbnailUrl, duration: duration, albumName: nil)
    }

    private func isLoggedIn() async -> Bool {
        let store = CookieStore()
        return await store.isLoggedIn()
    }

    private func parseRelatedItems(from json: [String: Any]) -> [YTItem]? {
        guard let sections = BrowseLens.browseSections(json) else { return nil }

        var items: [YTItem] = []
        for section in sections {
            guard let shelf = section["musicShelfRenderer"] as? [String: Any],
                  let contents = shelf["contents"] as? [[String: Any]] else { continue }
            for entry in contents {
                if items.count >= 10 { break }
                if let renderer = entry["musicResponsiveListItemRenderer"] as? [String: Any] {
                    if let song = SongItem.from(renderer) {
                        items.append(.song(song))
                    }
                }
            }
        }
        return items.isEmpty ? nil : items
    }
}
