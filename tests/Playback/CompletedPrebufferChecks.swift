import Foundation

@main
struct CompletedPrebufferChecks {
    static func main() {
        var cases = 0
        for mode in ["auto", "high", "lossless", "cd", "standard", "low", "off"] {
            for addon in [false, true] {
                for prefers in [false, true] {
                    for age in [-1.0, 0, 89, 90, 239, 240, 255, 3600, .infinity, .nan] {
                        let expected = age.isFinite && age >= 0 && prefers
                            && (mode == "high" || (mode == "auto" && !addon))
                        precondition(CompletedPrebufferPolicy.mayReuse(mode: mode, hasAddonPreference: addon,
                            prefers320: prefers, client: "jiosaavn", quality: "JioSaavn 320", age: age) == expected)
                        cases += 1
                    }
                }
            }
        }
        for client in ["jiosaavn", "addon", "qobuz", "VISIONOS"] {
            for quality in ["JioSaavn 320", "Lossless", "JioSaavn Atmos", "JioSaavn Hi-Res", "JioSaavn Lossless"] {
                for duration in [-1.0, 0, 1, 600, 601, .infinity, .nan] {
                    let expected = client == "jiosaavn" && quality == "JioSaavn 320"
                        && duration.isFinite && duration > 0 && duration <= 600
                    precondition(CompletedPrebufferPolicy.mayJoin(client: client, quality: quality, duration: duration) == expected)
                    cases += 1
                }
                precondition(CompletedPrebufferPolicy.mayReuse(mode: "high", hasAddonPreference: false,
                    prefers320: true, client: client, quality: quality, age: 255)
                    == (client == "jiosaavn" && quality == "JioSaavn 320"))
                cases += 1
            }
        }
        precondition(CompletedPrebufferPolicy.waitSeconds == 0.9)
        print("COMPLETED_PREBUFFER_POLICY_PASS cases=\(cases)")
    }
}
