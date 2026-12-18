#!/usr/bin/env bash
set -euo pipefail
cd "$(git rev-parse --show-toplevel)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/Sources/StorageLab"
for source in \
  Apollo/Catalog/CatalogArtistIdentityPolicy.swift \
  Apollo/Catalog/CatalogReleaseIdentityPolicy.swift \
  Apollo/Catalog/CatalogRecordingIdentityPolicy.swift \
  Apollo/Catalog/CatalogIdentityRequestScope.swift \
  Apollo/Catalog/CatalogVerifiedIdentity.swift \
  Apollo/Catalog/CatalogIdentityResolver.swift \
  Apollo/Catalog/MusicBrainz/MusicBrainzArtistReleaseHints.swift \
  Apollo/Catalog/Deezer/DeezerArtistReleaseExpansion.swift \
  Apollo/Catalog/Apple/AppleCatalogClient.swift \
  Apollo/Catalog/Apple/AppleReleaseIdentity.swift \
  Apollo/Catalog/MusicBrainz/MusicBrainzReleaseIdentity.swift \
  Apollo/Catalog/MusicBrainz/MusicBrainzClient.swift \
  Apollo/Catalog/MusicBrainz/MusicBrainzTagPolicy.swift \
  Apollo/Radio/RadioDiscoveryCache.swift \
  Apollo/Catalog/CatalogModels.swift \
  Apollo/Catalog/CatalogProvider.swift \
  Apollo/Catalog/Deezer/DeezerCatalogueCore.swift \
  Apollo/Catalog/Deezer/DeezerAdvancedSearch.swift \
  Apollo/Catalog/Deezer/DeezerDiscovery.swift \
  Apollo/Catalog/Deezer/DeezerApolloSearchAdapter.swift \
  Apollo/Catalog/Deezer/DeezerRecordingEvidence.swift \
  Apollo/Catalog/Deezer/DeezerArtistIdentityEvidence.swift \
  Apollo/Catalog/CatalogueCarrierMatching.swift \
  Apollo/Core/MusicSources/MusicCatalog.swift \
  Apollo/Core/Metadata/TextMatch.swift \
  Apollo/Core/Metadata/MusicVersionPolicy.swift \
  Apollo/Database/CatalogVerifiedIdentityPersistence.swift \
  Apollo/Database/DatabaseMigrations.swift \
  Apollo/Database/DatabaseSchema.swift \
  scripts/metadata-identity/VerifiedIdentityStorageLab.swift \
  ; do
  cp "$source" "$work/Sources/StorageLab/"
done
cat > "$work/Package.swift" <<'EOF'
// swift-tools-version: 6.0
import PackageDescription
let package = Package(
    name: "StorageLab",
    platforms: [.macOS(.v15)],
    dependencies: [.package(url: "https://github.com/groue/GRDB.swift.git",
                            revision: "92a554cd0d5e8d67cb18993c6054e73fe42c066c")],
    targets: [.executableTarget(name: "StorageLab",
        dependencies: [.product(name: "GRDB", package: "GRDB.swift")])]
)
EOF
swift run --package-path "$work" -j 4 StorageLab
