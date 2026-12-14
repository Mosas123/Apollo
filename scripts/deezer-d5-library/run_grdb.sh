#!/usr/bin/env bash
set -euo pipefail
ROOT="$(git rev-parse --show-toplevel)"
cd "$ROOT"
WORK="$(mktemp -d)"
trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/Sources/LibraryTransactionsLab"
cat > "$WORK/Package.swift" <<'SWIFT'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "DeezerLibraryGRDBLab",
    platforms: [.macOS(.v15)],
    dependencies: [
        .package(url: "https://github.com/groue/GRDB.swift.git", revision: "92a554cd0d5e8d67cb18993c6054e73fe42c066c")
    ],
    targets: [
        .executableTarget(name: "LibraryTransactionsLab",
            dependencies: [.product(name: "GRDB", package: "GRDB.swift")])
    ]
)
SWIFT
python3 - <<'PY'
import json
from pathlib import Path
pin = next(p for p in json.loads(Path("Apollo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved").read_text())["pins"] if p["identity"] == "grdb.swift")
assert pin["state"]["revision"] == "92a554cd0d5e8d67cb18993c6054e73fe42c066c"
print("Verified app GRDB revision", pin["state"]["revision"])
PY
sources=(
  Apollo/Catalog/CatalogModels.swift
  Apollo/Catalog/CatalogProvider.swift
  Apollo/Catalog/Deezer/DeezerCatalogueCore.swift
  Apollo/Catalog/Deezer/DeezerAdvancedSearch.swift
  Apollo/Catalog/Deezer/DeezerDiscovery.swift
  Apollo/Catalog/Deezer/DeezerApolloSearchAdapter.swift
  Apollo/Catalog/Deezer/DeezerRecordingEvidence.swift
  Apollo/Catalog/CatalogueCarrierMatching.swift
  Apollo/Catalog/Deezer/DeezerPlaybackBoundary.swift
  Apollo/Catalog/Deezer/DeezerLibraryIdentity.swift
  Apollo/Catalog/Deezer/DeezerLibrarySnapshot.swift
  Apollo/Catalog/Deezer/DeezerLibraryTransactions.swift
  Apollo/Catalog/Deezer/DeezerLibraryExport.swift
  Apollo/Core/MusicSources/MusicCatalog.swift
  Apollo/Core/Metadata/TextMatch.swift
  Apollo/Core/Metadata/MusicVersionPolicy.swift
  Apollo/Database/DatabaseMigrations.swift
  Apollo/Database/DatabaseSchema.swift
  Apollo/Database/Entities/SongEntity.swift
  Apollo/Database/Entities/PlaylistEntity.swift
  Apollo/Database/Entities/PlaylistSongMap.swift
  scripts/deezer-d5-library/LibraryTransactionsLab.swift
)
for source in "${sources[@]}"; do
  cp "$source" "$WORK/Sources/LibraryTransactionsLab/"
done
swift run --package-path "$WORK" LibraryTransactionsLab
