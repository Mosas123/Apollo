"""Source wiring guard for M5.4b. Not a SwiftUI runtime test."""
import re
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]

def source(path):
    return (ROOT / path).read_text()

class ScreenRoutes(unittest.TestCase):
    def test_legacy_details_only_at_shared_boundary(self):
        callers = []
        for path in (ROOT / "Apollo").rglob("*.swift"):
            if re.search(r"\bSongDetailsView\s*\(\s*song:", path.read_text()):
                callers.append(path.relative_to(ROOT).as_posix())
        self.assertEqual(callers, ["Apollo/Detail/DetailRoute.swift"])

    def test_canonical_destination_is_exact_and_fail_closed(self):
        route = source("Apollo/Detail/DetailRoute.swift")
        section = route.split("case .songDetails(let song):")[-1].split("case .songAlbum")[0]
        self.assertIn("DeezerNavigation.blocksSong(song)", section)
        self.assertIn("DeezerNavigation.canSelectCanonicalSong(song)", section)
        self.assertIn("DeezerPlaybackBoundary.trackID(song.videoId)", section)
        self.assertIn("DeezerTrackMetadataView(trackID:id,client:deezerDetails.client)", section)
        self.assertIn("else { deezerUnavailable }", section)
        policy = source("Apollo/Catalog/Deezer/DeezerNavigation.swift")
        self.assertIn("DeezerPlaybackBoundary.trackID(song.videoId) != nil && song.catalogID == song.videoId", policy)

    def test_both_existing_menus_reuse_destination(self):
        for path in ("Apollo/Audio/PlayerMenuSheet.swift", "Apollo/Components/SongMenuSheet.swift"):
            menu = source(path)
            self.assertIn("else if DeezerNavigation.canSelectCanonicalSong(song)", menu)
            self.assertIn("navigate(.songDetails(song))", menu)
            self.assertIn("DetailRouteDestinationView(route: .songDetails(song))", menu)

    def test_row_context_menu_uses_shared_route(self):
        row = source("Apollo/Components/SongRowView.swift")
        self.assertIn("SongMenuSheet(", row)
        self.assertIn("SongContextMenuButtons(song: song, onNavigate: onNavigate)", row)
        self.assertIn("navigate(.songDetails(song))", source("Apollo/Components/YTItemContextMenu.swift"))
        self.assertIn("SongContextMenuButtons(song: song)", source("Apollo/Components/YTItemContextMenu.swift"))

    def test_home_and_search_retain_native_row(self):
        self.assertIn("YTItemContextMenu(item: model.item)", source("Apollo/Home/HomeScreenView.swift"))
        self.assertIn("YouTubeListItemView(item: item", source("Apollo/Search/SearchView.swift"))
        self.assertIn("SongRowView(", source("Apollo/Home/YouTubeGridItemView.swift"))

    def test_collection_and_queue_entry_points(self):
        for path in ("Apollo/Library/LibrarySongsView.swift", "Apollo/Detail/PlaylistDetailView.swift",
                     "Apollo/Detail/AlbumDetailView.swift", "Apollo/Detail/ArtistDetailView.swift"):
            self.assertIn("SongRowView(", source(path))
        self.assertIn("SongMenuSheet(", source("Apollo/Audio/QueueView.swift"))
        self.assertIn("PlayerMenuSheet(song: song", source("Apollo/Audio/FullPlayerView.swift"))

    def test_explicit_metadata_uses_lifetime_verifier(self):
        detail = source("Apollo/Detail/DetailRoute.swift")
        self.assertIn("@Environment(\\.catalogRecordingAliasVerifier)", detail)
        self.assertIn(".task(id:trackID)", detail)
        self.assertIn("aliasVerifier.verify(evidence)", detail)
        app = source("Apollo/ApolloApp.swift")
        self.assertIn("identityResolver.recordingAliasVerifier()", app)
        self.assertIn(".environment(\\.catalogRecordingAliasVerifier, recordingAliasVerifier)", app)

if __name__ == "__main__":
    unittest.main()
