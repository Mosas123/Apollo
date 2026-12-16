#!/usr/bin/env python3
"""Check the simplified catalogue integration; independent source/binary audits remain."""
from pathlib import Path

root = Path("Apollo")
runtime = "\n".join(p.read_text() for p in root.rglob("*.swift"))
build = Path("build_ipa.sh").read_text()
for removed in (
    "DeezerOwnedPlaybackAsset", "DeezerScopedStreamCandidate",
    "DeezerMediaAdmission", "DeezerSourceTransportScope",
    "DeezerIndependentAudioPreparation", "DeezerAuthorizedMediaTransport",
    "CatalogueAddonResolution", "CatalogueAddonShortlist",
    "CatalogueAddonCorroboration", "DeezerQueuePlaybackIntent",
    "APOLLO_APPROVED_SCOPE_PLIST", "APOLLO_DEEZER_METADATA_BETA",
):
    assert removed not in runtime + build, f"retired parallel path: {removed}"
for path, anchors in {
    "Audio/PlaybackManager.swift": ["resolveCatalogueSong", "resolveFromNetwork", "playNetworkResult", "resolveGaplessSource"],
    "Audio/PlayerController/PlayerController.swift": ["enqueueApoloNext", "playWithApolo"],
    "Services/DownloadManager.swift": ["downloadSource(for:", "LocalAudioFilePolicy", "DeezerPlaybackBoundary.route"],
    "Catalog/Deezer/DeezerNativeTransport.swift": ["validateResponse", "publicDevelopmentEndpoints"],
    "Home/HomeViewModel.swift": ["loadDeezer"],
    "Search/SearchViewModel.swift": ["fetchDeezerResults"],
}.items():
    source = (root / path).read_text()
    for anchor in anchors:
        assert anchor in source, f"{path}: missing {anchor}"
project = Path("Apollo.xcodeproj/project.pbxproj").read_text()
assert "revision = 6b6a77a79dac85a7d70b2078b8c4bd801192c913;" in project
print("SIMPLIFIED_CATALOGUE_INTEGRATION_PASS (source checks; not playback proof)")
