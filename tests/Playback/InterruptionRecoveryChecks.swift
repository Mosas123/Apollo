import Foundation

@main
struct InterruptionRecoveryChecks {
    static func main() {
        var checks = 0
        for system in [false, true] {
            for speaker in [false, true] {
                for hasHandoff in [false, true] {
                    for handoff in [false, true] {
                        for desired in [false, true] {
                            let expected = system && !speaker && (handoff || (desired && !hasHandoff))
                            precondition(InterruptionRecoveryPolicy.allowsAutomaticResume(
                                systemAllowsResume: system, speakerBlocked: speaker,
                                handoffAllowed: handoff, hasHandoff: hasHandoff,
                                userWantsPlaying: desired) == expected)
                            checks += 1
                        }
                    }
                }
            }
        }
        func stall(live: Bool = false, playing: Bool = true, pcm: Bool = false,
                   position: Double = 40, baseline: Double = 40, duration: Double = 180) -> Bool {
            InterruptionRecoveryPolicy.shouldRecoverStall(
                isLive: live, reportsPlaying: playing, newPCM: pcm,
                position: position, baseline: baseline, duration: duration)
        }
        precondition(stall())
        precondition(!stall(live: true))
        precondition(!stall(playing: false))
        precondition(!stall(pcm: true))
        precondition(!stall(position: 41))
        precondition(!stall(position: 39))
        precondition(!stall(position: 179, baseline: 179))
        precondition(!stall(duration: 0))
        precondition(!stall(duration: 25))
        precondition(!stall(position: .nan))
        precondition(!stall(baseline: .infinity))
        precondition(!stall(position: 0, baseline: -0.1))
        precondition(!stall(duration: .infinity))
        print("INTERRUPTION_RECOVERY_PASS checks=\(checks + 13)")
    }
}
