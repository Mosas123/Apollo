import Foundation

/// Profile artwork belongs to an artist identity, not a display name. Preserve
/// the image from that profile; use another catalogue only with track evidence.
enum ArtistImageResolver {
    private actor Cache {
        static let shared = Cache()
        struct Entry: Codable {
            let url: URL?
            let expiresAt: Date
        }
        private var entries: [String: Entry] = [:]
        private let diskURL: URL
        private var saveTask: Task<Void, Never>?

        init() {
            let base = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory())
            diskURL = base.appendingPathComponent("artist-images-deezer-v1.json")
            if let data = try? Data(contentsOf: diskURL),
               let decoded = try? JSONDecoder().decode([String: Entry].self, from: data) {
                let now = Date()
                entries = decoded.filter { $0.value.expiresAt > now }
            }
        }

        func entry(_ key: String) -> Entry? {
            guard let entry = entries[key], entry.expiresAt > Date() else {
                entries[key] = nil
                return nil
            }
            return entry
        }

        func store(_ key: String, _ url: URL?) {
            if entries.count >= 300 { entries.removeAll(keepingCapacity: true) }
            entries[key] = Entry(url: url, expiresAt: Date().addingTimeInterval(url == nil ? 900 : 86400))
            saveTask?.cancel()
            saveTask = Task {
                try? await Task.sleep(for: .seconds(2))
                guard !Task.isCancelled,
                      let data = try? JSONEncoder().encode(self.entries) else { return }
                try? data.write(to: self.diskURL, options: .atomic)
            }
        }
    }

    private static let trustedImageHosts = ["mzstatic.com", "dzcdn.net"]

    static func preferredImageURL(
        name: String,
        youTubeURL: URL?,
        artistID: String? = nil,
        referenceTracks: [String] = []
    ) async -> URL? {
        // Existing Apple/Deezer catalogue artwork belongs to its selected identity.
        if let youTubeURL, let host = youTubeURL.host?.lowercased(),
           trustedImageHosts.contains(where: { host == $0 || host.hasSuffix("." + $0) }) {
            return youTubeURL
        }

        let normalizedName = TextMatch.normalize(name)
        guard !normalizedName.isEmpty else { return nil }

        let tracks = Set(referenceTracks.map(TextMatch.normalizeTitle).filter { !$0.isEmpty })
        let key = "deezer-v1|\(artistID ?? "")|\(normalizedName)|\(tracks.sorted().joined(separator: "|"))"
        if let cached = await Cache.shared.entry(key) { return cached.url }

        if let artistID, artistID.hasPrefix("deezer:artist:"),
           let id = Int64(artistID.dropFirst("deezer:artist:".count)), id > 0,
           artistID == DeezerApolloMapper.id(.artist,id),
           let client = DeezerNativeTransport.sharedCatalogue,
           case .artist(let artist) = try? await client.detail(.artist,id:id),
           TextMatch.normalize(artist.name) == normalizedName,
           let image = DeezerApolloMapper.artwork(artist.pictureXL) {
            guard !Task.isCancelled else { return nil }
            await Cache.shared.store(key,image)
            return image
        }

        if tracks.count >= 2 {
            let deezer = await deezerImage(name: name, referenceTracks: tracks)
            guard !Task.isCancelled else { return nil }
            await Cache.shared.store(key, deezer)
            return deezer
        }

        await Cache.shared.store(key, nil)
        return nil
    }

    static func avatarImageURL(name: String, youTubeURL: URL?, artistID: String? = nil) async -> URL? {
        await preferredImageURL(name: name, youTubeURL: youTubeURL, artistID: artistID)
    }

    // Name-only artist lookup requires two corroborating recordings.
    private static func deezerImage(name: String, referenceTracks: Set<String>) async -> URL? {
        guard let client = DeezerNativeTransport.sharedCatalogue,
              let searchWindow = try? DeezerPageWindow(limit:5),
              let topWindow = try? DeezerPageWindow(limit:50),
              case .artists(let page) = try? await client.search(.artist,query:name,window:searchWindow)
        else { return nil }
        var verified: [URL] = []
        for candidate in page.items {
            guard !Task.isCancelled else { return nil }
            guard TextMatch.normalize(candidate.name) == TextMatch.normalize(name),
                  let image = DeezerApolloMapper.artwork(candidate.pictureXL),
                  case .tracks(let top) = try? await client.discover(.artistTop(id:candidate.id),window:topWindow)
            else { continue }
            let titles = Set(top.items.filter { $0.artist.id == candidate.id }.map { TextMatch.normalizeTitle($0.title) })
            if referenceTracks.intersection(titles).count >= 2 { verified.append(image) }
        }
        return verified.count == 1 ? verified.first : nil
    }
}
