import Foundation
import Observation

/// The listener's blocks (`BrainBlocks`), on the device in Application
/// Support/Brain/blocks.json. Blocks are the listener's decisions, so
/// "Forget radio memory" leaves them alone.
@MainActor
@Observable
final class BrainBlockStore {
    static let shared = BrainBlockStore()

    private(set) var blocks: BrainBlocks
    @ObservationIgnored private let fileURL: URL

    private init() {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory())
        let directory = base.appendingPathComponent("Brain", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        fileURL = directory.appendingPathComponent("blocks.json")
        if let data = try? Data(contentsOf: fileURL),
           let stored = try? JSONDecoder().decode(BrainBlocks.self, from: data) {
            blocks = stored
        } else {
            blocks = BrainBlocks()
        }
    }

    // MARK: - Questions

    func isBlocked(_ song: SongItem) -> Bool {
        guard !blocks.isEmpty else { return false }
        return blocks.blocks(artistKeys: RadioKeys.artistKeys(song), songKeys: BrainFatigueStore.keys(for: song))
    }

    func blocksArtist(named name: String) -> Bool {
        guard !blocks.artists.isEmpty else { return false }
        return blocks.isArtistBlocked(TextMatch.normalizeArtist(name))
    }

    /// Whether a Home item may be shown: blocked songs and artists go, and
    /// so do albums whose artists are all blocked.
    func allows(_ item: YTItem) -> Bool {
        guard !blocks.isEmpty else { return true }
        switch item {
        case .song(let song):
            return !isBlocked(song)
        case .artist(let artist):
            return !blocksArtist(named: artist.name)
        case .album(let album):
            let names = album.artists.map(\.name).filter { !$0.isEmpty }
            return names.isEmpty || !names.allSatisfy { blocksArtist(named: $0) }
        case .playlist, .podcast, .episode:
            return true
        }
    }

    func isSongBlocked(_ song: SongItem) -> Bool {
        blocks.isSongBlocked(BrainFatigueStore.keys(for: song))
    }

    // MARK: - Changes

    func toggleArtist(named name: String) {
        let key = TextMatch.normalizeArtist(name)
        guard !key.isEmpty else { return }
        blocks.toggleArtist(key: key, name: name)
        changed()
    }

    func toggleSong(_ song: SongItem) {
        let artist = song.artists.first?.name ?? ""
        let name = artist.isEmpty ? song.title : "\(song.title) — \(artist)"
        blocks.toggleSong(keys: BrainFatigueStore.keys(for: song), name: name)
        changed()
    }

    /// Saves, and takes blocked songs out of a radio that is playing.
    private func changed() {
        if let data = try? JSONEncoder().encode(blocks) {
            try? data.write(to: fileURL, options: .atomic)
        }
        RadioSession.shared.blocksChanged()
    }
}
