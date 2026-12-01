import Foundation

/// What the listener asked never to be recommended: artists (also when they
/// are only a guest) and single songs. Negative is law: blocks apply on
/// every recommendation surface (radio, autoplay, Home, Daily Discover, For
/// you, Surprise me). Search and the listener's own playlists still show
/// them: the listener asked for those. Pure.
struct BrainBlocks: Codable, Equatable, Sendable {
    /// One blocked song: every key it is known by, and its name.
    struct Song: Codable, Equatable, Sendable {
        let keys: [String]
        let name: String
    }

    /// Normalized artist names, as `RadioKeys` makes them.
    var artists: Set<String> = []
    /// Blocked songs, each under all its keys (`BrainFatigueMemory.keys`:
    /// the id and the folded title + first artist), so the same song from
    /// another source is blocked too.
    var blockedSongs: [Song] = [] {
        didSet { songs = Set(blockedSongs.flatMap(\.keys)) }
    }
    /// Every blocked song key, for quick lookups.
    private(set) var songs: Set<String> = []
    /// Names to show, by artist key.
    var artistNames: [String: String] = [:]

    var isEmpty: Bool { artists.isEmpty && songs.isEmpty }

    private enum CodingKeys: String, CodingKey {
        case artists
        case blockedSongs
        case artistNames
    }

    init() {}

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        artists = try container.decodeIfPresent(Set<String>.self, forKey: .artists) ?? []
        artistNames = try container.decodeIfPresent([String: String].self, forKey: .artistNames) ?? [:]
        blockedSongs = try container.decodeIfPresent([Song].self, forKey: .blockedSongs) ?? []
        songs = Set(blockedSongs.flatMap(\.keys))
    }

    /// True when any credited artist or any of the song's keys is blocked.
    func blocks(artistKeys: [String], songKeys: [String]) -> Bool {
        artistKeys.contains { artists.contains($0) } || songKeys.contains { songs.contains($0) }
    }

    func isArtistBlocked(_ key: String) -> Bool { artists.contains(key) }

    func isSongBlocked(_ keys: [String]) -> Bool { keys.contains { songs.contains($0) } }

    /// Blocks the artist, or unblocks it if it was blocked. Returns whether
    /// it is blocked now.
    @discardableResult
    mutating func toggleArtist(key: String, name: String) -> Bool {
        guard !key.isEmpty else { return false }
        if artists.remove(key) != nil {
            artistNames[key] = nil
            return false
        }
        artists.insert(key)
        artistNames[key] = name
        return true
    }

    /// Blocks the song under all its keys, or unblocks it (with every key
    /// it was blocked under) if any of them was blocked. Returns whether it
    /// is blocked now.
    @discardableResult
    mutating func toggleSong(keys: [String], name: String) -> Bool {
        let usable = keys.filter { !$0.isEmpty }
        guard !usable.isEmpty else { return false }
        if isSongBlocked(usable) {
            blockedSongs.removeAll { blocked in blocked.keys.contains { usable.contains($0) } }
            return false
        }
        blockedSongs.append(Song(keys: usable, name: name))
        return true
    }

    /// "2 artists (Artist A, Artist B) · 1 song (Title — Artist)".
    var summary: String {
        guard !isEmpty else { return "none" }
        var parts: [String] = []
        if !artists.isEmpty {
            let names = artists.map { artistNames[$0] ?? $0 }.sorted()
            let noun = artists.count == 1 ? "artist" : "artists"
            parts.append("\(artists.count) \(noun) (\(names.joined(separator: ", ")))")
        }
        if !blockedSongs.isEmpty {
            let names = blockedSongs.map(\.name).sorted()
            let noun = blockedSongs.count == 1 ? "song" : "songs"
            parts.append("\(blockedSongs.count) \(noun) (\(names.joined(separator: ", ")))")
        }
        return parts.joined(separator: " · ")
    }
}
