import Foundation

/// A section event contains a genuine empty result when items are empty.
/// Errors are propagated separately and stop the sequence. UI may retain
/// completed sections, but must reject callbacks from stale refreshes.
enum DeezerDiscoveryShelf: Hashable {
    case chart(String), genres, editorialSelection, editorialReleases, recentArtistReleases
}

enum DeezerDiscoveryUpdate {
    case shelf(DeezerDiscoveryShelf, HomePage.Section)
    case genres([MoodItem])
}

/// Injected, progressive music discovery. No live factory or UI caller.
@MainActor
struct DeezerProgressiveDiscovery {
    let client: DeezerUnifiedCatalogue
    static let maxReleaseArtists = 3
    static let releaseDays = 120

    func load(genreID: Int64 = 0, editorialID: Int64? = nil,
              limit: Int = 20, includeGenres: Bool = true, asOf: Date,
              onUpdate: @MainActor (DeezerDiscoveryUpdate) -> Void) async throws {
        guard genreID >= 0, editorialID.map({ $0 >= 0 }) ?? true,
              asOf.timeIntervalSinceReferenceDate.isFinite else { throw CatalogError.invalidResponse }
        let window = try DeezerPageWindow(limit:limit)
        try Task.checkCancellation()
        var artists: [DeezerArtistSearchItem] = []
        for kind in DeezerSearchKind.allCases {
            try Task.checkCancellation()
            let result = try await client.discover(.chart(genreID:genreID,kind:kind),window:window)
            try Task.checkCancellation()
            if case .artists(let page) = result { artists = page.items }
            let shelf = try DeezerScreenComposition.chartShelf(kind:kind,result:result)
            onUpdate(.shelf(.chart(kind.rawValue),shelf))
        }
        try Task.checkCancellation()
        if includeGenres {
            guard case .genres(let page) = try await client.discover(.genres,window:DeezerPageWindow()) else {
                throw CatalogError.invalidResponse
            }
            try Task.checkCancellation()
            onUpdate(.genres(page.items.filter { !$0.isAllGenres }.map {
                MoodItem(title:$0.name,params:DeezerExploreScope.genre($0.id).storageKey)
            }))
        }
        // Never infer an editorial scope from the genre ID. The caller may
        // pass an explicitly selected editorial ID, e.g. global 0.
        guard let editorialID else { return }
        try Task.checkCancellation()
        guard case .albums(let picks) = try await client.discover(.editorialSelection(id:editorialID),window:window) else {
            throw CatalogError.invalidResponse
        }
        try Task.checkCancellation()
        onUpdate(.shelf(.editorialSelection,try Self.albums("Editorial picks",picks.items)))
        try Task.checkCancellation()
        guard case .albums(let releases) = try await client.discover(.editorialReleases(id:editorialID),window:window) else {
            throw CatalogError.invalidResponse
        }
        try Task.checkCancellation()
        onUpdate(.shelf(.editorialReleases,try Self.albums("New releases",releases.items)))
        try Task.checkCancellation()
        // Only a successful empty editorial release list activates this
        // independent discovery shelf. Never use it to circumvent denial.
        guard releases.items.isEmpty else { return }
        var candidates: [DeezerAlbumSearchItem] = []
        for artist in artists.prefix(Self.maxReleaseArtists) {
            try Task.checkCancellation()
            guard case .albums(let page) = try await client.discover(.artistAlbums(id:artist.id),window:window) else {
                throw CatalogError.invalidResponse
            }
            try Task.checkCancellation()
            // Do not fill missing artist metadata from a seed. The relation
            // is provenance of discovery, not proof of primary artist.
            candidates.append(contentsOf:page.items)
        }
        try Task.checkCancellation()
        let recent = Self.recent(candidates,asOf:asOf,limit:limit)
        onUpdate(.shelf(.recentArtistReleases,try Self.albums("Recent releases from chart artists",recent)))
        try Task.checkCancellation()
    }

    private static func albums(_ title: String, _ rows: [DeezerAlbumSearchItem]) throws -> HomePage.Section {
        .init(title:title,items:try rows.map {
            .album(try DeezerCatalogueUIMapper.album(from:DeezerApolloMapper.album($0)))
        })
    }

    static func recent(_ rows: [DeezerAlbumSearchItem], asOf: Date, limit: Int) -> [DeezerAlbumSearchItem] {
        guard (1...50).contains(limit), asOf.timeIntervalSinceReferenceDate.isFinite else { return [] }
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT:0)!
        let today = calendar.startOfDay(for:asOf)
        guard let cutoff = calendar.date(byAdding:.day,value:-releaseDays,to:today) else { return [] }
        let formatter = DateFormatter()
        formatter.calendar = calendar
        formatter.locale = Locale(identifier:"en_US_POSIX")
        formatter.timeZone = calendar.timeZone
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        var byID: [Int64:(DeezerAlbumSearchItem,Date)] = [:]
        var conflicts = Set<Int64>()
        for row in rows {
            guard row.validIdentity, let raw = row.releaseDate,
                  raw.utf8.count == 10, let date = formatter.date(from:raw),
                  formatter.string(from:date) == raw, date >= cutoff, date <= today else { continue }
            if let prior = byID[row.id], prior.1 != date || prior.0.title != row.title {
                conflicts.insert(row.id)
            } else if byID[row.id] == nil { byID[row.id] = (row,date) }
        }
        return byID.values.filter { !conflicts.contains($0.0.id) }.sorted {
            if $0.1 != $1.1 { return $0.1 > $1.1 }
            return $0.0.id < $1.0.id
        }.prefix(limit).map { $0.0 }
    }
}
