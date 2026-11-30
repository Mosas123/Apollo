import Foundation

/// What the brain suggests for a new radio, from the listener's profile for
/// this moment of the week. A profile without conclusions gives exactly
/// Radio v2: Mixed, Balanced, the normal opening and today's fluency. Pure.
///
/// Manual controls always win: the session only applies the tuning while
/// the listener hasn't touched the controls.
struct RadioBrainPlan: Equatable, Sendable {
    var tuning = RadioTuning()
    var opening = RadioOpening.normal
    var maxJump = RadioEnergyPolicy.maxJump
    /// What changed and why, for the diagnostics. Empty when nothing did.
    var notes: [String] = []

    static let neutral = RadioBrainPlan()

    init() {}

    init(profile: ListenerProfile) {
        // Discovery: the value the listener keeps choosing beats the lean.
        if let habit = profile.controls["discovery"], let value = RadioDiscovery(rawValue: habit.value) {
            tuning.discovery = value
            if value != .balanced {
                notes.append("discovery \(value.rawValue): the listener leaves it there (\(habit.scope))")
            }
        } else if let lean = profile.discovery {
            switch lean.value {
            case .familiar:
                tuning.discovery = .familiar
            case .explore:
                tuning.discovery = .explore
            case .neutral:
                break
            }
            if tuning.discovery != .balanced {
                notes.append("discovery \(tuning.discovery.rawValue): \(lean.reason) (\(lean.scope))")
            }
        }

        if let habit = profile.controls["variety"], let value = RadioVariety(rawValue: habit.value) {
            tuning.variety = value
            if value != .balanced {
                notes.append("variety \(value.rawValue): the listener leaves it there (\(habit.scope))")
            }
        }

        if let caution = profile.opening {
            switch caution.value {
            case .normal:
                break
            case .safer:
                opening = .safer
            case .verySafe:
                opening = .verySafe
            }
            if opening != .normal {
                notes.append("opening \(caution.value.rawValue): \(caution.reason) (\(caution.scope))")
            }
        }

        if let tolerance = profile.energyTolerance, tolerance.value < RadioEnergyPolicy.maxJump {
            maxJump = tolerance.value
            let limit = String(format: "%.2f", maxJump)
            notes.append("energy jumps up to \(limit): \(tolerance.reason) (\(tolerance.scope))")
        }
    }

    /// One line for the diagnostics.
    var summary: String {
        notes.isEmpty ? "no changes, not enough data yet (plays as Radio v2)" : notes.joined(separator: " · ")
    }
}
