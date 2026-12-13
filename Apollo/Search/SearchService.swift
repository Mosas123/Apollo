//
// SearchService.swift
// Apollo
//
// Created by 686udjie on 30/06/2026.
//

@preconcurrency import ApolloTube
import Foundation
import GRDB

@MainActor
final class SearchService {
    static let shared = SearchService()
    private let innerTube = InnerTubeClient.apolloShared
    private let db = DatabaseService.shared
    func search(query: String, params: String? = nil, client: YouTubeClient = .webRemix) async throws -> [String: Any] {
        // Each caller owns its request. A global "latest search" slot caused
        // podcasts, radio and For You to cancel each other silently.
        try Task.checkCancellation()
        let task = Task { () -> TubeJSON in
            try Task.checkCancellation()
            return try await innerTube.search(query: query, params: params, client: client)
        }
        let result = try await withTaskCancellationHandler {
            try await task.value
        } onCancel: {
            task.cancel()
        }
        try Task.checkCancellation()
        return result.value
    }

    struct LocalSearchResults {
        var songs: [SongEntity] = []
        var artists: [ArtistEntity] = []
        var albums: [AlbumEntity] = []
        var playlists: [PlaylistEntity] = []
    }

    func localSearch(query: String) async throws -> LocalSearchResults {
        let pattern = "%\(query)%"
        let explicitClause = ExplicitContentPolicy.hidesExplicit ? " AND is_explicit = 0" : ""
        async let songs = db.fetchAll(
            SongEntity.self,
            sql: "SELECT * FROM song WHERE (title LIKE ? OR artist_name LIKE ?)\(explicitClause) ORDER BY total_play_time DESC LIMIT 50",
            arguments: [pattern, pattern]
        )
        async let artists = db.fetchAll(ArtistEntity.self, sql: "SELECT * FROM artist WHERE name LIKE ? LIMIT 20", arguments: [pattern])
        async let albums = db.fetchAll(AlbumEntity.self, sql: "SELECT * FROM album WHERE title LIKE ? LIMIT 20", arguments: [pattern])
        async let playlists = db.fetchAll(PlaylistEntity.self, sql: "SELECT * FROM playlist WHERE name LIKE ? LIMIT 20", arguments: [pattern])
        let results = try await LocalSearchResults(songs: songs, artists: artists, albums: albums, playlists: playlists)
        return results
    }
}
