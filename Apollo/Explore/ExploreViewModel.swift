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
        sections = []
        error = CatalogError.unsupported
        phase = .failed
        hasLoaded = false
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

    /// Legacy mood keys cannot be resolved through the canonical catalogue.
    static func loadMoodDetail(_ mood: MoodItem) async -> [ExploreSection] {
        return []
    }

}
