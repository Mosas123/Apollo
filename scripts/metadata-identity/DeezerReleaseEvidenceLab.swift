import Foundation

/// M2 evidence acquisition only. Uses the existing native catalogue and transport.
/// No matching, no audio, no credentials, no broad search or retries.
private struct ReleaseSnapshot: Encodable {
    struct Contributor: Encodable {
        let id: Int64
        let role: String?
    }
    struct Track: Encodable {
        let id: Int64
        let title: String
        let duration: Int?
        let artistID: Int64?
        let albumID: Int64?
        let isrc: String?
        let trackPosition: Int?
        let diskNumber: Int?
        let titleVersion: String?
        let explicitLyrics: Bool?
    }

    let id: Int64
    let title: String
    let upc: String?
    let releaseDate: String?
    let artistID: Int64?
    let contributors: [Contributor]?
    let trackCount: Int?
    let returnedTrackCount: Int?
    let reportedTrackTotal: Int?
    let trackListComplete: Bool
    let recordType: String?
    let available: Bool?
    let explicitLyrics: Bool?
    let tracks: [Track]?

    init(_ album: DeezerCatalogueAlbumDetail) {
        id = album.id
        title = album.title
        upc = album.upc
        releaseDate = album.releaseDate
        artistID = album.artist?.id
        contributors = album.contributors?.map { .init(id: $0.id, role: $0.role) }
        trackCount = album.trackCount
        returnedTrackCount = album.tracks?.data.count
        reportedTrackTotal = album.tracks?.total
        if let rows = album.tracks?.data, let expected = album.trackCount, expected > 0 {
            trackListComplete = rows.count == expected &&
                Set(rows.map(\.id)).count == expected &&
                (album.tracks?.total.map { $0 == expected } ?? true)
        } else {
            trackListComplete = false
        }
        recordType = album.recordType
        available = album.available
        explicitLyrics = album.explicitLyrics
        tracks = album.tracks?.data.map {
            .init(id: $0.id, title: $0.title, duration: $0.duration, artistID: $0.artist?.id,
                  albumID: $0.album?.id, isrc: $0.isrc, trackPosition: $0.trackPosition,
                  diskNumber: $0.diskNumber, titleVersion: $0.titleVersion, explicitLyrics: $0.explicitLyrics)
        }
    }
}

private enum EvidenceError: Error { case unexpectedResult }

@main private struct DeezerReleaseEvidenceLab {
    static func main() async throws {
        guard let catalogue = DeezerNativeTransport.sharedCatalogue else { throw CatalogError.unsupported }
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        // Exactly the historical incident's native IDs plus its unrelated negative.
        // A refusal or failed request terminates the job; no alternate transport.
        let ids: [Int64] = [124362732, 787248701, 947476781, 991511541]
        for id in ids {
            print("M2 NATIVE album request id=\(id)")
            guard case .album(let album) = try await catalogue.detail(.album, id: id), album.id == id else {
                throw EvidenceError.unexpectedResult
            }
            let snapshot = ReleaseSnapshot(album)
            let data = try encoder.encode(snapshot)
            print("M2_NATIVE_RELEASE \(String(decoding: data, as: UTF8.self))")
        }
        print("M2 CAPTURE completed: four exact detail calls; no identity promotion")
    }
}
