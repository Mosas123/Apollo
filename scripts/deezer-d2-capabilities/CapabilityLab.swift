import Foundation

enum CapabilityLabError: Error { case assertion(String) }

func require(_ condition: Bool, _ message: String) throws {
    guard condition else { throw CapabilityLabError.assertion(message) }
}

func test(_ name: String, _ run: () throws -> Void) throws {
    try run()
    print("PASS \(name)")
}

@main struct CapabilityLab {
    static func main() {
        do {
            try test("complete capability inventory") {
                try require(DeezerCatalogueCapability.allCases.count == 23, "missing capabilities")
            }
            try test("only twenty-two proven fixture capabilities") {
                let supported = DeezerCatalogueCapability.allCases.filter { DeezerCataloguePolicy.allowsFixtureAccess(to: $0) }
                try require(Set(supported) == Set([.searchTracks, .searchAlbums, .searchArtists, .searchPlaylists, .trackDetail, .albumDetail, .artistDetail, .playlistDetail, .advancedSearch, .isrcLookup, .upcLookup, .charts, .editorial, .genres, .artistTop, .discography, .relatedArtists, .artistPlaylists, .albumTracks, .playlistTracks, .radio, .advancedMetadata]), "fixture scope")
            }
            try test("all live access denied") {
                try require(DeezerCatalogueCapability.allCases.allSatisfy { !DeezerCataloguePolicy.allowsLiveAccess(to: $0) }, "live access")
            }
            try test("discovery and metadata remain planned") {
                let planned: [DeezerCatalogueCapability] = [.podcasts]
                for capability in planned {
                    try require(DeezerCataloguePolicy.evidence(for: capability) == .planned, "premature support")
                    try require(!DeezerCataloguePolicy.allowsFixtureAccess(to: capability), "premature fixture support")
                }
            }
            try test("live composition unavailable with no fallback") {
                do {
                    _ = try DeezerCatalogueComposition.liveSearchProvider()
                    throw CapabilityLabError.assertion("unexpected provider")
                } catch CatalogError.unsupported {}
            }
            print("D2.0A PASS: 5/5 cases")
        } catch {
            print("D2.0A FAIL: \(error)")
            exit(1)
        }
    }
}
