//
//  Equalizer.swift
//  Apollo
//
//  Created by 686udjie on 20/08/2026.
//

import Foundation

/// The native ApoloEngine five-band centres. Keep the graph and presets
/// aligned with the actual DSP, not a retired ten-band filter.
let equalizerFrequencies: [Double] = [60, 240, 1_000, 3_500, 10_000]

enum ApolloEqualizerPolicy {
    private static let legacyFrequencies: [Double] = [60, 120, 250, 500, 1000, 2000, 4000, 8000, 12000, 16000]

    private static func clamp(_ value: Double) -> Double {
        value.isFinite ? min(equalizerMaxGain, max(equalizerMinGain, value)) : 0
    }

    /// Approximate the previous curve in log-frequency space. Do not present
    /// this conversion as an identical ten-band acoustic response.
    static func nativeGains(_ values: [Double]) -> [Double] {
        if values.count == equalizerFrequencies.count { return values.map(clamp) }
        guard values.count == legacyFrequencies.count else {
            return Array(repeating: 0, count: equalizerFrequencies.count)
        }
        let gains = values.map(clamp)
        return equalizerFrequencies.map { frequency in
            guard let upper = legacyFrequencies.firstIndex(where: { $0 >= frequency }) else {
                return gains.last ?? 0
            }
            if upper == 0 || legacyFrequencies[upper] == frequency { return gains[upper] }
            let lower = upper - 1
            let fraction = log(frequency / legacyFrequencies[lower]) /
                log(legacyFrequencies[upper] / legacyFrequencies[lower])
            return clamp(gains[lower] + (gains[upper] - gains[lower]) * fraction)
        }
    }

    static func activeGains(enabled: Bool, values: [Double]) -> [Double] {
        enabled ? nativeGains(values) : Array(repeating: 0, count: equalizerFrequencies.count)
    }
}

/// Gain bounds in dB, matching standard's ±12 dB range.
let equalizerMinGain: Double = -12
let equalizerMaxGain: Double = 12

struct EqualizerPreset: Identifiable, Hashable {
    let id: String
    let name: String
    let gains: [Double]
}

enum EqualizerPresets {
    /// The built-in presets. Gains are dB values for `equalizerFrequencies`.
    static let all: [EqualizerPreset] = [
        EqualizerPreset(id: "flat", name: "Flat", gains: ApolloEqualizerPolicy.nativeGains([0, 0, 0, 0, 0, 0, 0, 0, 0, 0])),
        EqualizerPreset(id: "bassBoost", name: "Bass Boost", gains: ApolloEqualizerPolicy.nativeGains([7, 6, 4, 2, 1, 0, 0, 0, 0, 0])),
        EqualizerPreset(id: "bassReducer", name: "Bass Reducer", gains: ApolloEqualizerPolicy.nativeGains([-7, -6, -4, -2, -1, 0, 0, 0, 0, 0])),
        EqualizerPreset(id: "trebleBoost", name: "Treble Boost", gains: ApolloEqualizerPolicy.nativeGains([0, 0, 0, 0, 0, 1, 2, 4, 6, 7])),
        EqualizerPreset(id: "trebleReducer", name: "Treble Reducer", gains: ApolloEqualizerPolicy.nativeGains([0, 0, 0, 0, 0, -1, -2, -4, -6, -7])),
        EqualizerPreset(id: "vShape", name: "V-Shape", gains: ApolloEqualizerPolicy.nativeGains([6, 5, 3, 1, 0, 0, 1, 3, 5, 6])),
        EqualizerPreset(id: "rock", name: "Rock", gains: ApolloEqualizerPolicy.nativeGains([5, 4, 2, 0, -1, -1, 0, 2, 4, 5])),
        EqualizerPreset(id: "pop", name: "Pop", gains: ApolloEqualizerPolicy.nativeGains([-1, 0, 1, 3, 3, 2, 1, 0, -1, -1])),
        EqualizerPreset(id: "hiphop", name: "Hip-Hop", gains: ApolloEqualizerPolicy.nativeGains([6, 5, 3, 1, 0, 0, 1, 2, 3, 4])),
        EqualizerPreset(id: "electronic", name: "Electronic", gains: ApolloEqualizerPolicy.nativeGains([5, 4, 3, 1, 0, 1, 2, 3, 4, 5])),
        EqualizerPreset(id: "jazz", name: "Jazz", gains: ApolloEqualizerPolicy.nativeGains([3, 2, 1, 2, 1, 0, 1, 2, 3, 4])),
        EqualizerPreset(id: "classical", name: "Classical", gains: ApolloEqualizerPolicy.nativeGains([4, 3, 2, 1, 0, 0, 1, 2, 3, 4])),
        EqualizerPreset(id: "acoustic", name: "Acoustic", gains: ApolloEqualizerPolicy.nativeGains([4, 3, 2, 1, 0, 0, 1, 2, 3, 4])),
        EqualizerPreset(id: "vocal", name: "Vocal", gains: ApolloEqualizerPolicy.nativeGains([-2, -1, 0, 1, 3, 4, 3, 1, 0, -2])),
        EqualizerPreset(id: "loudness", name: "Loudness", gains: ApolloEqualizerPolicy.nativeGains([4, 3, 2, 1, 0, 1, 2, 3, 4, 5]))
    ]
}
