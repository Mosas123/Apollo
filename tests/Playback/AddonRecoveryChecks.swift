import Foundation

@main
struct AddonRecoveryChecks {
    static func main() {
        var count = 0
        func check(_ condition: @autoclosure () -> Bool, _ label: String) {
            precondition(condition(), label)
            count += 1
        }
        let flac = AddonRecoveryQuality(badge: "Lossless", lossless: "FLAC · CD")
        let hi = AddonRecoveryQuality(badge: "Lossless", lossless: "FLAC · Hi-Res")
        let atmos = AddonRecoveryQuality(badge: "Dolby Atmos", lossless: nil)
        let high = AddonRecoveryQuality(badge: "High", lossless: nil)
        let standard = AddonRecoveryQuality(badge: "Standard", lossless: nil)
        let unknown = AddonRecoveryQuality(badge: nil, lossless: nil)
        let qualities = [flac, hi, atmos, high, standard, unknown]
        let badges: [String?] = [nil, "Standard", "High", "Lossless", "Dolby Atmos"]
        let labels: [String?] = [nil, "FLAC", "FLAC · CD", "FLAC · Hi-Res"]
        for (index, old) in qualities.enumerated() {
            for badge in badges {
                for label in labels {
                    for mime in ["audio/flac", "audio/mp4", "audio/eac3", "audio/flac; codecs=flac"] {
                        let isFlac = mime.hasPrefix("audio/flac")
                        let expected: Bool
                        switch index {
                        case 0: expected = badge == "Lossless" && isFlac && (label == "FLAC · CD" || label == "FLAC · Hi-Res")
                        case 1: expected = badge == "Lossless" && isFlac && label == "FLAC · Hi-Res"
                        case 2: expected = badge == "Dolby Atmos" && label == nil
                        case 3: expected = badge == "High" || badge == "Lossless"
                        case 4: expected = badge == "Standard" || badge == "High" || badge == "Lossless"
                        default: expected = false
                        }
                        check(old.accepts(badge: badge, lossless: label, mime: mime) == expected, "quality")
                    }
                }
            }
        }
        for quality in qualities {
            for explicit in [false, true] {
                for permitted in [false, true] {
                    for tapDuringDrain in [false, true] {
                        var state = AddonFailureRecovery(videoId: "addon:test", generation: 44, quality: quality)
                        let first = UUID()
                        let second = UUID()
                        check(state.begin(explicit: explicit, permitted: permitted, token: first) == nil, "draining")
                        if tapDuringDrain { state.requestManualWhileDraining() }
                        check(state.finishDrain() == tapDuringDrain, "drain manual intent")
                        check(state.matches("addon:test", 44) && !state.matches("addon:test", 45)
                            && !state.matches("addon:other", 44), "identity")
                        let ticket = state.begin(explicit: explicit, permitted: permitted, token: first)
                        check((ticket != nil) == permitted, "permission")
                        if let ticket {
                            check(state.owns(ticket), "owner")
                            check(state.begin(explicit: true, permitted: true, token: second) == nil, "duplicate")
                            state.failAgain(quality: standard)
                            check(!state.owns(ticket) && state.quality == quality, "stale failure retains quality")
                            state.complete(ticket, loaded: true)
                            check(state.phase == .draining, "stale completion")
                            _ = state.finishDrain()
                            check(state.begin(explicit: false, permitted: true, token: second) == nil, "auto budget")
                            let retry = state.begin(explicit: true, permitted: true, token: second)!
                            check(state.owns(retry) && !state.owns(ticket), "manual retry")
                            state.complete(retry, loaded: false)
                            check(state.phase == .ready, "terminal retryable")
                            let final = state.begin(explicit: true, permitted: true, token: UUID())!
                            state.complete(final, loaded: true)
                            check(state.phase == .loaded, "loaded")
                            state.failAgain(quality: quality)
                            _ = state.finishDrain()
                            check(state.begin(explicit: false, permitted: true, token: UUID()) == nil, "one auto per selection")
                        }
                    }
                }
            }
        }
        print("ADDON_RECOVERY_POLICY_PASS cases=\(count)")
    }
}
