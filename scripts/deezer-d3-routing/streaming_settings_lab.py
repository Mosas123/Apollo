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
    "activeStreamingPreferHiRes",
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
            for tier in [StreamingTier.highQuality, .lossless, .hiRes] {
                if isCellular { s.cellularStreaming = tier }
                else { s.wifiStreamingTier = tier }
                precondition(s.activeStreamingTier == tier)
                precondition(s.activeStreamingMode == (tier == .highQuality ? .high : .lossless))
                precondition(s.activeStreamingPreferHiRes == (tier == .hiRes))
                if !isCellular && tier == .lossless {
                    precondition(s.musicQualityMode == .lossless && !s.preferHiRes)
                }
                s.losslessEnabled = false
                precondition(s.activeStreamingMode == .high && !s.activeStreamingPreferHiRes)
                s.losslessEnabled = true
            }
        }
        // Existing installations that saved Auto in the Wi-Fi Lossless
        // picker still render as Lossless and now take the strict route.
        NetworkStatus.shared.isCellular = false
        s.musicQualityMode = .auto
        s.preferHiRes = false
        precondition(s.activeStreamingTier == .lossless)
        precondition(s.activeStreamingMode == .lossless && !s.activeStreamingPreferHiRes)
        print("STREAMING_TIER_SELECTION_PASS Wi-Fi/cellular, old Auto, master opt-out")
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
