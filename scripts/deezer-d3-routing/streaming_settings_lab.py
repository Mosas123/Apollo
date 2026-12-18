#!/usr/bin/env python3
"""Compile the actual tier properties without requiring iOS frameworks."""
import pathlib
import subprocess
import tempfile

source = pathlib.Path("Apollo/Settings/SettingsStore.swift").read_text()

def property_source(name):
    start = source.index("    var " + name + ":")
    opening = source.index("{", start)
    depth = 0
    for end in range(opening, len(source)):
        if source[end] == "{":
            depth += 1
        elif source[end] == "}":
            depth -= 1
            if depth == 0:
                return source[start:end + 1]
    raise AssertionError("unclosed property: " + name)

actual = "\n".join(property_source(name) for name in (
    "wifiStreamingTier", "activeStreamingTier", "activeStreamingMode",
    "activeStreamingAllowsLossless", "activeStreamingPreferHiRes",
))
harness = """
import Foundation
protocol SettingsOption {}
@MainActor final class NetworkStatus {
    static let shared = NetworkStatus()
    var isCellular = false
}
@MainActor final class ActualTierSelection {
    var musicQualityMode: MusicQualityMode = .high
    var preferHiRes = false
    var losslessEnabled = true
    var cellularStreaming: StreamingTier = .highQuality
""" + actual + """
}
@main struct Lab {
    @MainActor static func main() {
        let s = ActualTierSelection()
        for isCellular in [false, true] {
            NetworkStatus.shared.isCellular = isCellular
            for tier in [StreamingTier.highQuality, .lossless, .auto] {
                for enabled in [false, true] {
                    for hires in [false, true] {
                        s.losslessEnabled = enabled
                        s.preferHiRes = hires
                        if isCellular { s.cellularStreaming = tier }
                        else { s.wifiStreamingTier = tier }
                        let expected: StreamingTier = !enabled && tier == .lossless ? .highQuality : tier
                        precondition(s.activeStreamingTier == expected)
                        precondition(s.activeStreamingMode == (expected == .auto ? .auto : expected == .lossless ? .lossless : .high))
                        precondition(s.activeStreamingAllowsLossless == (enabled && tier != .highQuality))
                        precondition(s.activeStreamingPreferHiRes == (enabled && hires && tier != .highQuality))
                    }
                }
            }
        }
        for tier in [StreamingTier.highEfficiency, .highQuality, .lossless, .hiRes, .auto] {
            for master in [false,true] {
                for saved in [false,true] {
                    let migrated = StreamingTier.migrateAudioLimits(cellular:tier,lossless:master,explicitHiRes:saved)
                    precondition(migrated.hiRes == (master && (saved || tier == .hiRes)))
                    precondition(migrated.cellular == (!master && tier.requiresLossless ? .highQuality : tier == .hiRes ? .lossless : tier))
                }
            }
        }
        print("STREAMING_TIER_SELECTION_PASS Auto, Wi-Fi/cellular, independent opt-ins")
    }
}
"""
with tempfile.TemporaryDirectory() as directory:
    file = pathlib.Path(directory) / "StreamingTierLab.swift"
    exe = pathlib.Path(directory) / "tier-lab"
    file.write_text(harness)
    subprocess.run(["swiftc", "-swift-version", "6", "-warnings-as-errors", "-parse-as-library",
                    "Apollo/Settings/AudioModeSettings.swift", "Apollo/Settings/MusicQualityMode.swift",
                    str(file), "-o", str(exe)], check=True)
    subprocess.run([str(exe)], check=True)
