import Foundation

@main
struct RecoveryPermissionChecks {
    static func main() {
        var checks = 0
        for desired in [false, true] {
            for paused in [false, true] {
                for interrupted in [false, true] {
                    for pending in [false, true] {
                        let suspended = PlaybackPausePolicy.recoveryIsSuspended(
                            desiredPlaying: desired, explicitlyPaused: paused,
                            interruptionActive: interrupted, activationPending: pending)
                        precondition(suspended == !(desired && !paused && !interrupted && !pending))
                        checks += 1
                    }
                }
            }
        }
        for mask in 0..<32 {
            let desired = mask & 1 != 0
            let interrupted = mask & 2 != 0
            let pending = mask & 4 != 0
            let handoff = mask & 8 != 0
            let manual = mask & 16 != 0
            for pausedGeneration: Int? in [nil, 6, 7] {
                let allowed = PlaybackPausePolicy.allowsAutomaticQueueAdvance(
                    generation: 7, explicitlyPausedGeneration: pausedGeneration,
                    desiredPlaying: desired, interruptionActive: interrupted,
                    activationPending: pending, handoffPending: handoff,
                    manualPlayRequired: manual)
                precondition(allowed == (mask == 1 && pausedGeneration != 7))
                checks += 1
            }
        }
        print("RECOVERY_PERMISSION_PASS checks=\(checks)")
    }
}
