import Foundation

// D1.1 laboratory DTOs: deliberately not wired to the production catalogue.
struct DeezerSearchArtist: Decodable, Sendable {
    let id: Int64
    let name: String
    let pictureXL: String?
    enum CodingKeys: String, CodingKey {
        case id, name
        case pictureXL = "picture_xl"
    }
}

struct DeezerSearchAlbum: Decodable, Sendable {
    let id: Int64
    let title: String
    let coverXL: String?
    let coverBig: String?
    enum CodingKeys: String, CodingKey {
        case id, title
        case coverXL = "cover_xl"
        case coverBig = "cover_big"
    }
}

struct DeezerSearchTrack: Decodable, Sendable {
    let id: Int64
    let title: String
    let titleShort: String?
    let titleVersion: String?
    let isrc: String?
    let duration: Int?
    let readable: Bool?
    let explicitLyrics: Bool?
    let rank: Int?
    let artist: DeezerSearchArtist
    let album: DeezerSearchAlbum?

    enum CodingKeys: String, CodingKey {
        case id, title, isrc, duration, readable, rank, artist, album
        case titleShort = "title_short"
        case titleVersion = "title_version"
        case explicitLyrics = "explicit_lyrics"
    }

    var durationMS: Int? {
        guard let duration, duration >= 0, duration <= Int.max / 1000 else { return nil }
        return duration * 1000
    }
    // Experimental namespace only; production identity migration is a later gate.
    var qualifiedID: String { "deezer:track:\(id)" }
}

enum DeezerSearchParseError: Error, Equatable {
    case api(code: Int?)
    case malformed
    case invalidTrack(index: Int)
    case oversized
}

struct DeezerTrackPage: Sendable {
    let tracks: [DeezerSearchTrack]
    let total: Int?
    // Pagination URL deliberately not retained or followed in this stage.
}

enum DeezerTrackParser {
    private struct ErrorEnvelope: Decodable {
        let code: Int?
    }
    private struct Envelope: Decodable {
        let data: [DeezerSearchTrack]?
        let total: Int?
        let error: ErrorEnvelope?
    }

    static func parse(_ data: Data) throws -> DeezerTrackPage {
        guard data.count <= 2_000_000 else { throw DeezerSearchParseError.oversized }
        let decoder = JSONDecoder()
        // Check API error first, even when data is malformed.
        if let root = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
           root.keys.contains("error") {
            guard let error = root["error"] as? [String: Any],
                  JSONSerialization.isValidJSONObject(error),
                  let bytes = try? JSONSerialization.data(withJSONObject: error),
                  let value = try? decoder.decode(ErrorEnvelope.self, from: bytes) else {
                throw DeezerSearchParseError.malformed
            }
            throw DeezerSearchParseError.api(code: value.code)
        }
        guard let envelope = try? decoder.decode(Envelope.self, from: data),
              let tracks = envelope.data,
              envelope.total.map({ $0 >= 0 }) ?? true else {
            throw DeezerSearchParseError.malformed
        }
        for (index, track) in tracks.enumerated() {
            let nonempty: (String) -> Bool = { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
            guard track.id > 0, track.artist.id > 0,
                  nonempty(track.title), nonempty(track.artist.name),
                  track.album.map({ $0.id > 0 && nonempty($0.title) }) ?? true,
                  track.duration == nil || track.durationMS != nil else {
                throw DeezerSearchParseError.invalidTrack(index: index)
            }
        }
        return DeezerTrackPage(tracks: tracks, total: envelope.total)
    }
}
