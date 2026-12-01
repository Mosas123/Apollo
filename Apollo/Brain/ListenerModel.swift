import Foundation

/// How the listener takes to songs that are new to them.
enum BrainDiscoveryLean: String, Sendable {
    /// New songs get skipped far more than familiar ones.
    case familiar
    /// No clear preference: nothing changes.
    case neutral
    /// New songs do as well as familiar ones.
    case explore
}

/// How careful the first songs of a radio should be.
enum BrainOpeningCaution: String, Sendable {
    case normal
    case safer
    case verySafe
}

/// One thing the brain concluded, with what it rests on.
struct BrainConclusion<Value: Equatable & Sendable>: Equatable, Sendable {
    let value: Value
    /// Outcomes behind it, faded by age.
    let evidence: Double
    /// Why, in plain English (diagnostics only).
    let reason: String
    /// Where it was learned: "overall", "weekday nights"…
    let scope: String
}

/// How much data each conclusion has so far, faded by age. The diagnostics
/// show it while a conclusion is still waiting for enough evidence.
struct BrainEvidence: Equatable, Sendable {
    var radioSongs = 0.0
    var newSongs = 0.0
    var familiarSongs = 0.0
    var openingSongs = 0.0
    var bigJumpSongs = 0.0
    var smallJumpSongs = 0.0
    var controlChanges = 0.0
}

/// The conclusions for one scope (overall, or one moment of the week).
struct ListenerProfile: Equatable, Sendable {
    var discovery: BrainConclusion<BrainDiscoveryLean>?
    var opening: BrainConclusion<BrainOpeningCaution>?
    /// Largest energy jump between two songs the listener takes well.
    var energyTolerance: BrainConclusion<Double>?
    /// "discovery", "variety", "energy" → the value the listener leaves set.
    var controls: [String: BrainConclusion<String>] = [:]
    var evidence = BrainEvidence()

    var isEmpty: Bool {
        discovery == nil && opening == nil && energyTolerance == nil && controls.isEmpty
    }

    /// Each conclusion from `self` when known, otherwise from `fallback`.
    func filling(from fallback: ListenerProfile) -> ListenerProfile {
        var merged = self
        merged.discovery = discovery ?? fallback.discovery
        merged.opening = opening ?? fallback.opening
        merged.energyTolerance = energyTolerance ?? fallback.energyTolerance
        merged.controls = fallback.controls.merging(controls) { _, own in own }
        return merged
    }
}

/// A part of the week the brain learns separately: a time slot, on any day
/// (`weekend` nil), on weekdays or on weekends.
struct BrainMoment: Hashable, Sendable {
    let slot: BrainTimeSlot
    let weekend: Bool?

    static let all: [BrainMoment] = BrainTimeSlot.allCases.flatMap { slot in
        ([nil, false, true] as [Bool?]).map { BrainMoment(slot: slot, weekend: $0) }
    }

    func contains(_ signal: BrainSignal) -> Bool {
        signal.slot == slot && (weekend == nil || signal.weekend == weekend)
    }

    /// "mornings", "weekday nights", "weekend late nights".
    var label: String {
        let slotName: String
        switch slot {
        case .morning: slotName = "mornings"
        case .afternoon: slotName = "afternoons"
        case .night: slotName = "nights"
        case .lateNight: slotName = "late nights"
        }
        switch weekend {
        case nil: return slotName
        case false?: return "weekday \(slotName)"
        case true?: return "weekend \(slotName)"
        }
    }
}

/// What the brain knows about the listener: overall, and per moment of the
/// week when a moment has enough data of its own. Pure; built from the
/// signal log on demand.
struct ListenerModel: Equatable, Sendable {
    let overall: ListenerProfile
    let moments: [BrainMoment: ListenerProfile]
    /// Signals in the log, and how many of them teach.
    let signals: Int
    let teaching: Int
    let builtAt: Date

    static let empty = ListenerModel(
        overall: ListenerProfile(), moments: [:], signals: 0, teaching: 0, builtAt: .distantPast
    )

    /// The conclusions for a moment: its own where it has enough data, then
    /// the time slot on any day, then overall.
    func profile(slot: BrainTimeSlot, weekend: Bool) -> ListenerProfile {
        let exact = moments[BrainMoment(slot: slot, weekend: weekend)] ?? ListenerProfile()
        let slotOnly = moments[BrainMoment(slot: slot, weekend: nil)] ?? ListenerProfile()
        return exact.filling(from: slotOnly.filling(from: overall))
    }
}

/// Outcomes of a group of songs, faded by age.
struct BrainTally: Equatable, Sendable {
    var positive = 0.0
    var negative = 0.0
    /// Songs that ended (completed or skipped).
    var outcomes = 0.0
    var earlySkips = 0.0

    mutating func add(_ kind: BrainSignalKind, weight: Double) {
        switch kind {
        case .complete:
            positive += weight
            outcomes += weight
        case .earlySkip:
            negative += weight
            outcomes += weight
            earlySkips += weight
        case .lateSkip:
            // Often just "enough of this one": a weak no.
            negative += 0.3 * weight
            outcomes += weight
        case .like:
            positive += weight
        case .unlike:
            negative += weight
        case .play, .control:
            break
        }
    }

    /// How well these songs went, 0–1, pulled towards 0.5 when there is
    /// little data.
    var rate: Double { (positive + 1) / (positive + negative + 2) }

    var earlySkipRate: Double { outcomes > 0 ? earlySkips / outcomes : 0 }
}

/// Pure rules that turn signals into conclusions: slowly, with minimum
/// evidence, within the ranges the app already has, and fading with age.
enum ListenerModelPolicy {
    /// A month-old signal counts half.
    static let halfLife: TimeInterval = 30 * 24 * 60 * 60

    // Discovery appetite.
    static let minimumRadioSongs = 40.0
    static let minimumPerGroup = 10.0
    /// New songs go this much worse than familiar ones: Familiar.
    static let familiarGap = 0.3
    /// New songs go about as well (within this) and well in absolute terms: Explore.
    static let exploreGap = 0.1
    static let exploreRate = 0.65

    // Opening.
    static let minimumOpeningSongs = 15.0
    static let saferOpening = 0.25
    static let verySafeOpening = 0.4

    // Energy smoothness.
    static let bigJump = 0.15
    static let smallJump = 0.1
    static let minimumJumpSongs = 10.0
    static let defaultEnergyTolerance = 0.25

    // Control habits.
    /// About three recent settled changes (each fades with age, so three
    /// changes made over a few days weigh a little less than 3).
    static let minimumControlChanges = 2.5
    static let controlShare = 0.6
    /// A change undone sooner than this was a try, not a setting.
    static let controlSettleTime: TimeInterval = 120

    static func weight(of signal: BrainSignal, now: Date) -> Double {
        let age = max(now.timeIntervalSince(signal.at), 0)
        return pow(0.5, age / halfLife)
    }

    /// The whole model. Signals from sessions marked "don't learn" are
    /// counted but teach nothing.
    static func build(from signals: [BrainSignal], now: Date) -> ListenerModel {
        let teaching = signals.filter(\.counts)
        var moments: [BrainMoment: ListenerProfile] = [:]
        for moment in BrainMoment.all {
            let subset = teaching.filter { moment.contains($0) }
            guard !subset.isEmpty else { continue }
            let momentProfile = profile(from: subset, now: now, scope: moment.label)
            if !momentProfile.isEmpty {
                moments[moment] = momentProfile
            }
        }
        return ListenerModel(
            overall: profile(from: teaching, now: now, scope: "overall"),
            moments: moments,
            signals: signals.count,
            teaching: teaching.count,
            builtAt: now
        )
    }

    /// The conclusions one set of signals supports.
    static func profile(from signals: [BrainSignal], now: Date, scope: String) -> ListenerProfile {
        var familiar = BrainTally()
        var new = BrainTally()
        var opening = BrainTally()
        var bigJumps = BrainTally()
        var smallJumps = BrainTally()
        for signal in signals {
            let faded = weight(of: signal, now: now)
            if let ring = signal.ring {
                if ring >= 2 {
                    new.add(signal.kind, weight: faded)
                } else {
                    familiar.add(signal.kind, weight: faded)
                }
                if signal.inOpening {
                    opening.add(signal.kind, weight: faded)
                }
            }
            if let jump = signal.energyJump {
                if jump >= bigJump {
                    bigJumps.add(signal.kind, weight: faded)
                } else if jump < smallJump {
                    smallJumps.add(signal.kind, weight: faded)
                }
            }
        }

        var profile = ListenerProfile()
        profile.evidence.radioSongs = familiar.outcomes + new.outcomes
        profile.evidence.newSongs = new.outcomes
        profile.evidence.familiarSongs = familiar.outcomes
        profile.evidence.openingSongs = opening.outcomes
        profile.evidence.bigJumpSongs = bigJumps.outcomes
        profile.evidence.smallJumpSongs = smallJumps.outcomes
        profile.discovery = discoveryLean(new: new, familiar: familiar, scope: scope)
        profile.opening = openingCaution(opening, scope: scope)
        profile.energyTolerance = energyTolerance(big: bigJumps, small: smallJumps, scope: scope)
        let habits = controlHabits(signals, now: now, scope: scope)
        profile.controls = habits.conclusions
        profile.evidence.controlChanges = habits.changes
        return profile
    }

    // MARK: - Conclusions

    static func discoveryLean(
        new: BrainTally,
        familiar: BrainTally,
        scope: String
    ) -> BrainConclusion<BrainDiscoveryLean>? {
        let total = new.outcomes + familiar.outcomes
        guard total >= minimumRadioSongs,
              new.outcomes >= minimumPerGroup,
              familiar.outcomes >= minimumPerGroup else { return nil }
        let gap = familiar.rate - new.rate
        let lean: BrainDiscoveryLean
        if gap >= familiarGap {
            lean = .familiar
        } else if gap <= exploreGap, new.rate >= exploreRate {
            lean = .explore
        } else {
            lean = .neutral
        }
        let reason = "new songs went \(percent(new.rate)) vs familiar \(percent(familiar.rate)) "
            + "(\(count(total)) radio songs)"
        return BrainConclusion(value: lean, evidence: total, reason: reason, scope: scope)
    }

    static func openingCaution(_ opening: BrainTally, scope: String) -> BrainConclusion<BrainOpeningCaution>? {
        guard opening.outcomes >= minimumOpeningSongs else { return nil }
        let rate = opening.earlySkipRate
        let caution: BrainOpeningCaution
        if rate >= verySafeOpening {
            caution = .verySafe
        } else if rate >= saferOpening {
            caution = .safer
        } else {
            caution = .normal
        }
        let reason = "skipped \(percent(rate)) of opening songs within 30 s (\(count(opening.outcomes)) songs)"
        return BrainConclusion(value: caution, evidence: opening.outcomes, reason: reason, scope: scope)
    }

    static func energyTolerance(big: BrainTally, small: BrainTally, scope: String) -> BrainConclusion<Double>? {
        guard big.outcomes >= minimumJumpSongs, small.outcomes >= minimumJumpSongs else { return nil }
        let difference = big.earlySkipRate - small.earlySkipRate
        let tolerance: Double
        if difference >= 0.25 {
            tolerance = 0.15
        } else if difference >= 0.12 {
            tolerance = 0.2
        } else {
            tolerance = defaultEnergyTolerance
        }
        let reason = "skipped \(percent(big.earlySkipRate)) after a big energy jump vs "
            + "\(percent(small.earlySkipRate)) after a small one"
        return BrainConclusion(
            value: tolerance,
            evidence: big.outcomes + small.outcomes,
            reason: reason,
            scope: scope
        )
    }

    /// One radio control change, read from a signal's detail.
    private struct ControlChange {
        let control: String
        let value: String
        let at: Date
        let weight: Double
    }

    /// The value each radio control is left on. A change undone within
    /// `controlSettleTime` doesn't count.
    static func controlHabits(
        _ signals: [BrainSignal],
        now: Date,
        scope: String
    ) -> (conclusions: [String: BrainConclusion<String>], changes: Double) {
        let changes = signals
            .filter { $0.kind == .control }
            .compactMap { signal -> ControlChange? in
                let parts = (signal.detail ?? "").split(separator: "=", maxSplits: 1).map(String.init)
                guard parts.count == 2, !parts[0].isEmpty, !parts[1].isEmpty else { return nil }
                return ControlChange(
                    control: parts[0],
                    value: parts[1],
                    at: signal.at,
                    weight: weight(of: signal, now: now)
                )
            }
            .sorted { $0.at < $1.at }

        var votes: [String: [String: Double]] = [:]
        var settled = 0.0
        for (index, change) in changes.enumerated() {
            let next = changes[(index + 1)...].first { $0.control == change.control }
            if let next, next.at.timeIntervalSince(change.at) < controlSettleTime { continue }
            votes[change.control, default: [:]][change.value, default: 0] += change.weight
            settled += change.weight
        }

        var conclusions: [String: BrainConclusion<String>] = [:]
        for (control, values) in votes {
            let total = values.values.reduce(0, +)
            guard total >= minimumControlChanges,
                  let top = values.max(by: { $0.value < $1.value || ($0.value == $1.value && $0.key > $1.key) }),
                  top.value / total >= controlShare else { continue }
            let reason = "left on \(top.key) in \(percent(top.value / total)) of changes (\(count(total)))"
            conclusions[control] = BrainConclusion(value: top.key, evidence: total, reason: reason, scope: scope)
        }
        return (conclusions, settled)
    }

    // MARK: - Formatting

    static func percent(_ value: Double) -> String { "\(Int((value * 100).rounded()))%" }

    static func count(_ value: Double) -> String { "\(Int(value.rounded()))" }
}
