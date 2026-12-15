import Foundation

@main struct EqualizerPolicyLab {
    static func main() {
        let flat = [Double](repeating: 0, count: 5)
        precondition(equalizerFrequencies == [60, 240, 1_000, 3_500, 10_000])
        precondition(ApolloEqualizerPolicy.nativeGains([1, 2, 3, 4, 5]) == [1, 2, 3, 4, 5])
        precondition(ApolloEqualizerPolicy.nativeGains([Double](repeating: 2, count: 10)) == [Double](repeating: 2, count: 5))
        let legacy = ApolloEqualizerPolicy.nativeGains([1, 2, 3, 4, 5, 6, 7, 8, 9, 10])
        precondition(legacy.count == 5 && legacy[0] == 1 && legacy[2] == 5)
        precondition(legacy[1] > 2 && legacy[1] < 3 && legacy[3] > 6 && legacy[3] < 7)
        precondition(ApolloEqualizerPolicy.activeGains(enabled:false,values:[1,2,3,4,5]) == flat)
        precondition(ApolloEqualizerPolicy.nativeGains([.nan,.infinity,-99,99,0]) == [0,0,-12,12,0])
        precondition(ApolloEqualizerPolicy.nativeGains([1,2]) == flat)
        precondition(EqualizerPresets.all.count == 15)
        precondition(EqualizerPresets.all.allSatisfy { $0.gains.count == 5 && $0.gains.allSatisfy { (-12...12).contains($0) } })
        print("NATIVE_EQ_POLICY PASS five bands, presets, legacy migration, bypass and bounds")
    }
}
