#!/usr/bin/env bash
set -euo pipefail
cd "$(dirname "$0")/../../.."
# The extractor lives beside the PM labs, under scripts/deezer-d3-routing/pm01.
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT
source=Apollo/Core/MusicAddons/AddonSourceResolver.swift
client=Apollo/Core/MusicAddons/MusicAddonClient.swift
{
  printf 'import Foundation\nenum AddonSourceResolver {\n'
  sed -n '/^    private struct Criteria: Sendable {/,/^    }$/p' "$source" | sed 's/private struct Criteria/struct Criteria/'
  sed -n '/^    private static func canonicalRejection(/,/^    }$/p; /^    private static func verified(/,/^    }$/p; /^    private static func filterAlbumTracks(/,/^    }$/p; /^    private static func matchesEditionHint(/,/^    }$/p; /^    private static func candidateRejection(/,/^    }$/p; /^    private static func positiveISRC(/,/^    }$/p; /^    private static func score(/,/^    }$/p' "$source" | sed 's/private static func/static func/'
  printf '    static func searchFilter(_ found: [AddonTrack], criteria: Criteria, preferAtmos: Bool, preferHiRes: Bool) -> ([AddonTrack], [String:Int]) {\n'
  sed -n '/^        var reasons: \[String: Int\] = \[:\]$/,/^        if let id = criteria.canonicalID {$/p' "$source" | sed '$d'
  printf '        return (accepted, reasons)\n    }\n}\n'
  sed -n '/^enum EclipseRecordingIdentity {/,/^}$/p; /^struct AddonTrack: Sendable, Equatable {/,/^}$/p; /^enum AddonStreamQuality: String, Sendable {/,/^}$/p; /^struct AddonStream: Sendable {/,/^}$/p' "$client"
  sed -n '/^private enum AddonSearchQualityHint {/,/^}$/p' "$client" | sed 's/private enum AddonSearchQualityHint/enum AddonSearchQualityHint/'
} > "$tmp/Actual.swift"
swiftc -swift-version 6 -warnings-as-errors -parse-as-library \
  Apollo/Core/Metadata/TextMatch.swift Apollo/Core/Metadata/MusicVersionPolicy.swift \
  Apollo/Settings/MusicQualityMode.swift Apollo/Core/MusicAddons/AddonStreamQualityPolicy.swift \
  "$tmp/Actual.swift" scripts/deezer-d3-routing/pm01/R7AddonQualityLab.swift -o "$tmp/r7-quality"
"$tmp/r7-quality"
# Confirm the exercised override is wired through actual automatic search and stream tiers.
grep -Fq 'requestedQuality: criteria.canonicalArtists == nil ? nil : .high' "$source"
grep -Fq 'criteria.canonicalArtists == nil ? nil : searchPolicy.requestedQuality' "$source"
grep -Fq 'client.search(query, limit: 20, requestedQuality: requestedQuality)' "$source"
grep -Fq 'AddonSearchQualityHint.item(requestedQuality: requestedQuality)' "$client"
grep -Fq 'quality: .high,' "$source"
grep -Fq 'AddonStreamQualityPolicy.acceptsHighFallback(stream)' "$source"
grep -Fq 'policy.accepts(stream)' "$source"
echo 'R7_QUALITY_WIRING_PASS'
