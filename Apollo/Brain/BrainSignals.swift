import Foundation
import Observation

/// The brain's single way in. Every play, skip, like and radio control goes
/// through here with its context (which screen it came from, the radio ring,
/// the time of day) and lands in `BrainSignalLog`, on the device.
///
/// "Don't learn from this session" lives here too: music for sleep, kids or
/// a party plays normally but doesn't shape recommendations.
@MainActor
@Observable
final class BrainSignals {
    static let shared = BrainSignals()

    /// The listener asked not to learn from the current session. A new
    /// queue starts learning again.
    var sessionExcluded = false

    /// Whether the current session may teach anything.
    var learns: Bool { !sessionExcluded }

    /// Where the current queue was started from.
    @ObservationIgnored private(set) var queueSurface = BrainSurface.other

    private init() {}

    /// A regular queue replaced the previous one.
    func queueStarted(context: String?) {
        queueSurface = BrainSurface.classify(context: context, tabIndex: AppRouter.shared.selectedTabIndex)
        sessionExcluded = false
    }

    func record(_ kind: BrainSignalKind, song: SongItem) {
        // Podcasts don't say anything about music taste.
        guard song.contentKind != .episode, !song.videoId.hasPrefix("podcast:") else { return }
        // Whatever plays, from anywhere, isn't recommended again today.
        if kind == .play {
            Task { await BrainFatigueStore.shared.record([song], shelf: .played) }
        }
        var signal = makeSignal(kind, songKey: RadioKeys.key(song), artistKeys: RadioKeys.artistKeys(song))
        let radio = RadioSession.shared
        if radio.isActive {
            let context: RadioSession.SignalContext = radio.signalContext(for: song)
            signal.ring = context.ring
            signal.inOpening = context.inOpening
            signal.energyJump = context.energyJump
        }
        Task { await BrainSignalLog.shared.append(signal) }
    }

    /// A radio control changed: "discovery=explore", "variety=varied"…
    func recordControl(_ detail: String) {
        var signal = makeSignal(.control, songKey: "", artistKeys: [])
        signal.detail = detail
        Task { await BrainSignalLog.shared.append(signal) }
    }

    private func makeSignal(_ kind: BrainSignalKind, songKey: String, artistKeys: [String]) -> BrainSignal {
        let now = Date()
        let moment = BrainSignalPolicy.moment(of: now, calendar: .current)
        let radio = RadioSession.shared
        let surface = radio.isActive ? (radio.isAutoplay ? BrainSurface.autoplay : .radio) : queueSurface
        return BrainSignal(
            kind: kind,
            at: now,
            songKey: songKey,
            artistKeys: artistKeys,
            surface: surface,
            slot: moment.slot,
            weekend: moment.weekend,
            counts: learns
        )
    }
}
