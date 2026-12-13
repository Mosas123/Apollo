import Foundation

@main
struct QualityUpgradeChecks {
    enum Tier: CaseIterable {
        case lossy, lossless, hiRes, atmos
    }

    static func main() {
        var checks = 0
        for candidate in Tier.allCases {
            for current in Tier.allCases {
                for cd in [false, true] {
                    for off in [false, true] where !(cd && off) {
                        for atmos in [false, true] {
                            for hiRes in [false, true] {
                                let result = PlaybackQualityUpgradePolicy.prefersUpgrade(
                                    upgradeAtmos: candidate == .atmos, currentAtmos: current == .atmos,
                                    upgradeLossless: candidate == .lossless || candidate == .hiRes,
                                    currentLossless: current == .lossless || current == .hiRes,
                                    upgradeHiRes: candidate == .hiRes, currentHiRes: current == .hiRes,
                                    upgradeRate: 320000, currentRate: 160000,
                                    cdMode: cd, offMode: off, preferAtmos: atmos, preferHiRes: hiRes)
                                let expected: Bool
                                switch (candidate, current) {
                                case (_, .atmos): expected = false
                                case (.atmos, _): expected = atmos && !cd && !off
                                case (.hiRes, .lossy), (.hiRes, .lossless): expected = hiRes && !cd
                                case (.lossless, .lossy), (.lossy, .lossy): expected = true
                                default: expected = false
                                }
                                precondition(result == expected)
                                checks += 1
                            }
                        }
                    }
                }
            }
        }
        for candidate in [-1, 0, 128000, 320000] {
            for current in [-1, 0, 128000, 320000] {
                let result = PlaybackQualityUpgradePolicy.prefersUpgrade(
                    upgradeAtmos: false, currentAtmos: false,
                    upgradeLossless: false, currentLossless: false,
                    upgradeHiRes: false, currentHiRes: false,
                    upgradeRate: candidate, currentRate: current,
                    cdMode: false, offMode: false, preferAtmos: false, preferHiRes: false)
                precondition(result == (candidate > max(0, current)))
                checks += 1
            }
        }
        print("QUALITY_UPGRADE_PASS checks=\(checks)")
    }
}
