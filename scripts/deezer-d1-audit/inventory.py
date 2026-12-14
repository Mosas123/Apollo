#!/usr/bin/env python3
"""D1.9 branch inventory, offline. Candidate matches, not semantic proof."""
import re
import subprocess
from pathlib import Path

BASE = "e86ea446f801f5a1e7ab4af5fabf1676a127fd81"
PATTERNS = {
    "provider": r"\bSpotify(?:CatalogProvider|HomeService|DetailService|CatalogMapper|AudioResolver|AnonymousSession|PathfinderClient|StationSource|TOTP)\b",
    "identity": r"SpotifyCatalogID|spotify:|forSpotifyTrackID|spotify_id|spotifyID",
    "source": r"\bCatalogSource\b|case\s+\.spotify\b|switch\s+[^\n]*(?:source|Source)",
}
ANCHORS = {
    "Apollo/Search/SearchViewModel.swift": ("SpotifyCatalogProvider", "SpotifyCatalogMapper"),
    "Apollo/Home/HomeViewModel.swift": ("SpotifyHomeService",),
    "Apollo/Explore/ExploreViewModel.swift": ("SpotifyHomeService", "SpotifyCatalogMapper"),
    "Apollo/Audio/PlaybackManager.swift": ("SpotifyCatalogID", "SpotifyAudioResolver"),
    "Apollo/Services/DownloadManager.swift": ("SpotifyAudioResolver",),
    "Apollo/Core/LibrarySync/PlaylistImportService.swift": ("SpotifyCatalogID",),
    "Apollo/Detail/AlbumDetailView.swift": ("SpotifyDetailService",),
    "Apollo/Detail/ArtistDetailView.swift": ("SpotifyDetailService",),
    "Apollo/Detail/PlaylistDetailView.swift": ("SpotifyDetailService",),
    "Apollo/Radio/RadioPoolBuilder.swift": ("SpotifyCatalogProvider",),
}

def git(*args):
    return subprocess.check_output(["git", *args])

def main():
    files = [p for p in git("ls-files", "-z", "--", "Apollo").decode().split("\0") if p.endswith(".swift")]
    assert files, "missing Apollo Swift source"
    count = {k: 0 for k in PATTERNS}
    for file in sorted(files):
        data = Path(file).read_text(encoding="utf-8")
        for line_no, line in enumerate(data.splitlines(), 1):
            tags = [k for k, pattern in PATTERNS.items() if re.search(pattern, line)]
            if tags:
                for tag in tags:
                    count[tag] += 1
                print(f"{file}:{line_no} [{','.join(tags)}] {line.strip()[:240]}")
    for file, needles in ANCHORS.items():
        source = Path(file).read_text(encoding="utf-8")
        for needle in needles:
            assert needle in source, f"anchor changed: {file}: {needle}"
    print(f"Scanned {len(files)} tracked Apollo Swift files; candidate line counts: {count}")
    print(f"PASS {len(ANCHORS)} known integration anchors")
    changed = git("diff", "--name-only", "-z", BASE, "HEAD").decode().split("\0")
    allowed = (
        "scripts/deezer", "docs/DEEZER_", ".github/workflows/deezer-",
    )
    integration_files = {
        "Apollo/Catalog/Deezer/DeezerCataloguePolicy.swift",
        "Apollo/Catalog/Deezer/DeezerCatalogueCore.swift",
        "Apollo/Catalog/Deezer/DeezerAdvancedSearch.swift",
        "Apollo/Catalog/Deezer/DeezerDiscovery.swift",
        "Apollo/Catalog/Deezer/DeezerApolloSearchAdapter.swift",
        "Apollo/Catalog/Deezer/DeezerRecordingEvidence.swift",
        "Apollo/Catalog/CatalogueCarrierMatching.swift",
        "Apollo/Catalog/CatalogueAddonShortlist.swift",
        "Apollo/Catalog/CatalogueAddonResolution.swift",
        "Apollo/Catalog/CatalogueAddonCorroboration.swift",
        "Apollo/Catalog/Deezer/DeezerCatalogueUIMapper.swift",
        "Apollo/Catalog/CatalogModels.swift",
    }
    unexpected = [p for p in changed if p and not p.startswith(allowed) and p not in integration_files]
    assert not unexpected, f"Unexpected changed paths since S5 base: {unexpected}"
    print("PASS branch isolation: only Deezer labs, docs, workflows and approved disabled catalogue files changed since S5 base")
    print("D1.9 inventory PASS; semantic review and production integration still pending")

if __name__ == "__main__":
    main()
