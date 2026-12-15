//
//  HomeViewModel.swift
//  Apollo
//
//  Created by 686udjie on 01/07/2026.
//

@preconcurrency import ApolloTube
import Foundation
import SwiftUI

@MainActor
@Observable
final class HomeViewModel {
    var homePage: HomePage?
    var homeSections: [HomeSection] = []
    var isLoading = true
    var isRefreshing = false
    var selectedChip: HomePage.Chip?
    var error: Error?

    var isLoggedIn = false

    var hideExplicit = false {
        didSet { mergeSections() }
    }

    private var isHomeDataLoaded = false
    private var isLoadingMore = false
    private var loadGeneration = 0
    private var previousHomePage: HomePage?
    private let personalization = PersonalizationService.shared

    private var cachedLocalSections: [HomeSection] = []
    private var cachedPhase2Sections: [HomeSection] = []

    private let cleanup = HomeViewModelCleanup()

    // Explicit experimental composition only. No default live client.
    private var deezerDiscovery: DeezerProgressiveDiscovery?
    private var deezerLoading = false
    var usesDeezerCatalogue: Bool { deezerDiscovery != nil }

    convenience init(deezerDiscovery: DeezerProgressiveDiscovery) {
        self.init()
        self.deezerDiscovery = deezerDiscovery
    }


    deinit {
        if let observer = cleanup.notificationObserver {
            NotificationCenter.default.removeObserver(observer)
        }
        cleanup.chipTask?.cancel()
    }

    init() {
        hideExplicit = SettingsStore.shared.hideExplicit
        if let existing = cleanup.notificationObserver {
            NotificationCenter.default.removeObserver(existing)
        }
        cleanup.notificationObserver = NotificationCenter.default.addObserver(
            forName: .personalizationDataUpdated,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            self?.refreshLocalSections()
        }
    }

    private nonisolated func refreshLocalSections() {
        Task { @MainActor [weak self] in
            guard let self else { return }
            if self.usesDeezerCatalogue {
                await self.storeDeezerLocalSections()
                self.mergeSections()
                return
            }
            let settings = SettingsStore.shared
            async let qp: HomeSection = settings.showQuickPicks
                ? await personalization.buildQuickPicks(limit: settings.topListsLength)
                : .quickPicks(items: [])
            async let kl: HomeSection = await personalization.buildKeepListening()
            async let ff: HomeSection = await personalization.buildForgottenFavorites()
            let (qpResult, klResult, ffResult) = await (qp, kl, ff)
            var local: [HomeSection] = []
            if !qpResult.items.isEmpty { local.append(qpResult) }
            if !klResult.items.isEmpty { local.append(klResult) }
            if !ffResult.items.isEmpty { local.append(ffResult) }
            self.cachedLocalSections = local
            self.mergeSections()
            await self.personalization.drainEnrichments()
            let refreshed = await (
                self.personalization.buildForgottenFavorites(),
                self.personalization.buildKeepListening()
            )
            var merged = local
            merged.removeAll { section in
                switch section {
                case .forgottenFavorites, .keepListening: return true
                default: return false
                }
            }
            if !refreshed.0.items.isEmpty { merged.append(refreshed.0) }
            if !refreshed.1.items.isEmpty { merged.append(refreshed.1) }
            self.cachedLocalSections = merged
            self.mergeSections()
        }
    }

    /// Re-reads settings that affect the feed (explicit filter, quick picks).
    func syncSettings() {
        let settings = SettingsStore.shared
        hideExplicit = settings.hideExplicit
    }

    func loadHomeData() {
        guard !isHomeDataLoaded else { return }
        isHomeDataLoaded = true
        Task { await load() }
    }

    func refresh() async {
        if usesDeezerCatalogue && deezerLoading { return }
        guard !isRefreshing else { return }
        isRefreshing = true
        cachedLocalSections = []
        cachedPhase2Sections = []
        await load()
        isRefreshing = false
    }

    func restoreSession() async {
        isLoggedIn = false
    }

    func handleSessionChange(loggedIn: Bool) {
        isLoggedIn = false
        cachedPhase2Sections = []
        mergeSections()
    }

    // MARK: - Home Data Loading

    private func load() async {
        if let deezerDiscovery {
            await loadDeezer(deezerDiscovery)
            return
        }
        loadGeneration += 1
        let generation = loadGeneration
        isLoading = true
        error = nil

        async let localTask: Void = storeLocalSections()
        _ = await localTask
        guard generation == loadGeneration else { return }
        await personalization.drainEnrichments()

        async let phase2Work: Void = loadPhase2Sections()

        await fetchHomePage(generation: generation)
        guard generation == loadGeneration else {
            await phase2Work
            return
        }
        await ensureQuickPicksAvailable(generation: generation)
        guard generation == loadGeneration else {
            await phase2Work
            return
        }
        await phase2Work

        guard generation == loadGeneration else { return }
        mergeSections()
        isLoading = false
    }

    // Read local display rows without launching legacy remote enrichment.
    private func storeDeezerLocalSections() async {
        let db = DatabaseService.shared
        let settings = SettingsStore.shared
        let liked = settings.showQuickPicks
            ? (try? await db.fetchLikedSongs()) ?? [] : []
        let recent = (try? await db.fetchRecentSongs(days: 30, limit: 6)) ?? []
        let forgotten = (try? await db.fetchForgottenFavorites(days: 60, limit: 10)) ?? []
        let picks = Array(liked.shuffled().prefix(max(1, settings.topListsLength)))
        cachedLocalSections = [
            .quickPicks(items: picks.toSongItems().map(YTItem.song)),
            .keepListening(items: recent.toSongItems().map(YTItem.song)),
            .forgottenFavorites(items: forgotten.toSongItems().map(YTItem.song))
        ].filter { !$0.items.isEmpty }
    }

    private func loadDeezer(_ discovery: DeezerProgressiveDiscovery) async {
        guard !deezerLoading, !Task.isCancelled else { return }
        deezerLoading = true
        defer { deezerLoading = false; isLoading = false }
        loadGeneration += 1
        cleanup.chipTask?.cancel()
        previousHomePage = nil
        selectedChip = nil
        isLoading = true
        error = nil
        cachedPhase2Sections = []
        homePage = HomePage(chips: [], sections: [], continuation: nil)
        await storeDeezerLocalSections()
        mergeSections()
        if !homeSections.isEmpty { isLoading = false }
        do {
            try Task.checkCancellation()
            try await discovery.load(editorialID: 0, includeGenres: false, asOf: Date()) { update in
                guard !Task.isCancelled else { return }
                if case .shelf(_, let shelf) = update, !shelf.items.isEmpty {
                    homePage?.sections.append(shelf)
                    mergeSections()
                    if !homeSections.isEmpty { isLoading = false }
                }
            }
            try Task.checkCancellation()
        } catch is CancellationError {
            // Keep only completed rows; cancellation is not a provider error.
        } catch {
            self.error = error
        }
        mergeSections()
    }

    private func ensureQuickPicksAvailable(generation: Int) async {
        guard SettingsStore.shared.showQuickPicks else { return }
        var attempts = 0
        while attempts < 3,
              generation == loadGeneration,
              !hasQuickPicksServerSection(),
              !isLoadingMore,
              let continuation = homePage?.continuation {
            attempts += 1
            isLoadingMore = true
            do {
                let json = try await InnerTubeClient.apolloShared.browse(continuation: continuation).value
                guard let (newSections, next) = HomePageParser.parseContinuationSections(from: json) else {
                    isLoadingMore = false
                    break
                }
                homePage?.sections.append(contentsOf: newSections)
                homePage?.continuation = next
                mergeSections()
                isLoadingMore = false
            } catch {
                isLoadingMore = false
                break
            }
        }
    }

    private func hasQuickPicksServerSection() -> Bool {
        homePage?.sections.contains { section in
            if case .quickPicks = mapServerSection(section, index: 0) { return true }
            return false
        } ?? false
    }

    private func fetchHomePage(generation: Int) async {
        do {
            let sections = try await SpotifyHomeService.shared.sections()
            guard generation == loadGeneration else { return }
            homePage = HomePage(chips: [], sections: sections, continuation: nil)
        } catch {
            if generation == loadGeneration {
                self.error = error
            }
        }
    }

    private func storeLocalSections() async {
        let settings = SettingsStore.shared
        async let qp: HomeSection = settings.showQuickPicks
            ? personalization.buildQuickPicks(limit: settings.topListsLength)
            : .quickPicks(items: [])
        async let kl: HomeSection = personalization.buildKeepListening()
        async let ff: HomeSection = personalization.buildForgottenFavorites()

        let (qpResult, klResult, ffResult) = await (qp, kl, ff)

        var local: [HomeSection] = []
        if !qpResult.items.isEmpty { local.append(qpResult) }
        if !klResult.items.isEmpty { local.append(klResult) }
        if !ffResult.items.isEmpty { local.append(ffResult) }
        cachedLocalSections = local
    }

    private func loadPhase2Sections() async {
        // YouTube Music account shelves are no longer a catalogue source.
        // The Spotify home feed above and the local library cover this space.
        cachedPhase2Sections = []
        mergeSections()
    }

    // MARK: - Per-category feeds

    /// Sections fetched specifically for a Home filter (e.g. the Podcasts chip's
    /// genre shelves), so each filter feels like its own menu.
    var categoryFeeds: [ContentCategory: [HomePage.Section]] = [:]

    func loadCategoryFeed(_ category: ContentCategory) async {
        guard category == .podcast || category == .audiobook else { return }
        guard categoryFeeds[category] == nil else { return }

        // Deezer music mode must never silently request Spotify shelves.
        // Keep already-loaded rows only; independent non-music catalogue
        // coverage remains a separate cutover requirement.
        if usesDeezerCatalogue {
            categoryFeeds[category] = (homePage?.sections ?? []).filter { $0.category == category }
            return
        }

        // The anonymous Spotify home feed is music-heavy. Seed the podcast
        // and audiobook tabs with search shelves so they are never empty.
        let sections = await categorySearchSections(category)
        if !sections.isEmpty {
            categoryFeeds[category] = sections
            return
        }

        categoryFeeds[category] = (homePage?.sections ?? []).filter { $0.category == category }
    }

    private func categorySearchSections(_ category: ContentCategory) async -> [HomePage.Section] {
        let seeds: [(title: String, query: String)] = category == .podcast
            ? [
                ("Podcasts for you", "podcasts"),
                ("True crime", "true crime podcast")
            ]
            : [
                ("Audiobooks", "audiobooks")
            ]

        var sections: [HomePage.Section] = []
        var seen = Set<String>()

        for seed in seeds {
            guard let results = try? await SpotifyCatalogProvider().search(seed.query, limit: 20) else {
                continue
            }

            var items: [YTItem]
            if category == .podcast {
                items = results.podcasts.map { .podcast(SpotifyCatalogMapper.podcast(from: $0)) }
                    + results.episodes.map { .episode(SpotifyCatalogMapper.episode(from: $0)) }
            } else {
                items = results.audiobooks.map { .album(SpotifyCatalogMapper.audiobook(from: $0)) }
            }

            items = items.filter { seen.insert($0.id).inserted }
            guard !items.isEmpty else { continue }
            sections.append(HomePage.Section(title: seed.title, items: items))
        }

        return sections
    }

    private func chipMatches(_ title: String, _ category: ContentCategory) -> Bool {
        let value = title.lowercased()
        switch category {
        case .podcast: return value.contains("podcast")
        case .audiobook: return value.contains("audiobook") || value.contains("audio book")
        default: return false
        }
    }

    func toggleChip(_ chip: HomePage.Chip?) {
        guard !usesDeezerCatalogue else { return }
        cleanup.chipTask?.cancel()
        if chip == nil || chip?.title == selectedChip?.title {
            homePage = previousHomePage
            previousHomePage = nil
            selectedChip = nil
            mergeSections()
            return
        }

        if selectedChip == nil {
            previousHomePage = homePage
        }

        selectedChip = chip
        let generation = loadGeneration
        cleanup.chipTask = Task {
            do {
                let json = try await InnerTubeClient.apolloShared.browse(
                    browseId: chip?.browseId ?? "FEmusic_home",
                    params: chip?.params
                ).value
                guard !Task.isCancelled, generation == loadGeneration else { return }
                if let page = HomePageParser.parseHomePage(from: json) {
                    homePage?.sections = page.sections
                    // The filtered feed carries its own continuation; reusing
                    // the unfiltered one would page wrong sections in below.
                    homePage?.continuation = page.continuation
                    mergeSections()
                }
            } catch {
                guard !Task.isCancelled else { return }
                guard generation == loadGeneration else { return }
                homePage = previousHomePage
                previousHomePage = nil
                selectedChip = nil
                mergeSections()
            }
        }
    }

    func loadMoreIfNeeded(currentIndex: Int, total: Int) {
        guard !usesDeezerCatalogue else { return }
        guard total - currentIndex <= 3,
              let continuation = homePage?.continuation,
              !isLoadingMore else { return }
        isLoadingMore = true
        Task {
            defer { isLoadingMore = false }
            do {
                let json = try await InnerTubeClient.apolloShared.browse(continuation: continuation).value
                if let (newSections, newContinuation) = HomePageParser.parseContinuationSections(from: json) {
                    homePage?.sections.append(contentsOf: newSections)
                    homePage?.continuation = newContinuation
                    mergeSections()
                }
            } catch {
                Log.homeViewModel.error("Continuation error: \(error)")
            }
        }
    }

    // MARK: - Section Management

    private func mergeSections() {
        let serverSections = homePage?.sections.enumerated().map { mapServerSection($1, index: $0) } ?? []
        let all = cachedLocalSections + serverSections + cachedPhase2Sections
        let merged = orderSections(all)
        homeSections = merged
    }

    private func mapServerSection(_ section: HomePage.Section, index: Int) -> HomeSection {
        let title = section.title.lowercased()
        if title == "quick picks" || title.contains("quick pick") {
            if !SettingsStore.shared.showQuickPicks {
                return .quickPicks(items: [])
            }
            return .quickPicks(items: section.items)
        }
        if title.contains("listen again") || title.contains("keep listening") {
            return .keepListening(items: section.items)
        }
        if title.contains("forgotten") || title.contains("favorite") {
            return .forgottenFavorites(items: section.items)
        }
        return .homePageSection(section, index: index)
    }

    private func orderSections(_ sections: [HomeSection]) -> [HomeSection] {
        let filtered = sections.compactMap { section -> HomeSection? in
            let f = applyFilters(section)
            if case .quickPicks = f { return f }
            return f.items.isEmpty ? nil : f
        }

        var byId: [String: HomeSection] = [:]
        for section in filtered {
            if let existing = byId[section.id] {
                if section.items.count > existing.items.count {
                    byId[section.id] = section
                }
            } else {
                byId[section.id] = section
            }
        }

        return byId.values.sorted { a, b in
            sectionWeight(a) > sectionWeight(b)
        }
    }

    private func applyFilters(_ section: HomeSection) -> HomeSection {
        let blocks = BrainBlockStore.shared
        // The listener's own playlists are theirs; everything else is a
        // recommendation, and blocked artists and songs never show up there.
        let ownPlaylists: Bool
        if case .accountPlaylists = section { ownPlaylists = true } else { ownPlaylists = false }
        let filteredItems = section.items.filter { item in
            if !ownPlaylists, !blocks.allows(item) { return false }
            if hideExplicit {
                switch item {
                case .song(let s) where s.isExplicit: return false
                case .album(let a) where a.isExplicit: return false
                default: break
                }
            }
            return true
        }

        switch section {
        case .quickPicks: return .quickPicks(items: filteredItems)
        case .keepListening: return .keepListening(items: filteredItems)
        case .forgottenFavorites: return .forgottenFavorites(items: filteredItems)
        case .homePageSection(let sectionData, let index):
            let filteredSectionItems = sectionData.items.filter { item in
                if !blocks.allows(item) { return false }
                if hideExplicit {
                    switch item {
                    case .song(let s) where s.isExplicit: return false
                    case .album(let a) where a.isExplicit: return false
                    default: break
                    }
                }
                return true
            }
            var newSection = sectionData
            newSection.items = filteredSectionItems
            return .homePageSection(newSection, index: index)
        case .accountPlaylists: return .accountPlaylists(items: filteredItems)
        case .similarRecommendation(_, let t): return .similarRecommendation(items: filteredItems, title: t)
        case .dailyDiscover: return .dailyDiscover(items: filteredItems)
        case .fromTheCommunity: return .fromTheCommunity(items: filteredItems)
        case .speedDial: return .speedDial(items: filteredItems)
        case .moodAndGenres: return .moodAndGenres(items: filteredItems)
        }
    }

    private func sectionWeight(_ section: HomeSection) -> Int {
        switch section {
        case .quickPicks: return 100
        case .keepListening: return 80
        case .forgottenFavorites: return 60
        case .homePageSection(_, let index): return 40 - index
        case .dailyDiscover: return 50
        case .similarRecommendation: return 35
        case .accountPlaylists: return 30
        case .fromTheCommunity: return 25
        case .speedDial: return 20
        case .moodAndGenres: return 15
        }
    }
}

private final class HomeViewModelCleanup: @unchecked Sendable {
    var chipTask: Task<Void, Never>?
    var notificationObserver: NSObjectProtocol?
}
