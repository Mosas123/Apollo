import Foundation

@main
struct RadioLongSessionChecks {
    static func main() {
        let anchor = RadioWavePolicy.adjustment(elapsed: 10 * 60)
        precondition(anchor.phase == "anchor")
        precondition(anchor.discovery < 0)
        let expand = RadioWavePolicy.adjustment(elapsed: 35 * 60)
        precondition(expand.phase == "expand")
        precondition(expand.discovery > 0)
        let ret = RadioWavePolicy.adjustment(elapsed: 55 * 60)
        precondition(ret.phase == "return")

        precondition(!RadioFatiguePolicy.adjustment(
            elapsed: 60 * 60, recentSkips: 8, recentTracks: 10
        ).fatigued)
        precondition(!RadioFatiguePolicy.adjustment(
            elapsed: 3 * 60 * 60, recentSkips: 2, recentTracks: 10
        ).fatigued)
        let tired = RadioFatiguePolicy.adjustment(
            elapsed: 3 * 60 * 60, recentSkips: 8, recentTracks: 10
        )
        precondition(tired.fatigued)
        precondition(tired.discovery > 0)
        precondition(tired.energy < 0)

        var tuning = RadioTuning()
        let sleep = RadioUsageMode.sleep.applied(to: tuning)
        precondition(sleep.energy < tuning.energy)
        let store = RadioUsageMode.store.applied(to: tuning)
        precondition(store.artistVariety > tuning.artistVariety)

        let stay = RadioPreset.stay.applied(to: tuning)
        let explore = RadioPreset.explore.applied(to: tuning)
        precondition(stay.discovery < explore.discovery)
        precondition(explore.artistVariety > stay.artistVariety)
        print("RadioLongSessionChecks passed")
    }
}
