import Foundation

/// What the brain has learned, in plain numbers: shown behind developer
/// mode and copied as an English report for bug reports. Pure.
struct BrainDiagnostics: Equatable, Sendable {
    struct Section: Equatable, Sendable {
        let title: String
        let lines: [String]
    }

    let sections: [Section]

    static let empty = BrainDiagnostics(.empty)

    init(_ model: ListenerModel, blocks: BrainBlocks = BrainBlocks()) {
        var sections: [Section] = []
        sections.append(Section(title: "Signals", lines: [
            "Kept on this iPhone: \(model.signals)",
            "Teaching: \(model.teaching) · from sessions marked \"don't learn\": \(model.signals - model.teaching)",
            "Never recommended: \(blocks.summary)"
        ]))
        sections.append(Section(title: "Overall", lines: Self.lines(for: model.overall)))

        let moments = BrainMoment.all.compactMap { moment -> String? in
            guard let profile = model.moments[moment] else { return nil }
            return "\(moment.label): \(Self.summary(profile))"
        }
        sections.append(Section(
            title: "Moments",
            lines: moments.isEmpty ? ["none yet: each moment needs enough data of its own"] : moments
        ))
        self.sections = sections
    }

    var report: String {
        let body = sections.map { section in
            ([section.title] + section.lines.map { "  " + $0 }).joined(separator: "\n")
        }
        return (["Apollo brain report"] + body).joined(separator: "\n\n")
    }

    /// Every conclusion with its reason, or how far it is from having one.
    static func lines(for profile: ListenerProfile) -> [String] {
        let evidence = profile.evidence
        let count = ListenerModelPolicy.count
        var lines: [String] = []

        if let discovery = profile.discovery {
            lines.append("Discovery: \(discovery.value.rawValue) — \(discovery.reason)")
        } else {
            lines.append(
                "Discovery: learning (\(count(evidence.radioSongs)) of "
                    + "\(count(ListenerModelPolicy.minimumRadioSongs)) radio songs; "
                    + "new \(count(evidence.newSongs)), familiar \(count(evidence.familiarSongs)), "
                    + "\(count(ListenerModelPolicy.minimumPerGroup)) of each needed)"
            )
        }

        if let opening = profile.opening {
            lines.append("Opening: \(opening.value.rawValue) — \(opening.reason)")
        } else {
            lines.append(
                "Opening: learning (\(count(evidence.openingSongs)) of "
                    + "\(count(ListenerModelPolicy.minimumOpeningSongs)) opening songs)"
            )
        }

        if let tolerance = profile.energyTolerance {
            lines.append("Energy tolerance: \(String(format: "%.2f", tolerance.value)) — \(tolerance.reason)")
        } else {
            let needed = count(ListenerModelPolicy.minimumJumpSongs)
            lines.append(
                "Energy tolerance: learning (\(count(evidence.bigJumpSongs)) of \(needed) songs after a big jump, "
                    + "\(count(evidence.smallJumpSongs)) of \(needed) after a small one)"
            )
        }

        if profile.controls.isEmpty {
            lines.append("Controls: no clear habit yet (\(count(evidence.controlChanges)) settled changes)")
        } else {
            for control in profile.controls.keys.sorted() {
                guard let habit = profile.controls[control] else { continue }
                lines.append("Control \(control): \(habit.value) — \(habit.reason)")
            }
        }
        return lines
    }

    /// One line per moment: "discovery familiar · opening safer · variety=varied".
    static func summary(_ profile: ListenerProfile) -> String {
        var parts: [String] = []
        if let discovery = profile.discovery {
            parts.append("discovery \(discovery.value.rawValue)")
        }
        if let opening = profile.opening {
            parts.append("opening \(opening.value.rawValue)")
        }
        if let tolerance = profile.energyTolerance {
            parts.append("energy tolerance \(String(format: "%.2f", tolerance.value))")
        }
        for control in profile.controls.keys.sorted() {
            guard let habit = profile.controls[control] else { continue }
            parts.append("\(control)=\(habit.value)")
        }
        return parts.joined(separator: " · ")
    }
}
