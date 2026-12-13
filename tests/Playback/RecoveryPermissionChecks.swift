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
        print("RECOVERY_PERMISSION_PASS checks=\(checks)")
    }
}
