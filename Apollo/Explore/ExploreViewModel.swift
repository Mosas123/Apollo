//
// ExploreViewModel.swift
// Apollo
//
// Created by 686udjie on 11/09/2026.
//

@preconcurrency import ApolloTube
import Foundation
import SwiftUI

/// Drives the Explore tab (`FEmusic_explore`): new releases, charts,
/// moods & genres.
@MainActor
@Observable
final class ExploreViewModel {

    enum Phase {
        case idle
        case loading
        case loaded
        case empty
        case failed
    }

    private(set) var phase: Phase = .idle
    private(set) var sections: [ExploreSection] = []
    private(set) var error: Error?

    private var hasLoaded = false

    // Explicit dependency for experimental composition; ordinary app callers
    // still construct the unchanged legacy path. No live factory here.
    private let deezerDiscovery: DeezerProgressiveDiscovery?
    private var deezerLoading = false

    init(deezerDiscovery: DeezerProgressiveDiscovery? = nil) {
        self.deezerDiscovery = deezerDiscovery
    }

    // MARK: - Loading

    func load() {
        guard !hasLoaded else { return }
        Task { await fetch() }
    }

    func refresh() async {
        await fetch()
    }

    private func fetch() async {
        if let deezerDiscovery {
            await fetchDeezer(deezerDiscovery)
            return
        }
        phase = .loading
        error = nil
        do {
            let spotifySections = try await SpotifyHomeService.shared.sections()
            var mapped: [ExploreSection] = []
            for section in spotifySections {
                let kind: ExploreSection.Kind = section.items.allSatisfy { item in
                    if case .song = item { return true }
                    return false
                } ? .rows : .cards
                mapped.append(
                    ExploreSection(
                        title: section.title,
                        kind: kind,
                        items: section.items,
                        moods: []
                    )
                )
            }
            let appleSections = await CombinedDiscoveryService.appleChartSections()
            mapped.append(contentsOf: appleSections)

            sections = mapped
            phase = sections.isEmpty ? .empty : .loaded
            hasLoaded = phase == .loaded
        } catch {
            Log.explore.error("Explore fetch failed: \(error)")
            self.error = error
            phase = .failed
        }
    }

    /// Serialize refreshes in this path; the shared catalogue intentionally
    /// rejects duplicate in-flight requests. Keep completed shelves on error.
    private func fetchDeezer(_ discovery: DeezerProgressiveDiscovery) async {
        guard !deezerLoading, !Task.isCancelled else { return }
        deezerLoading = true
        defer { deezerLoading = false }
        phase = .loading
        error = nil
        sections = []
        hasLoaded = false
        do {
            try await discovery.load(editorialID: 0, asOf: Date()) { update in
                guard !Task.isCancelled else { return }
                switch update {
                case .shelf(_, let shelf):
                    guard !shelf.items.isEmpty else { return }
                    sections.append(ExploreSection(title: shelf.title,
                        kind: shelf.isSongsOnly ? .rows : .cards,
                        items: shelf.items, moods: []))
                case .genres(let moods):
                    guard !moods.isEmpty else { return }
                    sections.append(ExploreSection(title: "Genres", kind: .moods,
                        items: [], moods: moods))
                }
                phase = .loaded
            }
            try Task.checkCancellation()
            phase = sections.isEmpty ? .empty : .loaded
            hasLoaded = true
        } catch is CancellationError {
            phase = sections.isEmpty ? .idle : .loaded
        } catch {
            self.error = error
            phase = sections.isEmpty ? .failed : .loaded
        }
    }

    // MARK: - Moods

    /// Full category page backed by Spotify search.
    static func loadMoodDetail(_ mood: MoodItem) async -> [ExploreSection] {
        guard !DeezerPlaybackBoundary.reserves(mood.params) else { return [] }
        do {
            let results = try await SpotifyCatalogProvider().search(mood.title, limit: 20)
            let items = results.tracks.map { YTItem.song(SpotifyCatalogMapper.song(from: $0)) }
                + results.albums.map { YTItem.album(SpotifyCatalogMapper.album(from: $0)) }
                + results.artists.map { YTItem.artist(SpotifyCatalogMapper.artist(from: $0)) }
                + results.playlists.map { YTItem.playlist(SpotifyCatalogMapper.playlist(from: $0)) }
            guard !items.isEmpty else { return [] }
            return [
                ExploreSection(
                    title: mood.title,
                    kind: .cards,
                    items: items,
                    moods: []
                )
            ]
        } catch {
            Log.explore.error("Explore mood '\(mood.title)' failed: \(error)")
            return []
        }
    }

}
