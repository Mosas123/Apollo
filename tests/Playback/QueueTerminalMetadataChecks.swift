import Foundation
struct Artist { let name: String }
struct Row { let videoId: String; let title: String; let artists: [Artist]; let album: String? }
struct Resolved { let title: String; let artist: String; let album: String; let source: String? }
func artistDisplayString(from artists: [Artist]) -> String { artists.map(\.name).joined(separator: ", ") }
@main
struct QueueTerminalMetadataChecks {
    static func main() {
        let sut = TerminalMetadataExtract()
        sut.videoId = "previous"
        sut.title = "Previous"
        sut.artist = "Old artist"
        sut.albumTitle = "Old album"
        sut.publishedArtwork = ("previous", "old cover")
        sut.queueSongs = [Row(videoId: "deezer:track:42", title: "Failed", artists: [Artist(name: "New artist")], album: nil)]
        sut.hasFailedCatalogueSelection = true
        precondition(sut.displayTitle == "Failed")
        precondition(sut.displayArtist == "New artist")
        precondition(sut.displayAlbumTitle.isEmpty)
        precondition(sut.currentMetadata?.artworkURL == nil)
        precondition(sut.currentMetadata?.source == nil)
        precondition(sut.metadataSnapshot(for: "previous") == nil)
        precondition(sut.metadataSnapshot(for: "deezer:track:42")?.videoId == "deezer:track:42")
        sut.hasFailedCatalogueSelection = false
        precondition(sut.displayTitle == "Previous")
        precondition(sut.metadataSnapshot(for: "previous")?.artworkURL == "old cover")
        precondition(sut.metadataSnapshot(for: "deezer:track:42") == nil)
        print("QUEUE_TERMINAL_METADATA_PASS cases=10")
    }
}
