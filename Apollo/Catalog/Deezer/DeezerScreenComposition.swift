import Foundation

/// D5.1A: fixture composition using actual Apollo screen models.
/// No default transport, runtime caller, or activation.
@MainActor
struct DeezerScreenComposition {
    let client: DeezerUnifiedCatalogue

    func search(query: String, limit: Int = 30) async throws -> [SearchSection] {
        try Task.checkCancellation()
        let result = try await DeezerApolloSearchAdapter(client: client).search(query, limit: limit)
        try Task.checkCancellation()
        return try DeezerCatalogueUIMapper.searchSections(from: result)
    }

    func home(limit: Int = 20) async throws -> HomePage {
        let shelves = try await chartShelves(genreID: 0, limit: limit)
        return HomePage(chips: [], sections: shelves, continuation: nil)
    }

    func explore(limit: Int = 20) async throws -> [ExploreSection] {
        let shelves = try await chartShelves(genreID: 0, limit: limit)
        try Task.checkCancellation()
        guard case .genres(let page) = try await client.discover(.genres, window: DeezerPageWindow()) else {
            throw CatalogError.invalidResponse
        }
        try Task.checkCancellation()
        let moods = page.items.filter { !$0.isAllGenres }.map {
            MoodItem(title: $0.name, params: DeezerExploreScope.genre($0.id).storageKey)
        }
        var sections = Self.exploreSections(shelves)
        if !moods.isEmpty {
            sections.append(ExploreSection(title: "Genres", kind: .moods, items: [], moods: moods))
        }
        return sections
    }

    func genre(_ mood: MoodItem, limit: Int = 20) async throws -> [ExploreSection] {
        guard let key = mood.params, let id = Self.genreID(key) else {
            throw CatalogError.invalidResponse
        }
        let shelves = try await chartShelves(genreID: id, limit: limit)
        try Task.checkCancellation()
        return Self.exploreSections(shelves)
    }

    static func genreID(_ key: String) -> Int64? {
        let prefix = "deezer:genre:"
        guard key.hasPrefix(prefix) else { return nil }
        let raw = String(key.dropFirst(prefix.count))
        guard let id = Int64(raw), id > 0, String(id) == raw else { return nil }
        return id
    }

    private func chartShelves(genreID: Int64, limit: Int) async throws -> [HomePage.Section] {
        let window = try DeezerPageWindow(limit: limit)
        try Task.checkCancellation()
        var shelves: [HomePage.Section] = []
        for kind in DeezerSearchKind.allCases {
            try Task.checkCancellation()
            let result = try await client.discover(.chart(genreID: genreID, kind: kind), window: window)
            try Task.checkCancellation()
            let shelf = try Self.chartShelf(kind: kind, result: result)
            if !shelf.items.isEmpty { shelves.append(shelf) }
        }
        return shelves
    }

    static func chartShelf(kind: DeezerSearchKind, result: DeezerUnifiedResult) throws -> HomePage.Section {
        let title: String
        let items: [YTItem]
        switch (kind, result) {
        case (.track, .tracks(let p)):
            title = "Top tracks"
            items = try p.items.map { .song(try DeezerCatalogueUIMapper.song(from: DeezerApolloMapper.track($0))) }
        case (.album, .albums(let p)):
            title = "Top albums"
            items = try p.items.map { .album(try DeezerCatalogueUIMapper.album(from: DeezerApolloMapper.album($0))) }
        case (.artist, .artists(let p)):
            title = "Top artists"
            items = try p.items.map { .artist(try DeezerCatalogueUIMapper.artist(from: DeezerApolloMapper.artist($0))) }
        case (.playlist, .playlists(let p)):
            title = "Top playlists"
            items = try p.items.filter { $0.isPublic != false }.map {
                .playlist(try DeezerCatalogueUIMapper.playlist(from: DeezerApolloMapper.playlist($0)))
            }
        default: throw CatalogError.invalidResponse
        }
        return HomePage.Section(title: title, items: items)
    }

    private static func exploreSections(_ shelves: [HomePage.Section]) -> [ExploreSection] {
        shelves.map {
            ExploreSection(title: $0.title, kind: $0.isSongsOnly ? .rows : .cards,
                           items: $0.items, moods: [])
        }
    }
}
