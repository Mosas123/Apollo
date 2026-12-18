//
//  PlayerController.swift
//  Apollo
//
//  Created by 686udjie on 28/06/2026.
//

import Foundation
import ApolloTube
import ApoloEngine
import Synchronization
import MediaPlayer
import Combine
import AVFoundation
import UIKit

// MARK: - PlayerController
private struct AudioSelectionState: Sendable {
    var currentVideoId: String?
    var pendingVideoId: String?
    var desiredPlaying = false
}

/// Exact verified resolution associated with a single prepared native item.
struct PreparedCatalogueSource: Sendable {
    let ownership: PreparedCatalogueOwnership
    let result: PlaybackResult
    let url: URL
    let sourceName: String
    let qualityLabel: String?
    let losslessLabel: String?
}

@MainActor
final class PlayerController {
    static let shared = PlayerController()

    nonisolated private let sharedState = Mutex(AudioSelectionState())

    /// MainActor-safe reads for external consumers (e.g. SponsorBlock).
    var currentVideoId: String? { sharedState.withLock { $0.currentVideoId } }
    var pendingVideoId: String? { sharedState.withLock { $0.pendingVideoId } }

    /// `UIImage` is not Sendable, but `MPMediaItemArtwork`'s request handler runs
    /// on a background queue. Wrap the rendered image so the `@Sendable` handler
    /// can capture it without inheriting `@MainActor` isolation.
    private final class SendableArtwork: @unchecked Sendable {
        let image: UIImage
        init(_ image: UIImage) { self.image = image }
    }

    /// Builds the artwork on a nonisolated context so its request handler closure
    /// does not inherit `@MainActor` isolation (which traps under Swift 6).
    private nonisolated static func makeArtwork(from image: UIImage) -> MPMediaItemArtwork {
        let box = SendableArtwork(image)
        return MPMediaItemArtwork(boundsSize: image.size) { _ in box.image }
    }

    var currentLoudnessDb: Double?
    struct PendingMetadata {
        let title: String
        let artist: String?
        let videoId: String
        let artists: [YTArtist]
        let thumbnailUrl: String?
    }

    /// Deferred title/artwork metadata, applied when the renderer actually starts the
    /// new file so the UI never shows a new title while the
    /// previous song is still audibly playing.
    private var pendingMetadata: PendingMetadata?
    private var wasPlayingBeforeInterruption = false
    private var interruptedPlaybackIdentity: (id: String?, generation: Int)?
    /// An iOS-denied activation must not become a fake Play. Retry only for
    /// this selection after the foreground is active or a fresh user Play.
    private var pendingAudioSessionResume: (id: String?, generation: Int)?
    private var headsetHandoffIntent: AudioRouteHandoffIntent?
    /// Route-bound permission for an explicit user Play if iOS sends an
    /// interruption begin on unplug but never sends the matching end.
    /// Never authorizes automatic speaker playback.
    private var unplugManualPlayPermit: HeadphoneUnplugManualPlayPermit?
    private var audioInterruptionRevision: UInt64 = 0
    private var apoloAudioInterruptionActive = false {
        didSet {
            if oldValue != apoloAudioInterruptionActive {
                audioInterruptionRevision &+= 1
            }
        }
    }
    /// The route at the start of the CURRENT interruption. Without a route
    /// change, an explicit foreground Play can safely ask iOS to reactivate.
    private var interruptionRouteGeneration: UInt64?
    /// Set only by a direct user song-selection entry point, not autoplay,
    /// queue EOF, delayed loads, or engine fallback.
    private var explicitRecoverySelection: (id: String, generation: Int)?
    private var apoloLastInterruptionEndedAt: Date?
    /// Ignore stale route notifications and avoid overriding a newer Play/Pause.
    private var routeChangeGeneration: UInt64 = 0
    private var playbackCommandGeneration: UInt64 = 0
    /// A real user Pause fences every delayed load for this selection,
    /// including source recovery. An unrelated new selection can still play.
    private var explicitlyPausedSelectionGeneration: Int?
    private var explicitlyPausedSelectionVideoId: String?
    private var lastStartedSelectionGeneration: Int?
    private var lastStartedSelectionVideoId: String?
    var wantsPlayback: Bool { sharedState.withLock { $0.desiredPlaying } }
    private func userPauseGeneration(for videoId: String?) -> Int? {
        guard PlaybackPausePolicy.pauseApplies(
            generation: NowPlaying.shared.playbackGeneration,
            pausedGeneration: explicitlyPausedSelectionGeneration,
            pausedID: explicitlyPausedSelectionVideoId,
            selectedID: videoId,
            isResolvingSelection: NowPlaying.shared.isResolvingNext
        ) else { return nil }
        return explicitlyPausedSelectionGeneration
    }
    var isExplicitlyPausedForCurrentSelection: Bool {
        userPauseGeneration(for: NowPlaying.shared.videoId)
            == NowPlaying.shared.playbackGeneration
    }
    private var isAudioSessionResumePendingForCurrentSelection: Bool {
        guard let pending = pendingAudioSessionResume else { return false }
        return pending.id == NowPlaying.shared.videoId
            && pending.generation == NowPlaying.shared.playbackGeneration
    }
    func wantsPlaybackForSelection(videoId: String) -> Bool {
        PlaybackPausePolicy.shouldPlay(
            generation: NowPlaying.shared.playbackGeneration,
            explicitlyPausedGeneration: userPauseGeneration(for: videoId),
            desiredPlaying: wantsPlayback,
            isNewSelection: lastStartedSelectionGeneration != NowPlaying.shared.playbackGeneration
                || lastStartedSelectionVideoId != videoId,
            isEngineFallback: false
        )
    }
    var canAdvanceQueueAutomatically: Bool {
        PlaybackPausePolicy.allowsAutomaticQueueAdvance(
            generation: NowPlaying.shared.playbackGeneration,
            explicitlyPausedGeneration: userPauseGeneration(for: NowPlaying.shared.videoId),
            desiredPlaying: wantsPlayback,
            interruptionActive: apoloAudioInterruptionActive,
            activationPending: isAudioSessionResumePendingForCurrentSelection,
            handoffPending: headsetHandoffIntent != nil,
            manualPlayRequired: unplugManualPlayPermit != nil
        )
    }
    /// Resolve can fail before play() sets desiredPlaying for a new selection.
    /// Unlike EOF, recovery may use that fresh selection's intent, but not
    /// while interruption, deferred activation or headset privacy protection
    /// is withholding playback.
    var canRecoverAfterSourceFailure: Bool {
        guard let selected = NowPlaying.shared.videoId else { return false }
        return canRecoverAfterSourceFailure(selectionID: selected)
    }

    func canRecoverAfterSourceFailure(selectionID: String) -> Bool {
        guard !apoloAudioInterruptionActive,
              !isAudioSessionResumePendingForCurrentSelection,
              headsetHandoffIntent == nil,
              unplugManualPlayPermit == nil,
              explicitlyPausedSelectionGeneration != NowPlaying.shared.playbackGeneration else { return false }
        return wantsPlaybackForSelection(videoId: selectionID)
    }
    // Diagnostics only. Never used to decide when to resume or fall back.
    private var recoveryID: UInt64 = 0
    private var recoveryBegin: TimeInterval?
    private var recoveryEnd: TimeInterval?
    private var recoveryPositionAtEnd: TimeInterval?
    private var recoveryAdvanced = false
    private var recoveryPCMBaseline: (generation: UInt64, selection: Int, revision: UInt64, command: UInt64, source: UInt64, seek: UInt64, route: UInt64, position: TimeInterval, started: ContinuousClock.Instant)?
    private var recoveryPCMObserved = false
    private var recoveryObservedState: String?

    let playState = CurrentValueSubject<State, Never>(.stopped)
    var nowPlayingInfo = [String: Any]()
    /// Temporary volume (0…1) used to mask the lossless hot-swap. `nil` means
    /// follow the user setting.
    private var volumeOverride: Double?
    private var pendingSeek: (target: TimeInterval, deadline: Date)?
    private var seekRequestSerial: UInt64 = 0
    private var recentCompletedApoloSeek: (target: TimeInterval, deadline: ContinuousClock.Instant, selection: Int, source: UInt64, backend: UInt64, serial: UInt64)?
    private var apoloSeekWorker: Task<Void, Never>?
    private var apoloSeekWorkerToken: UUID?
    private var apoloSeekWatchdog: Task<Void, Never>?
    private weak var apoloSeekExecutingBackend: ApoloAudioBackend?
    private weak var apoloInitialSeekBackend: ApoloAudioBackend?
    private weak var apoloLoadingBackend: ApoloAudioBackend?
    private var apoloInitialSeekWatchdog: Task<Void, Never>?
    private var queuedApoloSeek: (target: TimeInterval, serial: UInt64, selection: Int, source: UInt64, backend: UInt64, id: String?)?
    private var metadataDebounceTask: Task<Void, Never>?

    // Opt-in audio-only beta. Apollo retains queue, system commands and session.
    private var apoloBackend: ApoloAudioBackend?
    private var activeStagedCarrier: StagedCatalogueCarrier?
    private var preparedStagedCarrier: StagedCatalogueCarrier?
    private var preparedCatalogueSource: PreparedCatalogueSource?
    private var preparedManualEnqueueCount = 0
    private var manualPreparedAdvanceID: String?
    private final class RetiredBackend {
        weak var backend: ApoloAudioBackend?
        init(_ backend: ApoloAudioBackend) { self.backend = backend }
    }
    private var retiredApoloBackends: [RetiredBackend] = []
    private let retiredApoloBackendLimit = 2
    private var apoloUpgradeToken: UUID?

    private var activeBackendHasPendingOperation: Bool {
        guard let backend = apoloBackend else { return false }
        return apoloSeekExecutingBackend === backend
            || apoloInitialSeekBackend === backend
            || apoloLoadingBackend === backend
    }

    private func canAllocateApoloBackend(replacingActive: Bool = false) -> Bool {
        retiredApoloBackends.removeAll { $0.backend == nil }
        return RendererAdmissionPolicy.allowsAllocation(
            retained: retiredApoloBackends.count,
            pendingRetirement: replacingActive && activeBackendHasPendingOperation,
            stagedReservation: apoloUpgradeToken != nil,
            limit: retiredApoloBackendLimit
        )
    }
    private var apoloIsActive = false
    private var apoloGeneration: UInt64 = 0
    /// Every explicit source load, not only queue-owned intents, receives a
    /// serial token. Older async operations cannot publish onto a new load.
    private var playRequestSerial: UInt64 = 0
    private var apoloMonitorTask: Task<Void, Never>?
    private var apoloTrackingTask: Task<Void, Never>?
    var isApoloActive: Bool { apoloIsActive }

    /// True only when the active backend (ApoloEngine) is loaded with
    /// the track currently selected in `NowPlaying`, no skip/resolve is in
    /// flight, and no file load is pending. While a skip is resolving or
    /// loading, the backend still holds the previous song's `time-pos` and
    /// `duration`.
    var isBackendAlignedWithSelection: Bool {
        guard !NowPlaying.shared.isResolvingNext,
              !NowPlaying.shared.hasFailedCatalogueSelection,
              let selected = NowPlaying.shared.videoId else { return false }
        let (active, pending) = sharedState.withLock {
            ($0.currentVideoId, $0.pendingVideoId)
        }
        guard pending == nil else { return false }
        return active == selected
    }

    /// The currently requested catalogue track owns a loaded decoder only
    /// after its own load (including ABA selections) has completed.
    func hasLoadedCatalogueSelection(id: String, generation: Int) -> Bool {
        let (active, pending) = sharedState.withLock {
            ($0.currentVideoId, $0.pendingVideoId)
        }
        return CatalogueSelectionTransition.hasLoadedSelection(id: id, generation: generation,
            activeID: active, pendingID: pending, startedID: lastStartedSelectionVideoId,
            startedGeneration: lastStartedSelectionGeneration, backendActive: apoloIsActive)
    }

    /// Called synchronously by the queue before a catalogue metadata change.
    /// This is not user Pause; the new generation may still start normally.
    func prepareCatalogueSelection() {
        guard currentVideoId != nil || pendingVideoId != nil else { return }
        setPaused(true, forceBackendCommand: true, systemRecovery: true)
        setVolumeOverride(nil)
    }

    var currentTime: TimeInterval {
        guard isBackendAlignedWithSelection else { return 0 }
        let rawPos = apoloBackend?.currentTime ?? 0
        if let seek = pendingSeek {
            if Date() < seek.deadline, abs(rawPos - seek.target) > 0.5 {
                return seek.target
            }
            pendingSeek = nil
        }
        return rawPos
    }

    var duration: TimeInterval {
        guard isBackendAlignedWithSelection else { return NowPlaying.shared.duration }
        return max(apoloBackend?.duration ?? 0, NowPlaying.shared.duration)
    }

    enum State: Equatable { case stopped, playing, paused }

    private init() {
        assertAudioSession()
        setupRemoteCommands()
        observeInterruptions()
        observeAudioSessionReset()
    }

    /// Radio titles come from whichever engine actually owns playback.
    /// Never read a stale ApoloEngine ICY title from the preceding station.
    func icyTitle() -> String? {
        let selectedID = NowPlaying.shared.videoId
        let (activeID, pendingID) = sharedState.withLock {
            ($0.currentVideoId, $0.pendingVideoId)
        }
        guard RadioBackgroundMetadataPolicy.mayReadICY(
            isRadio: NowPlaying.shared.playbackKind == .radio,
            selectedStationID: selectedID,
            activeStationID: activeID,
            pendingStationID: pendingID
        ) else { return nil }
        return apoloIsActive ? apoloBackend?.liveTitle : nil
    }
}

// MARK: - Playback

extension PlayerController {
    /// Called immediately after the user selects a track. The generation
    /// fences out a delayed resolver or a later automatic queue advance.
    func markExplicitSelectionForInterruptionRecovery(
        videoId: String, generation: Int
    ) {
        guard apoloAudioInterruptionActive else { return }
        explicitRecoverySelection = (id: videoId, generation: generation)
        traceRecovery("explicitTrackSelectionMarked")
    }

    /// Ignore only truly identical, already-playing/connecting radio requests.
    /// This guard precedes all source-load serial and AVPlayer teardown work.
    private func shouldSuppressDuplicateLiveRadioLoad(
        url: URL,
        videoId: String?
    ) -> Bool {
        guard videoId?.hasPrefix(NowPlaying.radioPrefix) == true else { return false }
        let isApoloLoadingOrPlaying: Bool
        switch apoloBackend?.state {
        case .some(.loading), .some(.playing):
            isApoloLoadingOrPlaying = true
        default:
            isApoloLoadingOrPlaying = false
        }
        let activeSession = LiveRadioDuplicateRequestPolicy.ActiveSession(
            stationID: currentVideoId,
            streamURL: NowPlaying.shared.currentStreamURL.flatMap(URL.init(string:)),
            apoloActive: apoloIsActive,
            isLoadingOrPlaying: isApoloLoadingOrPlaying,
            desiredPlaying: sharedState.withLock { $0.desiredPlaying },
            isInterrupted: apoloAudioInterruptionActive
        )
        let shouldSuppress = LiveRadioDuplicateRequestPolicy.shouldSuppress(
            requestedID: videoId,
            requestedURL: url,
            active: activeSession
        )
        if shouldSuppress {
            // No request serial/metadata/AVPlayerItem modification.
            Log.player.info("RADIO_DUPLICATE_SUPPRESSED videoId=\(videoId ?? "nil")")
        }
        return shouldSuppress
    }
    @MainActor
    func play(
        url: String,
        title: String? = nil,
        artist: String? = nil,
        videoId: String? = nil,
        duration: TimeInterval? = nil,
        artists: [YTArtist] = [],
        loudnessDb: Double? = nil,
        thumbnailUrl: String? = nil,
        losslessLabel: String? = nil,
        qualityLabel: String? = nil,
        startAt: TimeInterval = 0,
        intentGeneration: Int? = nil,
        sourceMIMEType: String? = nil,
        isAtmos: Bool = false,
        bypassSponsorBlock: Bool = false,
        addonRecoveryTicket: AddonRecoveryTicket? = nil,
        expectedScope: StreamCache.SessionScope? = nil,
        canonicalSourceURL: String? = nil
    ) async {
        guard !Task.isCancelled else { return }
        if let expectedScope {
            guard await InnerTubeClient.apolloShared.streamSessionSnapshot().scope == expectedScope,
                  !Task.isCancelled else { return }
        }
        if let intentGeneration,
           intentGeneration != NowPlaying.shared.playbackGeneration {
            Log.player.info(
                "PLAY_INTENT drop gen=\(intentGeneration) current=\(NowPlaying.shared.playbackGeneration) videoId=\(videoId ?? "nil")"
            )
            return
        }
        if let ticket = addonRecoveryTicket {
            guard !Task.isCancelled, NowPlaying.shared.ownsAddonRecovery(ticket),
                  canRecoverAfterSourceFailure else { return }
        }
        let candidateURL = URL(string: url)
        if let candidateURL,
           shouldSuppressDuplicateLiveRadioLoad(
               url: candidateURL,
               videoId: videoId
           ) {
            return
        }
        playRequestSerial &+= 1
        let requestSerial = playRequestSerial
        guard let url = candidateURL else {
            Log.player.error("Invalid playback source URL")
            return
        }
        let currentSelectionGeneration = NowPlaying.shared.playbackGeneration
        let traceGeneration = intentGeneration ?? currentSelectionGeneration
        PlaybackPerf.step(
            generation: traceGeneration,
            "playerControllerPlay",
            videoId: videoId,
            detail: "renderer=ApoloEngine"
        )
        let isNewSelection = lastStartedSelectionGeneration != currentSelectionGeneration
            || lastStartedSelectionVideoId != videoId
        let shouldPlay = PlaybackPausePolicy.shouldPlay(
            generation: currentSelectionGeneration,
            explicitlyPausedGeneration: userPauseGeneration(for: videoId),
            desiredPlaying: wantsPlayback,
            isNewSelection: isNewSelection,
            isEngineFallback: false
        )
        lastStartedSelectionGeneration = currentSelectionGeneration
        lastStartedSelectionVideoId = videoId
        sharedState.withLock { $0.desiredPlaying = shouldPlay }
        Log.player.info(
            "PLAYBACK_INTENT load gen=\(currentSelectionGeneration) fresh=\(isNewSelection) desired=\(shouldPlay)"
        )

        // SponsorBlock may await its segment prefetch. Do not change the
        // displayed title, stream quality or progress until the request still
        // owns the player after that asynchronous boundary.
        var skipStart: Double = 0
        if !bypassSponsorBlock,
           SponsorBlock.skipsIntroAtStart,
           MusicPlaybackIdentity.isYouTube(videoId) {
            let sbStart = PlaybackPerf.now()
            skipStart = await SponsorBlockIntegration.shared.preloadedStartOffset(for: videoId)
            PlaybackPerf.step(
                generation: traceGeneration,
                "sponsorBlockOffset",
                videoId: videoId,
                stepMs: PlaybackPerf.elapsedMs(since: sbStart),
                detail: "skipStart=\(String(format: "%.2f", skipStart))"
            )
        }
        if let expectedScope {
            guard await InnerTubeClient.apolloShared.streamSessionSnapshot().scope == expectedScope else { return }
        }
        guard !Task.isCancelled else { return }
        if let intentGeneration,
           intentGeneration != NowPlaying.shared.playbackGeneration {
            Log.player.info(
                "PLAY_INTENT drop post-await gen=\(intentGeneration) current=\(NowPlaying.shared.playbackGeneration) videoId=\(videoId ?? "nil")"
            )
            return
        }
        guard PlaybackIntentGuard.isLatest(
            serial: requestSerial, latestSerial: playRequestSerial
        ) else {
            Log.player.info(
                "PLAY_INTENT drop superseded source request videoId=\(videoId ?? "nil") serial=\(requestSerial)"
            )
            return
        }
        if let ticket = addonRecoveryTicket {
            guard !Task.isCancelled, NowPlaying.shared.ownsAddonRecovery(ticket),
                  canRecoverAfterSourceFailure else { return }
        }
        if let videoId, let title, videoId != NowPlaying.shared.videoId {
            NowPlaying.shared.beginTransition(to: videoId)
            pendingMetadata = PendingMetadata(
                title: title,
                artist: artist,
                videoId: videoId,
                artists: artists,
                thumbnailUrl: thumbnailUrl
            )
            NowPlaying.shared.videoId = videoId
        }
        guard NowPlaying.shared.videoId == videoId else { return }
        if ForegroundInterruptionRecoveryPolicy.matchesExplicitSelection(
            expectedID: explicitRecoverySelection?.id,
            expectedGeneration: explicitRecoverySelection?.generation,
            currentID: videoId,
            currentGeneration: NowPlaying.shared.playbackGeneration,
            desiredPlaying: wantsPlayback
        ) {
            explicitRecoverySelection = nil
            if apoloAudioInterruptionActive {
                // A fresh song tap is a user Play intent, not an automatic
                // interruption resume. Reactivate before the new renderer
                // is loaded so it doesn't inherit a permanently paused state.
                _ = attemptExplicitInterruptionActivation(
                    reason: "explicitTrackSelectionAfterInterruption"
                )
            }
        }
        if headsetHandoffIntent?.playbackID != videoId {
            // A new selection supersedes any old Bluetooth handoff.
            headsetHandoffIntent = nil
        }
        if apoloAudioInterruptionActive {
            // A new song selected during interruption is the latest intent.
            interruptedPlaybackIdentity = (
                id: videoId, generation: NowPlaying.shared.playbackGeneration
            )
            wasPlayingBeforeInterruption = true
        }

        currentLoudnessDb = loudnessDb
        NowPlaying.shared.losslessFormatLabel = losslessLabel
        NowPlaying.shared.isLosslessStream = losslessLabel != nil
        NowPlaying.shared.qualityBadgeLabel = qualityLabel ?? losslessLabel
        NowPlaying.shared.currentStreamURL = url.absoluteString
        NowPlaying.shared.currentLosslessLabel = losslessLabel
        activeStagedCarrier = StagedCatalogueCarrier(videoId:videoId,playbackURL:url,sourceURL:canonicalSourceURL)
        preparedStagedCarrier = nil
        preparedCatalogueSource = nil
        preparedManualEnqueueCount = 0

        // The three Apolo beta routes are independent. Apollo still owns
        // queue, session and remote commands. Podcasts are finite/seekeable;
        // only the radio route uses Apolo.loadLive.
        let playbackKind = NowPlaying.shared.playbackKind
        let isLiveRadio = playbackKind == .radio
        if isLiveRadio {
            NowPlaying.shared.radioPlaybackStatus = .connecting
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if canAllocateApoloBackend(replacingActive: true),
           (isLiveRadio
                ? ["http", "https"].contains(scheme)
                : ["file", "http", "https"].contains(scheme)) {
            // A station is a continuous live session: no intro skip or
            // saved playback position may be applied to it.
            var playbackStart = isLiveRadio ? 0 : (startAt > 0 ? startAt : skipStart)
            if !isLiveRadio, startAt == 0,
               let resume = NowPlaying.shared.takeResumePosition(for: videoId),
               resume > 5,
               resume < (duration ?? .greatestFiniteMagnitude) - 5 {
                playbackStart = resume
            }
            await playWithApolo(
                url: url,
                videoId: videoId,
                title: title,
                artist: artist,
                duration: duration,
                startAt: playbackStart,
                sourceMIMEType: sourceMIMEType,
                isAtmos: isAtmos,
                isLiveRadio: isLiveRadio,
                selectionGeneration: traceGeneration
            )
            return
        }
        // No alternate renderer. Report only a current selection failure.
        finishAudioFailure(videoId: videoId, failedStreamURL: url.absoluteString)
    }

    func seek(to time: TimeInterval) {
        // Live stations and unresolved selections cannot safely seek.
        guard NowPlaying.shared.playbackKind != .radio,
              time.isFinite, isBackendAlignedWithSelection else { return }
        let duration = NowPlaying.shared.duration
        let target = duration.isFinite && duration > 0
            ? min(max(0, time), duration) : max(0, time)
        seekRequestSerial &+= 1
        recentCompletedApoloSeek = nil
        let serial = seekRequestSerial
        let selection = NowPlaying.shared.playbackGeneration
        let sourceSerial = playRequestSerial
        let selectedID = NowPlaying.shared.videoId
        NowPlaying.shared.clearInterruptedPlayback()
        pendingSeek = (target, Date().addingTimeInterval(1.5))
        NowPlaying.shared.currentTime = target
        if apoloIsActive {
            queuedApoloSeek = (target, serial, selection, sourceSerial, apoloGeneration, selectedID)
            if apoloSeekWorker == nil {
                let token = UUID()
                apoloSeekWorkerToken = token
                apoloSeekWorker = Task { @MainActor [weak self] in
                    await self?.drainApoloSeeks(token: token)
                }
            }
            return
        }
        pendingSeek = nil
        updateNowPlayingProgress()
    }

    // At most one backend seek is in flight and one latest target is queued.
    // Do not cancel-and-replace an already executing backend seek: cancellation
    // alone cannot guarantee that the engine has stopped mutating its timeline.
    private func drainApoloSeeks(token: UUID) async {
        defer {
            if apoloSeekWorkerToken == token {
                apoloSeekWorker = nil
                apoloSeekWorkerToken = nil
                apoloSeekExecutingBackend = nil
            }
        }
        while apoloSeekWorkerToken == token, let request = queuedApoloSeek {
            queuedApoloSeek = nil
            guard ownsApoloSeek(request), let backend = apoloBackend else { continue }
            apoloSeekExecutingBackend = backend
            armApoloSeekWatchdog(token: token, generation: request.backend, selection: request.selection, source: request.source, id: request.id)
            await backend.seek(to: request.target)
            guard apoloSeekWorkerToken == token else { return }
            apoloSeekWatchdog?.cancel()
            apoloSeekWatchdog = nil
            apoloSeekExecutingBackend = nil
            guard ownsApoloSeek(request), apoloBackend === backend else { continue }
            recentCompletedApoloSeek = (request.target, ContinuousClock.now + .seconds(2), request.selection, request.source, request.backend, request.serial)
            updateNowPlayingProgress()
        }
    }

    // Retire the seek worker before reusing or replacing a source. An
    // in-flight seek retains its old backend until it returns; that backend
    // must never be reused for the next load.
    private func retireApoloSeekWorker() {
        recentCompletedApoloSeek = nil
        apoloSeekWatchdog?.cancel()
        apoloSeekWatchdog = nil
        queuedApoloSeek = nil
        apoloSeekWorkerToken = nil
        apoloSeekWorker?.cancel()
        apoloSeekWorker = nil
        apoloSeekExecutingBackend = nil
    }

    // Bound the app's wait, not the engine's internal operation. Recovery
    // retires the old instance; it does not assume cancellation stops it.
    private func armApoloSeekWatchdog(token: UUID, generation: UInt64, selection: Int, source: UInt64, id: String?) {
        apoloSeekWatchdog?.cancel()
        apoloSeekWatchdog = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            var budget = SeekWatchdogBudget(limit: .seconds(30))
            while true {
                guard let self, !Task.isCancelled,
                      self.apoloSeekWorkerToken == token,
                      self.apoloIsActive, self.apoloGeneration == generation,
                      self.playRequestSerial == source,
                      NowPlaying.shared.playbackGeneration == selection,
                      NowPlaying.shared.videoId == id else { return }
                let wasInterrupted = self.apoloAudioInterruptionActive
                let interruptionRevision = self.audioInterruptionRevision
                // Expiry is evaluated only when the interruption is inactive,
                // including when the remaining budget has already reached zero.
                if budget.canRecover(interrupted: wasInterrupted) { break }
                let started = clock.now
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                budget.observe(elapsed: started.duration(to: clock.now),
                               interruptedBefore: wasInterrupted,
                               interruptedAfter: self.apoloAudioInterruptionActive,
                               revisionBefore: interruptionRevision,
                               revisionAfter: self.audioInterruptionRevision)
            }
            guard let self, !Task.isCancelled,
                  self.apoloSeekWorkerToken == token,
                  self.apoloIsActive, self.apoloGeneration == generation,
                  self.playRequestSerial == source,
                  NowPlaying.shared.playbackGeneration == selection,
                  NowPlaying.shared.videoId == id,
                  !self.apoloAudioInterruptionActive,
                  self.isBackendAlignedWithSelection,
                  let backend = self.apoloSeekExecutingBackend,
                  self.apoloBackend === backend,
                  let raw = NowPlaying.shared.currentStreamURL,
                  let url = URL(string: raw) else { return }
            // Use observed backend position, never optimistic pendingSeek.
            let observed = backend.currentTime
            let position = observed.isFinite ? max(0, observed) : 0
            Log.player.warning("APOLO_BETA seek timeout; retiring backend and using source recovery")
            self.reportAudioFailure(url: url, videoId: id, generation: generation, confirmedPosition: position)
        }
    }

    private func armInitialSeekWatchdog(url: URL, videoId: String?, generation: UInt64,
                                        selection: Int, source: UInt64, target: TimeInterval) {
        apoloInitialSeekWatchdog?.cancel()
        apoloInitialSeekWatchdog = Task { @MainActor [weak self] in
            let clock = ContinuousClock()
            var budget = SeekWatchdogBudget(limit: .seconds(30))
            while true {
                guard let self, !Task.isCancelled,
                      self.apoloIsActive, self.apoloGeneration == generation,
                      self.playRequestSerial == source,
                      NowPlaying.shared.playbackGeneration == selection,
                      NowPlaying.shared.videoId == videoId,
                      self.apoloInitialSeekBackend != nil,
                      self.apoloInitialSeekBackend === self.apoloBackend else { return }
                let interrupted = self.apoloAudioInterruptionActive
                let revision = self.audioInterruptionRevision
                if budget.canRecover(interrupted: interrupted) {
                    // The initial seek has not been confirmed. Preserve the
                    // requested resume target for the replacement backend.
                    Log.player.warning("APOLO_BETA initial seek timeout; using source recovery")
                    self.reportAudioFailure(url: url, videoId: videoId, generation: generation,
                                           confirmedPosition: target)
                    return
                }
                let started = clock.now
                do { try await Task.sleep(for: .milliseconds(250)) } catch { return }
                budget.observe(elapsed: started.duration(to: clock.now),
                               interruptedBefore: interrupted,
                               interruptedAfter: self.apoloAudioInterruptionActive,
                               revisionBefore: revision,
                               revisionAfter: self.audioInterruptionRevision)
            }
        }
    }

    private func recentCompletedSeekTarget() -> TimeInterval? {
        guard let evidence = recentCompletedApoloSeek,
              ContinuousClock.now < evidence.deadline,
              evidence.selection == NowPlaying.shared.playbackGeneration,
              evidence.source == playRequestSerial,
              evidence.backend == apoloGeneration,
              evidence.serial == seekRequestSerial else {
            recentCompletedApoloSeek = nil
            return nil
        }
        return evidence.target
    }

    private func ownsApoloSeek(_ request: (target: TimeInterval, serial: UInt64, selection: Int, source: UInt64, backend: UInt64, id: String?)) -> Bool {
        apoloIsActive && apoloGeneration == request.backend
            && seekRequestSerial == request.serial && playRequestSerial == request.source
            && NowPlaying.shared.playbackGeneration == request.selection
            && NowPlaying.shared.videoId == request.id
    }

    func setPaused(
        _ paused: Bool,
        forceBackendCommand: Bool = false,
        systemRecovery: Bool = false
    ) {
        if !paused, !systemRecovery, NowPlaying.shared.retryUnresolvedCatalogueSelection() {
            return
        }
        if systemRecovery, !paused, NowPlaying.shared.hasFailedCatalogueSelection { return }
        if systemRecovery, !paused, explicitlyPausedSelectionGeneration == NowPlaying.shared.playbackGeneration {
            Log.player.info("PLAYBACK_INTENT recovery resume blocked by explicit pause")
            return
        }
        if !systemRecovery {
            // Pause, Play and explicit commands must survive every async load.
            explicitlyPausedSelectionGeneration = paused
                ? NowPlaying.shared.playbackGeneration : nil
            explicitlyPausedSelectionVideoId = paused ? NowPlaying.shared.videoId : nil
            if paused {
                wasPlayingBeforeInterruption = false
                headsetHandoffIntent = nil
                pendingAudioSessionResume = nil
            }
            Log.player.info(
                "PLAYBACK_INTENT userCommand=\(paused ? "pause" : "play") gen=\(NowPlaying.shared.playbackGeneration)"
            )
        }
        if !paused { traceRecovery("playRequested") }
        playbackCommandGeneration &+= 1
        sharedState.withLock { $0.desiredPlaying = !paused }
        // An explicit user Play can recover a missing legacy .ended callback
        // when iOS grants a fresh activation. A stable-route interruption
        // (e.g. video editing) must not depend on any AirPods route permit.
        let explicitInterruptionRecovered = !paused && !systemRecovery
            && apoloAudioInterruptionActive
            && attemptExplicitInterruptionActivation(
                reason: "explicitForegroundPlayAfterInterruption"
            )
        if !paused && apoloAudioInterruptionActive {
            wasPlayingBeforeInterruption = true
            traceRecovery("playDeferredUntilInterruptionEnds")
            return
        }
        let selection = NowPlaying.shared
        if !paused, selection.isResolvingNext, let id = selection.videoId,
           DeezerPlaybackBoundary.trackID(id) != nil,
           !hasLoadedCatalogueSelection(id: id, generation: selection.playbackGeneration) {
            // Keep the user's desired Play for the pending selection but
            // never resume the previous decoder while it resolves.
            selection.isPlaying = false
            updateNowPlayingProgress()
            return
        }
        if !paused, !systemRecovery, NowPlaying.shared.retryAddonFailureExplicitly() {
            return
        }
        let currentlyPaused = playState.value != .playing
        // A route handoff can pause/stall the renderer without first changing
        // the UI's optimistic .playing state. Never discard a real Play command.
        let apoloNeedsResume: Bool
        if !paused, apoloIsActive {
            if case .some(.playing) = apoloBackend?.state {
                apoloNeedsResume = false
            } else {
                apoloNeedsResume = true
            }
        } else {
            apoloNeedsResume = false
        }
        guard currentlyPaused != paused || forceBackendCommand
                || (paused && !systemRecovery)
                || apoloNeedsResume || explicitInterruptionRecovered else {
            // During a new selection's pending resolution the previous backend
            // may already be .paused while the new song's button says Pause.
            // Keep the displayed intent in sync even when no backend command
            // is needed; the selection-scoped Pause still fences the load.
            if paused { NowPlaying.shared.isPlaying = false }
            updateNowPlayingProgress()
            return
        }
        // Never command a backend or publish an optimistic Play after iOS
        // denied nonmixable audio activation (for example Apple Music !int).
        // Keep the user's desiredPlaying intent for a safe foreground retry.
        if !paused && !explicitInterruptionRecovered {
            guard assertAudioSession(reason: "setPaused") else {
                pendingAudioSessionResume = (
                    id: NowPlaying.shared.videoId,
                    generation: NowPlaying.shared.playbackGeneration
                )
                apoloBackend?.pause()
                playState.send(.paused)
                NowPlaying.shared.isPlaying = false
                traceRecovery("resumeDeferred.activationFailed")
                Log.player.warning(
                    "AUDIO_RECOVERY deferredPlay activationDenied "
                        + "gen=\(NowPlaying.shared.playbackGeneration)"
                )
                updateNowPlayingProgress()
                return
            }
            pendingAudioSessionResume = nil
        }
        if apoloIsActive {
            if !paused, let end = recoveryEnd,
               ProcessInfo.processInfo.systemUptime - end <= 15,
               isBackendAlignedWithSelection, let backend = apoloBackend {
                recoveryPCMBaseline = (apoloGeneration, NowPlaying.shared.playbackGeneration, backend.firstPCMRevision,
                                       playbackCommandGeneration, playRequestSerial, seekRequestSerial, routeChangeGeneration,
                                       backend.currentTime, ContinuousClock.now)
                recoveryPCMObserved = false
            } else {
                recoveryPCMBaseline = nil
            }
            if paused { apoloBackend?.pause() } else { apoloBackend?.play() }
        } else {
            playState.send(.paused)
            NowPlaying.shared.isPlaying = false
            updateNowPlayingProgress()
            return
        }
        playState.send(paused ? .paused : .playing)
        NowPlaying.shared.isPlaying = !paused
        if !paused { traceRecovery("uiPlaying.notAudioConfirmed") }
        if NowPlaying.shared.playbackKind == .radio {
            NowPlaying.shared.radioPlaybackStatus = paused
                ? .paused : .connecting
        }
        if !systemRecovery {
            PlaybackEventRecorder.shared.recordPause(
                paused,
                position: NowPlaying.shared.currentTime
            )
        }
        updateNowPlayingProgress()
    }

    func togglePlayPause() {
        let np = NowPlaying.shared
        if np.retryUnresolvedCatalogueSelection() { return }
        let selectionWantsPlayback: Bool
        if np.isResolvingNext, explicitlyPausedSelectionGeneration == np.playbackGeneration {
            selectionWantsPlayback = false
        } else {
            selectionWantsPlayback = np.videoId.map {
                wantsPlaybackForSelection(videoId: $0)
            } ?? (np.isResolvingNext || wantsPlayback)
        }
        let shouldPause = PlaybackPausePolicy.shouldPauseOnToggle(
            isResolvingSelection: np.isResolvingNext,
            selectionWantsPlayback: selectionWantsPlayback,
            backendReportsPlaying: playState.value == .playing
        )
        let toggleCommand = shouldPause ? "pause" : "play"
        let toggleLogFields: [String] = [
            "PLAYBACK_INTENT toggle",
            "gen=\(np.playbackGeneration)",
            "resolving=\(np.isResolvingNext)",
            "selectionDesired=\(selectionWantsPlayback)",
            "backendPlaying=\(playState.value == .playing)",
            "command=\(toggleCommand)"
        ]
        Log.player.info(toggleLogFields.joined(separator: " "))
        // Pause the previous backend too when a new source is still resolving.
        // The new selection's generation fence prevents its delayed load or
        // Apolo -> source recovery from starting after this explicit Pause.
        setPaused(shouldPause, forceBackendCommand: np.isResolvingNext && shouldPause)
    }

    func setVolumeOverride(_ value: Double?) {
        volumeOverride = value
        applyPlayerVolume()
    }

    func applyPlayerVolume() {
        let vol = volumeOverride ?? SettingsStore.shared.playerVolume
        apoloBackend?.volume = Float(max(0, min(1, vol)))
    }

    /// Short volume ramp so a stream swap doesn't click or pop.
    func fadeVolume(to fraction: Double, duration: TimeInterval) async {
        let start = volumeOverride ?? SettingsStore.shared.playerVolume
        let steps = 6
        for step in 1...steps {
            let progress = Double(step) / Double(steps)
            setVolumeOverride(start + (fraction - start) * progress)
            try? await Task.sleep(for: .seconds(duration / Double(steps)))
        }
    }

    private func applyEqualizer(to backend: ApoloAudioBackend) {
        let settings = SettingsStore.shared
        backend.applyEqualizer(enabled: settings.equalizerEnabled, gains: settings.equalizerGains)
    }

    func applyPlaybackSettings() {
        applyPlayerVolume()
        if let backend = apoloBackend { applyEqualizer(to: backend) }
        if let backend = apoloLoadingBackend, backend !== apoloBackend {
            applyEqualizer(to: backend)
        }
    }
}

// MARK: - Audio session / interruption handling

extension PlayerController {
    private func traceRecovery(_ event: String) {
        guard let start = recoveryBegin else { return }
        let now = ProcessInfo.processInfo.systemUptime
        let elapsed = Int((now - start) * 1000)
        let postEnd = recoveryEnd.map { Int((now - $0) * 1000) } ?? -1
        let uptimeMs = Int(now * 1000)
        Log.player.info("AUDIO_RECOVERY id=\(self.recoveryID) event=\(event) uptimeMs=\(uptimeMs) sinceBeginMs=\(elapsed) sinceEndMs=\(postEnd)")
    }

    /// Identity of the track the native engine is actually playing. Used to
    /// reject an EOF that arrives after the engine already advanced.
    var currentApoloExternalID: String? {
        guard apoloIsActive, let backend = apoloBackend else { return nil }
        return backend.currentExternalID
    }

    /// True when the engine already prepared exactly `videoId` as its next
    /// item, so an EOF must not resolve/reload that same source again.
    func hasPreparedApoloNext(for videoId: String) -> Bool {
        guard apoloIsActive, let backend = apoloBackend else { return false }
        return backend.hasPreparedNext
            && backend.preparedNextExternalID == videoId
    }

    /// Snapshot exactly the quality/configuration inputs used by canonical resolution.
    static func preparedCatalogueConfiguration() -> [String] {
        let settings = SettingsStore.shared
        return [settings.activeStreamingMode.rawValue, String(settings.activeStreamingPreferHiRes),
                String(settings.activeStreamingAllowsLossless), String(settings.preferAtmos), String(describing:settings.effectiveAudioQuality),
                String(MusicAddonsStore.shared.configurationRevision), String(settings.upgradeDuringPlayback),
                String(settings.hasMusicAddons), settings.downloadQuality.rawValue]
    }

    static func preparedCatalogueMetadata(_ song: SongItem) -> [String] {
        [song.videoId, song.catalogID ?? "", song.title, song.album ?? "", String(song.duration),
         song.isrc ?? "", String(song.isExplicit)] + song.artists.map(\.name)
    }

    /// Called synchronously before advancing the queue; the engine's existing
    /// callback commits the selection. Never wake a paused/interrupted renderer.
    func tryManualPreparedCatalogueNext() -> Bool {
        let now = NowPlaying.shared
        guard let current = now.videoId, let prepared = preparedCatalogueSource,
              now.hasNext, now.playbackKind == .music, now.isPlaying,
              !now.isResolvingNext, !activeBackendHasPendingOperation,
              apoloUpgradeToken == nil, pendingSeek == nil,
              canAdvanceQueueAutomatically, isBackendAlignedWithSelection,
              apoloIsActive, let backend = apoloBackend, !backend.usesLibavcodecRoute,
              case .playing = backend.state, backend.currentExternalID == current,
              backend.preparedNextExternalID == prepared.result.videoId,
              now.catalogueWarmupAllowed(videoId:current,generation:now.playbackGeneration),
              DownloadManager.shared.isLoaded,
              !DownloadManager.shared.isDownloaded(videoId:prepared.result.videoId) else { return false }
        let next = now.queueSongs[now.queueIndex + 1]
        guard prepared.ownership.allows(currentID:current,nextID:next.videoId,
                  generation:now.playbackGeneration,queueIndex:now.queueIndex,
                  metadata:Self.preparedCatalogueMetadata(next),
                  configuration:Self.preparedCatalogueConfiguration(),
                  now:ProcessInfo.processInfo.systemUptime),
              !prepared.url.isFileURL || FileManager.default.fileExists(atPath:prepared.url.path) else { return false }
        let expectedIndex = now.queueIndex + 1
        manualPreparedAdvanceID = next.videoId
        defer { manualPreparedAdvanceID = nil }
        guard backend.skipToPreparedNext() else { return false }
        // Pinned engine invokes onTrackChange synchronously on success.
        return now.videoId == next.videoId && now.queueIndex == expectedIndex
    }

    @discardableResult
    /// Preloads the next finite track in the Apolo native queue.
    func enqueueApoloNext(
        url: URL,
        title: String,
        artist: String,
        videoId: String,
        album: String? = nil,
        artworkData: Data? = nil,
        sourceMIMEType: String? = nil,
        isAtmos: Bool = false,
        canonicalSourceURL: String? = nil,
        expectedCurrentID: String? = nil,
        expectedSelectionGeneration: Int? = nil,
        preparedSource: PreparedCatalogueSource? = nil
    ) async {
        guard !Task.isCancelled, apoloIsActive, let backend = apoloBackend else { return }
        if let expectedCurrentID {
            let now = NowPlaying.shared
            guard now.videoId == expectedCurrentID, now.hasNext,
                  now.queueSongs[now.queueIndex + 1].videoId == videoId,
                  expectedSelectionGeneration.map({ now.catalogueWarmupAllowed(videoId:expectedCurrentID,generation:$0) }) ?? true else { return }
        }
        preparedStagedCarrier = StagedCatalogueCarrier(videoId:videoId,playbackURL:url,sourceURL:canonicalSourceURL)
        preparedCatalogueSource = nil
        preparedManualEnqueueCount += 1
        let enqueueGeneration = apoloGeneration
        let firstAttempt = preparedManualEnqueueCount == 1 && !backend.hasPreparedNext
        await backend.enqueueNext(
            audioURL: url,
            title: title,
            artist: artist,
            album: album,
            artworkData: artworkData,
            videoId: videoId,
            sourceMIMEType: sourceMIMEType,
            isAtmos: isAtmos
        )
        // Native queue appends; a second enqueue may refer to a different
        // item than its exposed first external ID. Do not reuse it manually.
        if firstAttempt, !Task.isCancelled, preparedManualEnqueueCount == 1,
           apoloGeneration == enqueueGeneration, apoloBackend === backend,
           backend.currentExternalID == expectedCurrentID, backend.preparedNextExternalID == videoId,
           NowPlaying.shared.playbackGeneration == expectedSelectionGeneration,
           let preparedSource, preparedSource.result.videoId == videoId, preparedSource.url == url {
            preparedCatalogueSource = preparedSource
        }
    }

    func assertAudioSession(reason: String = "unspecified") -> Bool {
        let session = AVAudioSession.sharedInstance()
        let start = ProcessInfo.processInfo.systemUptime
        var stage = "category"
        do {
            if session.category != .playback || session.mode != .default {
                try session.setCategory(.playback, mode: .default, policy: .longFormAudio)
            }
            stage = "multichannel"
            try? session.setSupportsMultichannelContent(true)
            stage = "activation"
            try session.setActive(true)
            let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            let uptimeMs = Int(ProcessInfo.processInfo.systemUptime * 1000)
            Log.player.info("AUDIO_SESSION_ACTIVATION reason=\(reason) result=success ms=\(ms) uptimeMs=\(uptimeMs)")
            traceRecovery("activation.success.\(reason)")
            return true
        } catch {
            let ms = Int((ProcessInfo.processInfo.systemUptime - start) * 1000)
            let code = (error as NSError).code
            let uptimeMs = Int(ProcessInfo.processInfo.systemUptime * 1000)
            Log.player.error("AUDIO_SESSION_ACTIVATION reason=\(reason) result=failed stage=\(stage) code=\(code) ms=\(ms) uptimeMs=\(uptimeMs)")
            traceRecovery("activation.failed.\(reason)")
            Log.player.error("Failed to assert audio session: \(error)")
            return false
        }
    }

    /// Legacy interruption .ended is not always delivered after another app
    /// has relinquished audio. This method is called ONLY by direct user
    /// actions (Play button or explicitly selected new track).
    /// Session activation must actually succeed before state is cleared.
    private func attemptExplicitInterruptionActivation(reason: String) -> Bool {
        guard apoloAudioInterruptionActive else { return false }
        let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
        let outputIsBuiltIn = outputs.isEmpty || outputs.allSatisfy {
            $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver
        }
        let routePermitValid = unplugManualPlayPermit?.permitsExplicitPlay(
            playbackID: NowPlaying.shared.videoId,
            playbackGeneration: NowPlaying.shared.playbackGeneration,
            routeGeneration: routeChangeGeneration,
            isUserCommand: true,
            outputIsBuiltIn: outputIsBuiltIn
        ) ?? false
        let routeChanged = interruptionRouteGeneration.map {
            $0 != routeChangeGeneration
        } ?? true
        let foregroundPermitValid =
            ForegroundInterruptionRecoveryPolicy.mayAttemptActivation(
                isInterrupted: apoloAudioInterruptionActive,
                isExplicitUserIntent: true,
                isAppForegroundActive: UIApplication.shared.applicationState == .active,
                hasCurrentSelection: NowPlaying.shared.videoId != nil,
                routeChangedSinceInterruption: routeChanged
            )
        guard routePermitValid || foregroundPermitValid else {
            traceRecovery("explicitRecoveryBlocked.routeOrForeground")
            return false
        }
        let activationReason = routePermitValid ? "explicitPlayAfterUnplug" : reason
        guard assertAudioSession(reason: activationReason) else {
            // iOS still denies the session. Remain paused; do not fake Play.
            traceRecovery("explicitRecovery.activationDenied")
            return false
        }
        apoloAudioInterruptionActive = false
        interruptionRouteGeneration = nil
        explicitRecoverySelection = nil
        apoloLastInterruptionEndedAt = Date()
        recoveryEnd = ProcessInfo.processInfo.systemUptime
        recoveryPositionAtEnd = apoloIsActive ? apoloBackend?.currentTime : nil
        wasPlayingBeforeInterruption = false
        interruptedPlaybackIdentity = nil
        pendingAudioSessionResume = nil
        unplugManualPlayPermit = nil
        headsetHandoffIntent = nil
        traceRecovery("explicitRecovery.activationGranted")
        Log.player.info(
            "AUDIO_RECOVERY explicitPlay activation=success routePermit=\(routePermitValid) builtIn=\(outputIsBuiltIn)"
        )
        return true
    }

    private func retryDeferredAudioSessionResume(reason: String) {
        guard let pending = pendingAudioSessionResume else { return }
        // Another interruption can arrive before UIApplication becomes active.
        // Preserve the pending intent rather than dropping it.
        guard !apoloAudioInterruptionActive else { return }
        let shouldRetry = AudioSessionResumePolicy.shouldRetry(
            pendingVideoId: pending.id,
            pendingGeneration: pending.generation,
            currentVideoId: NowPlaying.shared.videoId,
            currentGeneration: NowPlaying.shared.playbackGeneration,
            desiredPlaying: wantsPlayback,
            interruptionActive: apoloAudioInterruptionActive,
            explicitlyPaused: isExplicitlyPausedForCurrentSelection
        )
        guard shouldRetry else {
            pendingAudioSessionResume = nil
            traceRecovery("deferredResumeDropped")
            return
        }
        traceRecovery("deferredResumeRetry.\(reason)")
        setPaused(false, forceBackendCommand: true, systemRecovery: true)
    }

    private func observeInterruptions() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleInterruption),
            name: AVAudioSession.interruptionNotification,
            object: nil
        )
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleRouteChange),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )
        // Modern iOS 27 AVAudioSession APIs are unavailable in the
        // Xcode 26.6 / iOS 26.5 SDK used by CI. Legacy interruption,
        // UIKit lifecycle and renderer timing remain fully instrumented.
    }

    @objc private func handleInterruption(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let typeValue = userInfo[AVAudioSessionInterruptionTypeKey] as? UInt,
              let type = AVAudioSession.InterruptionType(rawValue: typeValue) else { return }

        switch type {
        case .began:
            guard !apoloAudioInterruptionActive else { return }
            recoveryID &+= 1
            recoveryBegin = ProcessInfo.processInfo.systemUptime
            recoveryEnd = nil
            recoveryPositionAtEnd = nil
            recoveryAdvanced = false
            recoveryPCMBaseline = nil
            recoveryPCMObserved = false
            recoveryObservedState = nil
            apoloAudioInterruptionActive = true
            interruptionRouteGeneration = routeChangeGeneration
            explicitRecoverySelection = nil
            pendingAudioSessionResume = nil
            interruptedPlaybackIdentity = (
                id: NowPlaying.shared.videoId,
                generation: NowPlaying.shared.playbackGeneration
            )
            traceRecovery("legacyBegan")
            let wasSuspended = (userInfo[AVAudioSessionInterruptionWasSuspendedKey] as? Bool) ?? false
            Log.player.info("AUDIO_RECOVERY_LEGACY wasSuspended=\(wasSuspended) uptimeMs=\(Int(ProcessInfo.processInfo.systemUptime * 1000))")
            Log.player.info("AUDIO_INTERRUPTION began")
            wasPlayingBeforeInterruption = sharedState.withLock({ $0.desiredPlaying }) || playState.value == .playing
            if playState.value == .playing {
                let currentRecoveryID = recoveryID
                Task { @MainActor in
                    guard self.apoloAudioInterruptionActive,
                          self.recoveryID == currentRecoveryID else { return }
                    self.setPaused(true, systemRecovery: true)
                    self.sharedState.withLock { $0.desiredPlaying = self.wasPlayingBeforeInterruption }
                }
            }
        case .ended:
            guard apoloAudioInterruptionActive else { return }
            let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            let systemAllowsResume = options.contains(.shouldResume)
            apoloAudioInterruptionActive = false
            interruptionRouteGeneration = nil
            explicitRecoverySelection = nil
            apoloLastInterruptionEndedAt = Date()
            if recoveryBegin == nil {
                recoveryID &+= 1
                recoveryBegin = ProcessInfo.processInfo.systemUptime
            }
            recoveryEnd = ProcessInfo.processInfo.systemUptime
            recoveryPositionAtEnd = apoloIsActive ? apoloBackend?.currentTime : nil
            traceRecovery("legacyEnded.systemAllowsResume=\(systemAllowsResume)")
            Log.player.info("AUDIO_INTERRUPTION ended")
            let interruptedIdentity = interruptedPlaybackIdentity
            let endedRecoveryID = recoveryID
            let endedCommandGeneration = playbackCommandGeneration
            Task { @MainActor in
                guard self.recoveryID == endedRecoveryID,
                      self.playbackCommandGeneration == endedCommandGeneration,
                      !self.apoloAudioInterruptionActive,
                      !self.isExplicitlyPausedForCurrentSelection,
                      let interruptedIdentity,
                      interruptedIdentity.id == NowPlaying.shared.videoId,
                      interruptedIdentity.generation == NowPlaying.shared.playbackGeneration
                else {
                    self.traceRecovery("resumeDroppedChangedPlayback")
                    return
                }
                let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
                let outputIsBuiltIn = outputs.isEmpty || outputs.allSatisfy {
                    $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver
                }
                let handoffAllowed = self.headsetHandoffIntent?.permitsResume(
                    playbackID: NowPlaying.shared.videoId,
                    playbackGeneration: NowPlaying.shared.playbackGeneration,
                    outputIsBuiltIn: outputIsBuiltIn,
                    isInterrupted: self.apoloAudioInterruptionActive
                ) ?? false
                let userWantsPlaying = self.sharedState.withLock { $0.desiredPlaying }
                let speakerBlocked = outputIsBuiltIn && self.unplugManualPlayPermit != nil
                let autoResumeAllowed = InterruptionRecoveryPolicy.allowsAutomaticResume(
                    systemAllowsResume: systemAllowsResume, speakerBlocked: speakerBlocked,
                    handoffAllowed: handoffAllowed, hasHandoff: self.headsetHandoffIntent != nil,
                    userWantsPlaying: userWantsPlaying
                )
                guard autoResumeAllowed else {
                    self.traceRecovery("resumeBlocked.userOrSpeakerOrIdentity")
                    self.wasPlayingBeforeInterruption = false
                    self.pendingAudioSessionResume = nil
                    self.sharedState.withLock { $0.desiredPlaying = false }
                    self.setPaused(true, forceBackendCommand: true, systemRecovery: true)
                    if !systemAllowsResume { self.headsetHandoffIntent = nil }
                    return
                }
                self.traceRecovery("resumeTask")
                // setPaused() activates the session and defers the resume if
                // iOS still refuses it. Do not activate twice or fake Play.
                self.headsetHandoffIntent = nil
                self.wasPlayingBeforeInterruption = false
                self.setPaused(false, forceBackendCommand: true, systemRecovery: true)
            }
        @unknown default:
            break
        }
    }

    private func observeAudioSessionReset() {
        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioSessionReset),
            name: AVAudioSession.mediaServicesWereResetNotification,
            object: nil
        )
    }

    @objc private func handleAudioSessionReset() {
        Log.player.notice("AUDIO_SESSION reset")
        let selection = NowPlaying.shared.playbackGeneration
        let source = playRequestSerial
        let command = playbackCommandGeneration
        let route = routeChangeGeneration
        let recovery = recoveryID
        Task { @MainActor [weak self] in
            guard let self,
                  NowPlaying.shared.playbackGeneration == selection,
                  self.playRequestSerial == source,
                  self.playbackCommandGeneration == command,
                  self.routeChangeGeneration == route,
                  self.recoveryID == recovery else { return }
            self.setNowPlayingMetadata()
            // A media-services reset is not an explicit user Play. Never
            // consume a manual route permit or override a user pause.
            guard self.wantsPlayback,
                  !self.isExplicitlyPausedForCurrentSelection,
                  !self.apoloAudioInterruptionActive,
                  self.headsetHandoffIntent == nil,
                  self.unplugManualPlayPermit == nil else { return }
            // The guarded resume path owns activation, including denial.
            self.setPaused(false, forceBackendCommand: true, systemRecovery: true)
        }
    }

    @objc private func handleRouteChange(_ notification: Notification) {
        guard let userInfo = notification.userInfo,
              let reasonValue = userInfo[AVAudioSessionRouteChangeReasonKey] as? UInt,
              let reason = AVAudioSession.RouteChangeReason(rawValue: reasonValue) else { return }

        Log.player.info("ROUTE_CHANGE reason=\(reason.rawValue)")
        let event: AudioRouteChangePolicy.Event
        switch reason {
        case .newDeviceAvailable:
            event = .newDeviceAvailable
        case .oldDeviceUnavailable:
            event = .oldDeviceUnavailable
        default:
            return
        }

        routeChangeGeneration &+= 1
        let routeGeneration = routeChangeGeneration
        if case .newDeviceAvailable = event {
            // AirPods left outside the case may reconnect while the legacy
            // interruption flag is still set. Carry the existing manual
            // permit to the NEW route generation, requiring an external
            // output on the next explicit user Play. Do not auto-resume.
            unplugManualPlayPermit = unplugManualPlayPermit?
                .transferredToExternalRoute(generation: routeGeneration)
        }
        let commandGeneration = playbackCommandGeneration
        let requestSerial = playRequestSerial
        let selectedID = NowPlaying.shared.videoId
        let selectedGeneration = NowPlaying.shared.playbackGeneration
        if case .oldDeviceUnavailable = event, let selectedID {
            // Record before the 350ms route-settling delay: iOS can deliver
            // interruption.began and the user can press Play during that gap.
            // The permit alone never plays audio. Every use rechecks output,
            // route generation, track identity and user initiation.
            unplugManualPlayPermit = HeadphoneUnplugManualPlayPermit(
                playbackID: selectedID,
                playbackGeneration: NowPlaying.shared.playbackGeneration,
                routeGeneration: routeGeneration,
                expectsBuiltInOutput: true
            )
        }
        Task { @MainActor [weak self] in
            guard let self else { return }
            if case .oldDeviceUnavailable = event {
                // A headset-to-headset handoff can briefly report the old
                // output disappearing before the new Bluetooth route settles.
                // Do not turn that transient gap into a user-requested pause.
                do { try await Task.sleep(for: .milliseconds(350)) }
                catch { return }
            }
            let sameRequest = self.routeChangeGeneration == routeGeneration
                && self.playbackCommandGeneration == commandGeneration
                && self.playRequestSerial == requestSerial
                && NowPlaying.shared.videoId == selectedID
                && NowPlaying.shared.playbackGeneration == selectedGeneration
            guard sameRequest else { return }
            let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
            let builtInOutput = outputs.isEmpty || outputs.allSatisfy {
                $0.portType == .builtInSpeaker || $0.portType == .builtInReceiver
            }
            let desired = self.sharedState.withLock { $0.desiredPlaying }
            if case .oldDeviceUnavailable = event,
               sameRequest, builtInOutput, let selectedID,
               desired || self.wasPlayingBeforeInterruption {
                // Preserve short-term intent ONLY for an external replacement.
                // Never auto-resume through the built-in iPhone speaker.
                self.headsetHandoffIntent = AudioRouteHandoffIntent(
                    playbackID: selectedID,
                    playbackGeneration: NowPlaying.shared.playbackGeneration,
                    expiresAt: Date().addingTimeInterval(15)
                )
                if self.apoloAudioInterruptionActive {
                    self.sharedState.withLock { $0.desiredPlaying = false }
                }
            }
            let handoffAllowed = self.headsetHandoffIntent?.permitsResume(
                playbackID: NowPlaying.shared.videoId,
                playbackGeneration: NowPlaying.shared.playbackGeneration,
                outputIsBuiltIn: builtInOutput,
                isInterrupted: self.apoloAudioInterruptionActive
            ) ?? false
            let action = AudioRouteChangePolicy.action(
                for: event,
                desiredPlaying: (desired || handoffAllowed) && !self.isExplicitlyPausedForCurrentSelection,
                isInterrupted: self.apoloAudioInterruptionActive,
                isCurrentRequest: sameRequest,
                outputIsBuiltIn: builtInOutput
            )
            switch action {
            case .pause:
                // This is a privacy pause, not an explicit user Pause.
                self.setPaused(true, systemRecovery: true)
            case .resume:
                self.unplugManualPlayPermit = nil
                self.headsetHandoffIntent = nil
                self.setPaused(false, forceBackendCommand: true, systemRecovery: true)
            case .ignore:
                break
            }
            Log.player.info(
                "ROUTE_RECOVERY reason=\(reason.rawValue) action=\(String(describing: action)) builtIn=\(builtInOutput) current=\(sameRequest)"
            )
        }
    }
}

// MARK: - Now Playing info / lock-screen

extension PlayerController {
    /// Coalesced variant of `setNowPlayingMetadata()` for high-frequency
    /// duration updates.
    private func scheduleNowPlayingMetadata() {
        metadataDebounceTask?.cancel()
        metadataDebounceTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(250))
            guard !Task.isCancelled else { return }
            self?.setNowPlayingMetadata()
        }
    }

    private func radioLockScreenFields(for np: NowPlaying) -> RadioLockScreenFields {
        RadioBackgroundMetadataPolicy.lockScreenFields(
            stationTitle: np.displayTitle,
            stationArtist: np.displayArtist,
            songTitle: np.liveSongInfo?.title,
            songArtist: np.liveSongInfo?.artist
        )
    }

    func setNowPlayingMetadata(activateSession: Bool = false) {
        // Metadata publication is not a playback request. Starting a stream
        // and user Play explicitly activate the session at their own call sites.
        // Pure metadata refreshes (e.g. background transition) must not steal
        // audio focus from another app or undo an explicit user Pause.
        if activateSession { assertAudioSession(reason: "metadata") }
        let np = NowPlaying.shared
        let isLiveRadio = np.playbackKind == .radio
        nowPlayingInfo.removeAll()

        let aligned = isBackendAlignedWithSelection
        let liveDur: Double = aligned ? (apoloBackend?.duration ?? 0) : 0
        let duration = liveDur > 0 ? liveDur : np.duration
        if !isLiveRadio, aligned, duration > 0 { np.duration = duration }

        let livePos: Double = aligned ? (apoloBackend?.currentTime ?? 0) : 0
        let effectiveLivePos: Double
        if aligned, let seek = pendingSeek, Date() < seek.deadline, abs(livePos - seek.target) > 0.5 {
            effectiveLivePos = seek.target
        } else {
            effectiveLivePos = livePos
        }
        let elapsed = effectiveLivePos > 0 ? effectiveLivePos : np.currentTime

        if isLiveRadio {
            let fields = radioLockScreenFields(for: np)
            nowPlayingInfo[MPMediaItemPropertyTitle] = fields.title
            nowPlayingInfo[MPMediaItemPropertyArtist] = fields.artist
            nowPlayingInfo[MPMediaItemPropertyAlbumTitle] = fields.album
        } else {
            nowPlayingInfo[MPMediaItemPropertyTitle] = np.displayTitle
            nowPlayingInfo[MPMediaItemPropertyArtist] = np.displayArtist
            nowPlayingInfo[MPMediaItemPropertyAlbumTitle] = np.displayAlbumTitle
        }
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = np.isPlaying ? 1 : 0
        nowPlayingInfo[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        nowPlayingInfo[MPNowPlayingInfoPropertyDefaultPlaybackRate] = 1
        // Tell iOS this is a true non-seekable live broadcast rather than a
        // zero-length file. Never publish fake elapsed/duration values for radio.
        nowPlayingInfo[MPNowPlayingInfoPropertyIsLiveStream] = NSNumber(value: isLiveRadio)
        if !isLiveRadio {
            if duration > 0 { nowPlayingInfo[MPMediaItemPropertyPlaybackDuration] = duration }
            nowPlayingInfo[MPNowPlayingInfoPropertyElapsedPlaybackTime] = elapsed
        }
        MPRemoteCommandCenter.shared().changePlaybackPositionCommand.isEnabled = !isLiveRadio && !np.hasFailedCatalogueSelection
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackQueueIndex] = np.queueIndex
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackQueueCount] = np.queueSongs.count
        if !np.hasFailedCatalogueSelection, let image = np.thumbnailUIImage {
            nowPlayingInfo[MPMediaItemPropertyArtwork] = Self.makeArtwork(from: image)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
        MPNowPlayingInfoCenter.default().playbackState = np.isPlaying ? .playing : .paused
        // Log the *actual* Control Center fields. For radio, displayTitle
        // remains the station name even when a live song is published.
        let publishedTitle = nowPlayingInfo[MPMediaItemPropertyTitle] as? String ?? ""
        let publishedArtist = nowPlayingInfo[MPMediaItemPropertyArtist] as? String ?? ""
        Log.player.info(
            "NOW_PLAYING_PUBLISH title='\(publishedTitle)' artist='\(publishedArtist)' " +
            "duration=\(duration) rate=\(nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] ?? 0) " +
            "artwork=\(np.thumbnailUIImage != nil) keys=\(nowPlayingInfo.keys.count)"
        )
    }

    /// Publish a changed live song in Control Center/lock screen without
    /// invoking assertAudioSession: metadata must never resume interrupted audio.
    func publishRadioNowPlayingMetadata() {
        let np = NowPlaying.shared
        guard np.playbackKind == .radio else { return }
        let fields = radioLockScreenFields(for: np)
        nowPlayingInfo[MPMediaItemPropertyTitle] = fields.title
        nowPlayingInfo[MPMediaItemPropertyArtist] = fields.artist
        nowPlayingInfo[MPMediaItemPropertyAlbumTitle] = fields.album
        nowPlayingInfo[MPNowPlayingInfoPropertyIsLiveStream] = NSNumber(value: true)
        nowPlayingInfo[MPNowPlayingInfoPropertyMediaType] = MPNowPlayingInfoMediaType.audio.rawValue
        nowPlayingInfo.removeValue(forKey: MPMediaItemPropertyPlaybackDuration)
        nowPlayingInfo.removeValue(forKey: MPNowPlayingInfoPropertyElapsedPlaybackTime)
        nowPlayingInfo.removeValue(forKey: MPNowPlayingInfoPropertyPlaybackProgress)
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackRate] = np.isPlaying ? 1 : 0
        if let image = np.thumbnailUIImage {
            nowPlayingInfo[MPMediaItemPropertyArtwork] = Self.makeArtwork(from: image)
        } else {
            nowPlayingInfo.removeValue(forKey: MPMediaItemPropertyArtwork)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
        MPNowPlayingInfoCenter.default().playbackState = np.isPlaying ? .playing : .paused
        Log.player.info(
            "RADIO_NOW_PLAYING_PUBLISH song=\(np.liveSongInfo != nil) " +
            "background=\(UIApplication.shared.applicationState == .background) " +
            "artwork=\(np.thumbnailUIImage != nil)"
        )
    }

    func updateNowPlayingArtwork() {
        let np = NowPlaying.shared
        if let image = np.thumbnailUIImage {
            nowPlayingInfo[MPMediaItemPropertyArtwork] = Self.makeArtwork(from: image)
        } else {
            nowPlayingInfo.removeValue(forKey: MPMediaItemPropertyArtwork)
        }
        MPNowPlayingInfoCenter.default().nowPlayingInfo = nowPlayingInfo
        if np.playbackKind == .radio {
            Log.player.info(
                "RADIO_ARTWORK_SYSTEM image=\(np.thumbnailUIImage != nil) " +
                "songArtwork=\(np.liveSongInfo?.artwork != nil)"
            )
        }
    }

    func updateNowPlayingProgress() {
        let np = NowPlaying.shared
        if np.playbackKind == .radio {
            // Keep the live marker even across pause, audio route changes and
            // periodic progress refreshes. Fake 0:00 makes iOS show --:--.
            var info = nowPlayingInfo
            info[MPNowPlayingInfoPropertyIsLiveStream] = NSNumber(value: true)
            info.removeValue(forKey: MPMediaItemPropertyPlaybackDuration)
            info.removeValue(forKey: MPNowPlayingInfoPropertyElapsedPlaybackTime)
            info.removeValue(forKey: MPNowPlayingInfoPropertyPlaybackProgress)
            info[MPNowPlayingInfoPropertyPlaybackRate] = np.isPlaying ? 1 : 0
            nowPlayingInfo = info
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            MPNowPlayingInfoCenter.default().playbackState =
                np.isPlaying ? .playing : .paused
            return
        }
        guard isBackendAlignedWithSelection else {
            var info = nowPlayingInfo
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = 0
            info[MPNowPlayingInfoPropertyPlaybackRate] = 0
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = np.queueIndex
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = np.queueSongs.count
            nowPlayingInfo = info
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            MPNowPlayingInfoCenter.default().playbackState = DeezerPlaybackBoundary.trackID(np.videoId) != nil
                ? .paused : (np.isPlaying ? .playing : .paused)
            return
        }
        guard apoloIsActive, let backend = apoloBackend else { return }
        var props = (dur: max(backend.duration, np.duration), pos: backend.currentTime)
        guard props.dur > 0 else { return }

        // Confirm against the raw backend clock, before any optimistic UI seek.
        if playState.value == .playing, pendingSeek == nil {
            np.confirmInterruptedPlayback(for: currentVideoId, observed: props.pos)
        }
        if let seek = pendingSeek {
            if Date() < seek.deadline, abs(props.pos - seek.target) > 0.5 {
                props.pos = seek.target
            } else {
                pendingSeek = nil
            }
        }

        var info = nowPlayingInfo
        info[MPMediaItemPropertyPlaybackDuration] = props.dur
        np.duration = props.dur
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = props.pos
        np.currentTime = props.pos
        info[MPNowPlayingInfoPropertyPlaybackRate] = np.isPlaying ? 1 : 0
        info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = np.queueIndex
        info[MPNowPlayingInfoPropertyPlaybackQueueCount] = np.queueSongs.count
        nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().nowPlayingInfo = info
        MPNowPlayingInfoCenter.default().playbackState = np.isPlaying ? .playing : .paused
    }
}

// MARK: - Remote commands

extension PlayerController {
    nonisolated static func registerRemoteControlSupport() {
        MainActor.assumeIsolated {
            UIApplication.shared.beginReceivingRemoteControlEvents()
            Log.player.info("REMOTE_COMMANDS launch-time beginReceivingRemoteControlEvents")
        }
    }

    fileprivate func setupRemoteCommands() {
        let center = MPRemoteCommandCenter.shared()

        center.playCommand.removeTarget(nil)
        center.pauseCommand.removeTarget(nil)
        center.togglePlayPauseCommand.removeTarget(nil)
        center.nextTrackCommand.removeTarget(nil)
        center.previousTrackCommand.removeTarget(nil)
        center.changePlaybackPositionCommand.removeTarget(nil)

        center.playCommand.isEnabled = true
        center.playCommand.addTarget { [weak self] _ in
            Log.player.info("REMOTE_COMMAND play fired")
            Task { @MainActor [weak self] in self?.setPaused(false) }
            return .success
        }

        center.pauseCommand.isEnabled = true
        center.pauseCommand.addTarget { [weak self] _ in
            Log.player.info("REMOTE_COMMAND pause fired")
            Task { @MainActor [weak self] in self?.setPaused(true) }
            return .success
        }

        center.togglePlayPauseCommand.isEnabled = true
        center.togglePlayPauseCommand.addTarget { [weak self] _ in
            Log.player.info("REMOTE_COMMAND togglePlayPause fired")
            Task { @MainActor [weak self] in self?.togglePlayPause() }
            return .success
        }

        center.nextTrackCommand.isEnabled = true
        center.nextTrackCommand.addTarget { _ in
            Log.player.info("REMOTE_COMMAND next fired")
            Task { @MainActor in NowPlaying.shared.playNext() }
            return .success
        }

        center.previousTrackCommand.isEnabled = true
        center.previousTrackCommand.addTarget { _ in
            Log.player.info("REMOTE_COMMAND previous fired")
            Task { @MainActor in NowPlaying.shared.playPrevious() }
            return .success
        }

        center.changePlaybackPositionCommand.isEnabled = true
        center.changePlaybackPositionCommand.addTarget { [weak self] event in
            guard let event = event as? MPChangePlaybackPositionCommandEvent else { return .commandFailed }
            let position = event.positionTime
            Log.player.info("REMOTE_COMMAND seek fired to=\(position)")
            Task { @MainActor [weak self] in
                self?.seek(to: position)
                self?.updateNowPlayingProgress()
            }
            return .success
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.didEnterBackgroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            guard let self else { return }
            Log.player.info("AUDIO_RECOVERY_APP didEnterBackground uptimeMs=\(Int(ProcessInfo.processInfo.systemUptime * 1000))")
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.traceRecovery("appBackground")
                // Keep the audio session alive while the screen is locked so
                // auto-advance can keep playing without user interaction.
                if self.sharedState.withLock({ $0.desiredPlaying }) {
                    self.assertAudioSession(reason: "didEnterBackground")
                }
                self.setNowPlayingMetadata(activateSession: false)
                self.updateNowPlayingProgress()
                NowPlaying.shared.refreshRadioMetadataForCurrentStation()
                Task { await PlaybackEventStore.shared.flush() }
            }
            for delaySeconds in [0.6, 3] as [Double] {
                Task { @MainActor [weak self] in
                    try? await Task.sleep(nanoseconds: UInt64(delaySeconds * 1_000_000_000))
                    guard let self, UIApplication.shared.applicationState != .active else { return }
                    self.setNowPlayingMetadata(activateSession: false)
                    self.updateNowPlayingProgress()
                }
            }
        }

        NotificationCenter.default.addObserver(
            forName: UIApplication.willEnterForegroundNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Log.player.info("AUDIO_RECOVERY_APP willEnterForeground uptimeMs=\(Int(ProcessInfo.processInfo.systemUptime * 1000))")
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.traceRecovery("appForeground")
                self.assertAudioSession(reason: "willEnterForeground")
                self.updateNowPlayingProgress()
            }
        }
        NotificationCenter.default.addObserver(
            forName: UIApplication.didBecomeActiveNotification,
            object: nil, queue: .main
        ) { [weak self] _ in
            Log.player.info("AUDIO_RECOVERY_APP didBecomeActive uptimeMs=\(Int(ProcessInfo.processInfo.systemUptime * 1000))")
            Task { @MainActor [weak self] in
                guard let self else { return }
                await PlaybackManager.shared.expireCatalogueResolutionDeadlines()
                self.traceRecovery("appActive")
                self.retryDeferredAudioSessionResume(reason: "didBecomeActive")
                NowPlaying.shared.refreshRadioMetadataForCurrentStation()
            }
        }
    }
}

// MARK: - ApoloEngine beta (music, podcasts, and opt-in live radio)

extension PlayerController {
    /// Releases the experimental renderer before another load. Also makes
    /// outstanding FFmpeg probe results and monitor ticks obsolete.
    private func deactivateApoloPlayback() {
        recoveryPCMBaseline = nil
        let hasExecutingOperation = activeBackendHasPendingOperation
        apoloLoadingBackend = nil
        apoloInitialSeekWatchdog?.cancel()
        apoloInitialSeekWatchdog = nil
        apoloInitialSeekBackend = nil
        retireApoloSeekWorker()
        apoloGeneration &+= 1
        apoloMonitorTask?.cancel()
        apoloMonitorTask = nil
        apoloTrackingTask?.cancel()
        apoloTrackingTask = nil
        if apoloIsActive {
            apoloBackend?.stop()
            apoloIsActive = false
        }
        if hasExecutingOperation {
            if let backend = apoloBackend {
                retiredApoloBackends.removeAll { $0.backend == nil }
                if !retiredApoloBackends.contains(where: { $0.backend === backend }) {
                    retiredApoloBackends.append(RetiredBackend(backend))
                }
            }
            apoloBackend = nil

        }
    }

    /// Log-safe source description: scheme, extension and MIME only. Never
    /// the signed URL or its headers.
    private static func apoloSource(_ url: URL) -> String {
        let components = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let mime = components?.queryItems?
            .first { $0.name.lowercased() == "mime" }?
            .value ?? "-"
        let ext = url.pathExtension.isEmpty ? "-" : url.pathExtension
        return "\(url.scheme ?? "-")/\(ext)/\(mime)"
    }

    private static func msSince(_ date: Date) -> Int {
        Int(Date().timeIntervalSince(date) * 1000)
    }

    private func apoloFailedMessage(from state: PlaybackState) -> String? {
        guard case .failed(let message) = state else { return nil }
        return message
    }

    /// Constant-sum raised-cosine crossfade gains so a mid-track swap avoids
    /// both step-cut clicks and coherent +3 dB midpoint bumps.
    private static func upgradeCrossfadeGains(progress: Double) -> (fadeIn: Float, fadeOut: Float) {
        let clamped = max(0.0, min(1.0, progress))
        let fadeIn = Float(0.5 * (1.0 - cos(Double.pi * clamped)))
        return (fadeIn, Float(1.0) - fadeIn)
    }

    /// Prerolls a `LibavcodecAudioHost` (FLAC/Opus) stream ahead of `outgoing` while paused so
    /// network seek + FLAC keyframe decode finish silently before `staged.play()` is timed to
    /// meet the actual decoded `firstPCM` presentation timestamp (`anchorPTS`).
    @MainActor
    private func prepareLibavcodecUpgrade(
        _ staged: ApoloAudioBackend,
        videoId: String,
        initialPos: TimeInterval,
        canProceed: () -> Bool
    ) async -> TimeInterval? {
        if staged.duration > 0, staged.duration - initialPos < 2.2 {
            return nil
        }

        func seekAndAwaitPreroll(_ target: TimeInterval, timeoutSeconds: TimeInterval) async -> Double? {
            staged.preparePostSeekSignal()
            await staged.seek(to: target)
            let deadline = Date().addingTimeInterval(timeoutSeconds)
            while Date() < deadline {
                if let pts = staged.postSeekFirstPCMPTS() {
                    return pts
                }
                if apoloFailedMessage(from: staged.state) != nil || !canProceed() {
                    return nil
                }
                try? await Task.sleep(for: .milliseconds(8))
            }
            return nil
        }

        let seekStarted = Date()
        let firstTarget = initialPos + 3.2
        guard let firstPTS = await seekAndAwaitPreroll(firstTarget, timeoutSeconds: 6.0) else {
            return nil
        }
        var anchorPTS = firstPTS
        var outNow = currentTime
        let firstSeekSeconds = Double(Self.msSince(seekStarted)) / 1000.0
        Log.player.info(
            "UPGRADE_TRACE step=stagedSeeked videoId=\(videoId) route=libavcodec seekMs=\(Self.msSince(seekStarted)) target=\(String(format: "%.3f", firstTarget)) pcmPTS=\(String(format: "%.3f", anchorPTS)) outPos=\(String(format: "%.3f", outNow)) stagedPos=\(String(format: "%.3f", staged.currentTime))"
        )

        if outNow >= anchorPTS - 0.12 {
            let leadNeeded = max(2.2, firstSeekSeconds * 0.75 + 1.0)
            let retryTarget = outNow + leadNeeded
            if staged.duration > 0, retryTarget >= staged.duration - 1.0 {
                return nil
            }
            let retryStarted = Date()
            guard let retryPTS = await seekAndAwaitPreroll(retryTarget, timeoutSeconds: 4.5) else {
                return nil
            }
            anchorPTS = retryPTS
            outNow = currentTime
            Log.player.info(
                "UPGRADE_TRACE step=stagedReseeked videoId=\(videoId) route=libavcodec seekMs=\(Self.msSince(retryStarted)) target=\(String(format: "%.3f", retryTarget)) pcmPTS=\(String(format: "%.3f", anchorPTS)) outPos=\(String(format: "%.3f", outNow))"
            )
            guard outNow < anchorPTS - 0.05 else { return nil }
        }

        let libavStartLead: TimeInterval = 0.115
        let catchupDeadline = Date().addingTimeInterval(8.0)
        let outAtWaitStart = outNow
        while Date() < catchupDeadline {
            guard canProceed(), apoloFailedMessage(from: staged.state) == nil else {
                return nil
            }
            let pos = currentTime
            if pos < outAtWaitStart - 0.25 || pos > anchorPTS + 0.50 {
                return nil
            }
            if pos >= anchorPTS - libavStartLead {
                return anchorPTS
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        return nil
    }

    /// Stages and pre-seeks an upgraded Apolo stream while the outgoing
    /// `apoloBackend` keeps playing at full volume, then cross-fades cleanly
    /// once both renderers are playing at aligned timestamps.
    @MainActor
    func crossfadeToApoloUpgrade(
        urlString: String,
        videoId: String,
        duration: TimeInterval?,
        losslessLabel: String?,
        qualityLabel: String?,
        sourceMIMEType: String?,
        isAtmos: Bool,
        intentGeneration: Int
    ) async -> Bool {
        guard apoloIsActive,
              NowPlaying.shared.playbackKind == .music,
              !apoloAudioInterruptionActive,
              let url = URL(string: urlString),
              ["file", "http", "https"].contains(url.scheme?.lowercased() ?? "") else {
            return false
        }

        let expectedSerial = playRequestSerial
        let expectedApoloGen = apoloGeneration
        func canProceed() -> Bool {
            apoloIsActive
                && apoloGeneration == expectedApoloGen
                && playRequestSerial == expectedSerial
                && NowPlaying.shared.videoId == videoId
                && NowPlaying.shared.playbackGeneration == intentGeneration
                && !Task.isCancelled
                && !activeBackendHasPendingOperation
                && !apoloAudioInterruptionActive
                && sharedState.withLock { $0.desiredPlaying }
        }
        guard canProceed(), !activeBackendHasPendingOperation,
              apoloUpgradeToken == nil,
              canAllocateApoloBackend(), let outgoing = apoloBackend else { return false }
        let upgradeToken = UUID()
        apoloUpgradeToken = upgradeToken
        defer {
            if apoloUpgradeToken == upgradeToken { apoloUpgradeToken = nil }
        }

        let traceStart = Date()
        let outStartPos = currentTime
        let staged = ApoloAudioBackend()
        applyEqualizer(to: staged)
        staged.volume = 0
        do {
            try await staged.load(
                audioURL: url,
                title: NowPlaying.shared.displayTitle,
                artist: NowPlaying.shared.displayArtist,
                sourceMIMEType: sourceMIMEType,
                isAtmos: isAtmos,
                externalID: videoId
            )
        } catch {
            staged.stop()
            return false
        }
        if let failedMessage = apoloFailedMessage(from: staged.state) {
            Log.player.error("APOLO_BETA staged upgrade failed: \(failedMessage)")
            staged.stop()
            return false
        }
        // Keep staged paused at volume 0 while pre-seeking so it starts on beat.
        staged.pause()
        let loadMs = Self.msSince(traceStart)
        let outAfterLoad = currentTime
        let usesLibavcodec = staged.usesLibavcodecRoute
        let routeLabel = usesLibavcodec ? "libavcodec" : "avplayer"
        Log.player.info(
            "UPGRADE_TRACE step=stagedLoaded videoId=\(videoId) route=\(routeLabel) loadMs=\(loadMs) outPos=\(String(format: "%.3f", outAfterLoad)) outDeltaMs=\(Int((outAfterLoad - outStartPos) * 1000)) stagedDur=\(String(format: "%.3f", staged.duration)) source=\(Self.apoloSource(url))"
        )
        guard canProceed() else {
            staged.stop()
            return false
        }

        let seekStarted = Date()
        let seekTarget: TimeInterval
        if usesLibavcodec {
            guard let alignedTarget = await prepareLibavcodecUpgrade(
                staged,
                videoId: videoId,
                initialPos: outAfterLoad,
                canProceed: canProceed
            ) else {
                staged.stop()
                return false
            }
            seekTarget = alignedTarget
        } else {
            // Pre-seek ahead of outgoing by AVQueuePlayer's seek + AudioTap startup
            // latency (~300 ms) and wait until `staged.currentTime` actually
            // advances (confirming PCM frames are flowing, not just `.playing` state).
            let leadSeconds: TimeInterval = 0.30
            seekTarget = max(0, outAfterLoad + leadSeconds)
            if seekTarget > 0 {
                await staged.seek(to: seekTarget)
                guard canProceed(), apoloFailedMessage(from: staged.state) == nil else {
                    staged.stop()
                    return false
                }
            }
            Log.player.info(
                "UPGRADE_TRACE step=stagedSeeked videoId=\(videoId) route=\(routeLabel) seekMs=\(Self.msSince(seekStarted)) target=\(String(format: "%.3f", seekTarget)) outPos=\(String(format: "%.3f", currentTime)) stagedPos=\(String(format: "%.3f", staged.currentTime))"
            )
        }
        let seekElapsedMs = Self.msSince(seekStarted)

        staged.play()
        let playCmdAt = Date()
        var firstStatePlayingMs: Int?
        var ready = false
        for _ in 0..<240 {
            if firstStatePlayingMs == nil, case .playing = staged.state {
                firstStatePlayingMs = Self.msSince(playCmdAt)
            }
            if case .playing = staged.state, staged.currentTime > seekTarget + 0.015 {
                ready = true
                break
            }
            if apoloFailedMessage(from: staged.state) != nil || !canProceed() {
                break
            }
            try? await Task.sleep(for: .milliseconds(5))
        }
        let waitReadyMs = Self.msSince(playCmdAt)
        let outAtReady = currentTime
        let stagedAtReady = staged.currentTime
        Log.player.info(
            "UPGRADE_TRACE step=stagedReady videoId=\(videoId) route=\(routeLabel) ready=\(ready) waitMs=\(waitReadyMs) playingStateMs=\(firstStatePlayingMs ?? -1) totalMs=\(Self.msSince(traceStart)) outPos=\(String(format: "%.3f", outAtReady)) stagedPos=\(String(format: "%.3f", stagedAtReady)) driftMs=\(Int((stagedAtReady - outAtReady) * 1000))"
        )
        guard ready, canProceed() else {
            staged.stop()
            return false
        }

        func abortUpgradeFade() -> Bool {
            staged.volume = 0
            staged.stop()
            let sameTrackActive = apoloIsActive
                && apoloGeneration == expectedApoloGen
                && playRequestSerial == expectedSerial
                && NowPlaying.shared.videoId == videoId
                && NowPlaying.shared.playbackGeneration == intentGeneration
            if sameTrackActive {
                outgoing.volume = Float(max(0, min(1, volumeOverride ?? SettingsStore.shared.playerVolume)))
            } else {
                outgoing.volume = 0
                outgoing.stop()
            }
            return false
        }

        let fadeStarted = Date()
        let fadeSteps = 8
        let fadeStepMs = 6
        for step in 1...fadeSteps {
            guard canProceed() else { return abortUpgradeFade() }
            let currentTarget = Float(max(0, min(1, volumeOverride ?? SettingsStore.shared.playerVolume)))
            let gains = Self.upgradeCrossfadeGains(progress: Double(step) / Double(fadeSteps))
            // Raise incoming before attenuating outgoing so independent CoreAudio render cycles never dip or click.
            staged.volume = currentTarget * gains.fadeIn
            outgoing.volume = currentTarget * gains.fadeOut
            if step < fadeSteps {
                try? await Task.sleep(for: .milliseconds(fadeStepMs))
            }
        }
        let fadeMs = Self.msSince(fadeStarted)
        let totalLeadMs = Int(Date().timeIntervalSince(seekStarted) * 1000)

        apoloGeneration &+= 1
        let newGeneration = apoloGeneration
        apoloMonitorTask?.cancel()
        retireApoloSeekWorker()
        applyEqualizer(to: staged)
        apoloBackend = staged
        outgoing.stop()
        let stagedAtSwap = staged.currentTime
        Log.player.info(
            "UPGRADE_TRACE step=handoffSwapped videoId=\(videoId) fadeMs=\(fadeMs) totalMs=\(Self.msSince(traceStart)) outPos=\(String(format: "%.3f", outAtReady)) stagedPos=\(String(format: "%.3f", stagedAtSwap))"
        )

        let resolvedDuration = max(
            0,
            staged.duration > 0 ? staged.duration : (duration ?? NowPlaying.shared.duration)
        )
        let swapPos = stagedAtSwap > 0 ? stagedAtSwap : seekTarget
        pendingSeek = (swapPos, Date().addingTimeInterval(1.0))
        NowPlaying.shared.losslessFormatLabel = losslessLabel
        NowPlaying.shared.isLosslessStream = losslessLabel != nil
        NowPlaying.shared.qualityBadgeLabel = qualityLabel ?? losslessLabel
        NowPlaying.shared.currentStreamURL = url.absoluteString
        NowPlaying.shared.currentLosslessLabel = losslessLabel
        NowPlaying.shared.duration = resolvedDuration
        NowPlaying.shared.currentTime = swapPos
        NowPlaying.shared.isPlaying = true
        playState.send(.playing)
        setNowPlayingMetadata()
        monitorApolo(
            url: url,
            videoId: videoId,
            generation: newGeneration,
            isLiveRadio: false,
            selectionGeneration: intentGeneration
        )
        // Sample staged clock right after handoff so any render stall shows in the log.
        Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(120))
            guard let self, self.apoloGeneration == newGeneration, let backend = self.apoloBackend else { return }
            Log.player.info(
                "UPGRADE_TRACE step=postHandoff120ms videoId=\(videoId) stagedPos=\(String(format: "%.3f", backend.currentTime)) deltaFromSwapMs=\(Int((backend.currentTime - stagedAtSwap) * 1000)) state=\(String(describing: backend.state))"
            )
        }
        Log.player.info(
            "MID_TRACK_UPGRADE crossfaded videoId=\(videoId) seekMs=\(seekElapsedMs) leadMs=\(totalLeadMs) pos=\(String(format: "%.2f", swapPos)) quality=\(qualityLabel ?? "nil")"
        )
        return true
    }

    private func playWithApolo(
        url: URL,
        videoId: String?,
        title: String?,
        artist: String?,
        duration: TimeInterval?,
        startAt: TimeInterval,
        sourceMIMEType: String? = nil,
        isAtmos: Bool = false,
        isLiveRadio: Bool = false,
        selectionGeneration: Int? = nil
    ) async {
        let oldId = sharedState.withLock { $0.currentVideoId }
        let isNewSong = oldId != nil && oldId != videoId
        let pending = pendingMetadata
        deactivateApoloPlayback()
        apoloIsActive = true
        switch NowPlaying.shared.playbackKind {
        case .radio: NowPlaying.shared.activePlaybackEngine = "ApoloEngine"
        case .podcast: NowPlaying.shared.activePlaybackEngine = "ApoloEngine"
        case .music: NowPlaying.shared.activePlaybackEngine = "ApoloEngine"
        }
        let generation = apoloGeneration
        pendingMetadata = nil
        pendingSeek = nil
        sharedState.withLock {
            $0.currentVideoId = videoId
            $0.pendingVideoId = videoId
            // Do not overwrite a user Pause received while the stream
            // was resolving or during AVFoundation load.
        }
        assertAudioSession()
        guard apoloIsActive, apoloGeneration == generation,
              NowPlaying.shared.videoId == videoId,
                  selectionGeneration == nil || selectionGeneration == NowPlaying.shared.playbackGeneration else { return }

        // Initialize the player state once, before audio starts. `update`
        // starts the timer and requests this song's artwork; `isPlaying`
        // stays false so SponsorBlock cannot seek before the backend plays.
        NowPlaying.shared.isPlaying = false
        if let pending,
           pending.videoId == videoId,
           NowPlaying.shared.videoId == videoId,
           generation == apoloGeneration {
            NowPlaying.shared.update(
                title: pending.title,
                artist: pending.artist,
                videoId: pending.videoId,
                artists: pending.artists,
                thumbnailUrl: pending.thumbnailUrl,
                preserveMissingArtist: true
            )
            NowPlaying.shared.isPlaying = false
            if let duration {
                NowPlaying.shared.duration = max(0, duration)
            }
            Log.player.info(
                "APOLO_BETA metadata videoId=\(pending.videoId) gen=\(generation) source=\(Self.apoloSource(url))"
            )
        } else if let pending {
            Log.player.info(
                "APOLO_BETA metadata dropped videoId=\(pending.videoId) current=\(NowPlaying.shared.videoId ?? "nil")"
            )
        } else {
            Log.player.info(
                "APOLO_BETA metadata already initialized videoId=\(videoId ?? "nil") gen=\(generation)"
            )
        }

        let backend: ApoloAudioBackend
        if let existing = apoloBackend {
            backend = existing
        } else {
            backend = ApoloAudioBackend()
            apoloBackend = backend
        }
        backend.onTrackChange = { [weak self] track in
            guard let self, let videoId = track.externalID,
                  self.apoloGeneration == generation,
                  NowPlaying.shared.videoId == self.currentVideoId,
                  !(NowPlaying.shared.isResolvingNext && DeezerPlaybackBoundary.trackID(NowPlaying.shared.videoId) != nil) else { return }
            self.sharedState.withLock {
                $0.currentVideoId = videoId
                $0.pendingVideoId = nil
            }
            self.activeStagedCarrier = self.preparedStagedCarrier?.matches(videoId:videoId,playbackURL:track.url.absoluteString) == true ? self.preparedStagedCarrier : nil
            self.preparedStagedCarrier = nil
            let manual = self.manualPreparedAdvanceID == videoId
            let prepared = self.preparedCatalogueSource
            self.preparedCatalogueSource = nil
            self.preparedManualEnqueueCount = self.preparedManualEnqueueCount == 1 ? 0 : 2
            let previousSelectionGeneration = NowPlaying.shared.playbackGeneration
            NowPlaying.shared.engineAdvanced(to: videoId, manualPrepared: manual)
            if manual, let prepared, prepared.result.videoId == videoId, prepared.url == track.url {
                let now = NowPlaying.shared
                self.playRequestSerial &+= 1
                self.lastStartedSelectionGeneration = now.playbackGeneration
                self.lastStartedSelectionVideoId = videoId
                self.currentLoudnessDb = prepared.result.loudnessDb
                now.currentStreamURL = track.url.absoluteString
                now.currentLosslessLabel = prepared.losslessLabel
                now.losslessFormatLabel = prepared.losslessLabel
                now.isLosslessStream = prepared.losslessLabel != nil
                now.qualityBadgeLabel = prepared.qualityLabel ?? prepared.losslessLabel
                now.currentSourceName = prepared.sourceName
                now.currentResult = prepared.result
                now.updateVideoAvailability(musicVideoType: prepared.result.musicVideoType)
                Log.player.info("GAPLESS_MANUAL_REUSE videoId=\(videoId) gen=\(now.playbackGeneration)")
            }
            // Both automatic and manual confirmed successors own their own history
            // and system metadata; neither refresh activates the audio session.
            if NowPlaying.shared.playbackGeneration != previousSelectionGeneration,
               NowPlaying.shared.videoId == videoId {
                self.scheduleApoloTracking(isNewSong: true, videoId: videoId, generation: self.apoloGeneration)
                self.setNowPlayingMetadata(activateSession: false)
            }
            // The engine advanced inside its own queue; the old monitor ends
            // on the videoId guard, so start one for the new track and prepare
            // its successor. Without this the next EOF has no observer and no
            // prepared item.
            self.monitorApolo(
                url: track.url,
                videoId: videoId,
                generation: self.apoloGeneration,
                isLiveRadio: false,
                selectionGeneration: manual ? NowPlaying.shared.playbackGeneration : nil
            )
            if DeezerPlaybackBoundary.trackID(videoId) == nil {
                Task {
                    await PlaybackManager.shared.prepareGaplessAfterEngineAdvance(
                        videoId: videoId
                    )
                }
            }
        }
        applyEqualizer(to: backend)
        backend.volume = Float(max(0, min(1, SettingsStore.shared.playerVolume)))
        let apoloBegan = Date()
        // The watchdog must cover the load itself: a slow asset track lookup
        // must be able to fall back instead of waiting forever.
        monitorApolo(
            url: url, videoId: videoId,
            generation: generation, isLiveRadio: isLiveRadio,
            selectionGeneration: selectionGeneration
        )
        Log.player.info(
            "APOLO_BETA begin videoId=\(videoId ?? "nil") kind=\(NowPlaying.shared.playbackKind) source=\(Self.apoloSource(url))"
        )
        PlaybackPerf.step(
            generation: selectionGeneration,
            "apoloBeginLoad",
            videoId: videoId,
            detail: "apoloGen=\(generation) source=\(Self.apoloSource(url))"
        )
        do {
            apoloLoadingBackend = backend
            defer {
                if apoloGeneration == generation, apoloLoadingBackend === backend {
                    apoloLoadingBackend = nil
                }
            }
            if isLiveRadio {
                try await backend.loadLive(
                    stationURL: url,
                    title: title ?? NowPlaying.shared.displayTitle,
                    artist: artist ?? NowPlaying.shared.displayArtist,
                    sourceMIMEType: sourceMIMEType
                )
            } else {
                try await backend.load(
                    audioURL: url,
                    title: title ?? NowPlaying.shared.displayTitle,
                    artist: artist ?? NowPlaying.shared.displayArtist,
                    sourceMIMEType: sourceMIMEType,
                    isAtmos: isAtmos,
                    externalID: videoId
                )
            }
            guard apoloIsActive, apoloGeneration == generation,
                  apoloBackend === backend,
                  NowPlaying.shared.videoId == videoId,
                  selectionGeneration == nil || selectionGeneration == NowPlaying.shared.playbackGeneration else { return }
            apoloLoadingBackend = nil
            let loadMs = Self.msSince(apoloBegan)
            Log.player.info(
                "APOLO_BETA loadReturned videoId=\(videoId ?? "nil") ms=\(loadMs)"
            )
            PlaybackPerf.step(
                generation: selectionGeneration,
                "apoloLoadReturned",
                videoId: videoId,
                stepMs: loadMs
            )
            guard apoloIsActive, apoloGeneration == generation,
                  NowPlaying.shared.videoId == videoId,
                  selectionGeneration == nil || selectionGeneration == NowPlaying.shared.playbackGeneration else { return }
            if let failedMessage = apoloFailedMessage(from: backend.state) {
                Log.player.error("APOLO_BETA load ended in failed state")
                reportAudioFailure(url: url, videoId: videoId, generation: generation)
                return
            }
            // Live streams have no seekable timeline or resume position.
            if !isLiveRadio, startAt > 0 {
                let seekStart = PlaybackPerf.now()
                apoloInitialSeekBackend = backend
                let initialSeekSelection = NowPlaying.shared.playbackGeneration
                let initialSeekSource = playRequestSerial
                armInitialSeekWatchdog(url: url, videoId: videoId, generation: generation,
                                       selection: initialSeekSelection, source: initialSeekSource,
                                       target: startAt)
                await backend.seek(to: startAt)
                guard apoloIsActive, apoloGeneration == generation,
                      apoloBackend === backend,
                      NowPlaying.shared.videoId == videoId,
                      selectionGeneration == nil || selectionGeneration == NowPlaying.shared.playbackGeneration else { return }
                apoloInitialSeekWatchdog?.cancel()
                apoloInitialSeekWatchdog = nil
                apoloInitialSeekBackend = nil
                PlaybackPerf.step(
                    generation: selectionGeneration,
                    "apoloInitialSeek",
                    videoId: videoId,
                    stepMs: PlaybackPerf.elapsedMs(since: seekStart),
                    detail: "startAt=\(String(format: "%.2f", startAt))"
                )
                guard apoloIsActive, apoloGeneration == generation,
                      NowPlaying.shared.videoId == videoId,
                  selectionGeneration == nil || selectionGeneration == NowPlaying.shared.playbackGeneration else { return }
                if let failedMessage = apoloFailedMessage(from: backend.state) {
                    Log.player.error("APOLO_BETA seek ended in failed state")
                    reportAudioFailure(url: url, videoId: videoId, generation: generation)
                    return
                }
            }
            sharedState.withLock {
                if $0.pendingVideoId == videoId { $0.pendingVideoId = nil }
            }
            let canStartAudio = !apoloAudioInterruptionActive
                && sharedState.withLock { $0.desiredPlaying }
            if canStartAudio {
                backend.play()
                PlaybackPerf.step(
                    generation: selectionGeneration,
                    "apoloPlayCommandSent",
                    videoId: videoId
                )
            } else {
                // The new recording may finish loading while iOS is still
                // interrupted. Keep it paused for the guarded resume event.
                backend.pause()
                if apoloAudioInterruptionActive {
                    interruptedPlaybackIdentity = (
                        id: videoId, generation: NowPlaying.shared.playbackGeneration
                    )
                }
            }
            playState.send(canStartAudio ? .playing : .paused)
            NowPlaying.shared.isPlaying = canStartAudio
            if !isLiveRadio {
                pendingSeek = (startAt, Date().addingTimeInterval(1.0))
            }
            NowPlaying.shared.currentTime = isLiveRadio ? 0 : startAt
            NowPlaying.shared.duration = isLiveRadio ? 0 : max(0, duration ?? 0)
            setNowPlayingMetadata()
            if !isLiveRadio {
                scheduleApoloTracking(
                    isNewSong: isNewSong,
                    videoId: videoId,
                    generation: generation
                )
            } else if isNewSong {
                // Leaving music for a station must stop the previous song's
                // listening-history timer without creating a fake radio song.
                Task { @MainActor [weak self] in
                    guard let self, self.apoloGeneration == generation else { return }
                    await PlaybackStateService.shared.stopTracking()
                }
            }
            Log.player.info(
                "APOLO_BETA active kind=\(isLiveRadio ? "radio" : "audio") videoId=\(videoId ?? "nil")"
            )
        } catch {
            guard apoloIsActive, apoloGeneration == generation else { return }
            Log.player.error("APOLO_BETA load failed \(EclipseResolutionDiagnostic.classify(error).message)")
            reportAudioFailure(url: url, videoId: videoId, generation: generation)
        }
    }

    /// Playback must not wait for the history service: the audio path loads
    /// first and books the play afterwards too. The generation guard keeps a
    /// fast skip from starting tracking for a stale song.
    private func scheduleApoloTracking(
        isNewSong: Bool,
        videoId: String?,
        generation: UInt64
    ) {
        apoloTrackingTask?.cancel()
        let selectionGeneration = NowPlaying.shared.playbackGeneration
        apoloTrackingTask = Task { @MainActor [weak self] in
            guard let self, !Task.isCancelled, self.apoloGeneration == generation,
                  NowPlaying.shared.playbackGeneration == selectionGeneration,
                  NowPlaying.shared.videoId == videoId else { return }
            if isNewSong {
                await PlaybackStateService.shared.stopTracking()
            }
            guard !Task.isCancelled, self.apoloGeneration == generation,
                  NowPlaying.shared.playbackGeneration == selectionGeneration,
                  NowPlaying.shared.videoId == videoId else { return }
            if let videoId {
                await PlaybackStateService.shared.startTracking(
                    videoId: videoId,
                    initialPosition: NowPlaying.shared.currentTime
                )
            }
        }
    }

    private func monitorApolo(
        url: URL,
        videoId: String?,
        generation: UInt64,
        isLiveRadio: Bool,
        selectionGeneration: Int? = nil
    ) {
        apoloMonitorTask?.cancel()
        let warmupSelectionGeneration = selectionGeneration ?? NowPlaying.shared.playbackGeneration
        apoloMonitorTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let begun = Date()
            var loggedPlaying = false
            var firstObservedPlayingAt: Date?
            var liveRadioWatchdog = ApoloLiveRadioWatchdog()
            var finiteAudioWatchdog = ApoloFiniteAudioWatchdog()
            // Bound corrective pause retries while the renderer reports
            // a stale playing state.
            var correctivePauseCommand: UInt64?
            var correctivePauseAttempts = 0
            var lastCorrectivePause: ContinuousClock.Instant?
            while !Task.isCancelled {
                let pollMs = loggedPlaying ? 300 : 60
                try? await Task.sleep(for: .milliseconds(pollMs))
                guard !Task.isCancelled, self.apoloIsActive,
                      self.apoloGeneration == generation,
                      NowPlaying.shared.videoId == videoId,
                      selectionGeneration == nil || selectionGeneration == NowPlaying.shared.playbackGeneration,
                      let backend = self.apoloBackend else { return }
                // Sample transitions while an interruption trace is active.
                // This is observer-only: no backend state is modified.
                if self.recoveryBegin != nil {
                    let observed: String
                    switch backend.state {
                    case .idle: observed = "idle"
                    case .loading: observed = "loading"
                    case .playing: observed = "playing"
                    case .paused: observed = "paused"
                    case .finished: observed = "finished"
                    case .failed: observed = "failed"
                    }
                    if observed != self.recoveryObservedState {
                        self.recoveryObservedState = observed
                        self.traceRecovery("apoloState.\(observed)")
                    }
                }
                if self.recoveryEnd != nil,
                   !self.recoveryAdvanced,
                   case .playing = backend.state,
                   let previousPosition = self.recoveryPositionAtEnd,
                   backend.currentTime > previousPosition + 0.15 {
                    self.recoveryAdvanced = true
                    self.traceRecovery("apoloClockAdvanced.notAcousticProof")
                }
                if let baseline = self.recoveryPCMBaseline {
                    let ownsObservation = baseline.generation == generation
                        && baseline.selection == NowPlaying.shared.playbackGeneration
                        && baseline.command == self.playbackCommandGeneration
                        && baseline.source == self.playRequestSerial
                        && baseline.seek == self.seekRequestSerial
                        && baseline.route == self.routeChangeGeneration
                        && self.wantsPlayback && !self.isExplicitlyPausedForCurrentSelection
                        && !self.apoloAudioInterruptionActive
                        && !self.isAudioSessionResumePendingForCurrentSelection
                        && !self.activeBackendHasPendingOperation
                        && self.isBackendAlignedWithSelection
                    if !ownsObservation {
                        self.recoveryPCMBaseline = nil
                    } else {
                        if !self.recoveryPCMObserved, backend.firstPCMRevision != baseline.revision {
                            self.recoveryPCMObserved = true
                            self.traceRecovery("rendererFirstPCMObserved.notAcousticProof")
                        }
                        if baseline.started.duration(to: ContinuousClock.now) >= .seconds(10) {
                            self.recoveryPCMBaseline = nil
                            let position = backend.currentTime
                            let advanced = position.isFinite && baseline.position.isFinite
                                && position > baseline.position + 0.15
                            self.traceRecovery("resumeObservationComplete.clockAdvanced=\(advanced).newFirstPCM=\(self.recoveryPCMObserved)")
                            // Missing firstPCM alone is not evidence of silence.
                            // Recover only a corroborated finite-track clock stall,
                            // away from the natural end, under the same play intent.
                            let reportsPlaying: Bool
                            if case .playing = backend.state { reportsPlaying = true }
                            else { reportsPlaying = false }
                            if InterruptionRecoveryPolicy.shouldRecoverStall(
                                isLive: isLiveRadio, reportsPlaying: reportsPlaying,
                                newPCM: self.recoveryPCMObserved, position: position,
                                baseline: baseline.position, duration: backend.duration
                            ) {
                                Log.player.warning("APOLO_BETA post-interruption clock stall; using source recovery")
                                self.reportAudioFailure(url: url, videoId: videoId,
                                                       generation: generation, confirmedPosition: position)
                                return
                            }
                        }
                    }
                }
                // A seek owns timeout recovery while it is executing. The
                // general monitor must not advance the queue on a transient
                // finished state or spend a second loading/idle budget.
                let seekOwnsRecovery = self.apoloInitialSeekBackend === backend
                    || self.apoloSeekExecutingBackend === backend
                if seekOwnsRecovery {
                    finiteAudioWatchdog.reset()
                    switch backend.state {
                    case .loading, .idle, .finished:
                        continue
                    default:
                        break
                    }
                }
                // Loading/idle/error notifications are not permission to
                // restart audio while the selection is intentionally suspended.
                let playbackSuspended = PlaybackPausePolicy.recoveryIsSuspended(
                    desiredPlaying: self.wantsPlayback,
                    explicitlyPaused: self.isExplicitlyPausedForCurrentSelection,
                    interruptionActive: self.apoloAudioInterruptionActive,
                    activationPending: self.isAudioSessionResumePendingForCurrentSelection
                )
                if playbackSuspended {
                    finiteAudioWatchdog.reset()
                    liveRadioWatchdog.reset()
                    switch backend.state {
                    case .loading, .idle, .failed, .finished:
                        if self.playState.value != .paused { self.playState.send(.paused) }
                        NowPlaying.shared.isPlaying = false
                        if isLiveRadio { NowPlaying.shared.radioPlaybackStatus = .paused }
                        self.updateNowPlayingProgress()
                        continue
                    default:
                        break
                    }
                }
                switch backend.state {
                case .finished:
                    // A terminal event observed while suspended is processed only
                    // after the current selection has permission to play again.
                    let decoderPosition = backend.currentTime
                    let mediaDuration = backend.duration
                    let publishedDuration = NowPlaying.shared.duration
                    let terminalEvidence = PlaybackEndEvidence.Sample(
                        position: decoderPosition, mediaDuration: mediaDuration,
                        publishedDuration: publishedDuration
                    )
                    let early = terminalEvidence.isMateriallyEarly
                    let elapsedPlaying = firstObservedPlayingAt.map {
                        String(format: "%.3f", Date().timeIntervalSince($0))
                    } ?? "unconfirmed"
                    Log.player.warning(
                        "APOLO_BETA finished videoId=\(videoId ?? "nil") gen=\(generation) "
                            + "decoderPosition=\(String(format: "%.3f", decoderPosition)) "
                            + "mediaDuration=\(String(format: "%.3f", mediaDuration)) "
                            + "publishedDuration=\(String(format: "%.3f", publishedDuration)) "
                            + "elapsedPlaying=\(elapsedPlaying) early=\(early) "
                            + "desired=\(self.wantsPlayback)"
                    )
                    if !isLiveRadio, PlaybackEndEvidence.shouldRecoverAfterSeek(
                        decoderPosition: decoderPosition,
                        backendDuration: mediaDuration,
                        recentSeekTarget: self.recentCompletedSeekTarget(),
                        desiredPlaying: self.wantsPlayback && !self.isExplicitlyPausedForCurrentSelection,
                        interruptionActive: self.apoloAudioInterruptionActive
                    ) {
                        Log.player.warning("APOLO_BETA early finish after seek; using source recovery")
                        self.reportAudioFailure(url: url, videoId: videoId, generation: generation,
                                               confirmedPosition: decoderPosition)
                        return
                    }
                    if isLiveRadio {
                        // A live station ending is a stream error, not an EOF
                        // that advances the user's music queue.
                        self.reportAudioFailure(url: url, videoId: videoId, generation: generation)
                    } else {
                        self.playState.send(.stopped)
                        NowPlaying.shared.stopped(videoId: videoId, isEof: true, decoderEvidence: terminalEvidence)
                    }
                    return
                case .failed(let message):
                    if isLiveRadio {
                        NowPlaying.shared.radioPlaybackStatus = .reconnecting
                        // Apolo itself owns three bounded reconnect attempts.
                        // Give those a grace window before source recovery.
                        // Share one deadline across .failed/.loading/.idle,
                        // but never reuse a station-age deadline after a
                        // successful .playing state or iOS interruption.
                        if !liveRadioWatchdog.hasTimedOut(
                            now: Date(),
                            timeout: 35,
                            isInterrupted: self.apoloAudioInterruptionActive,
                            interruptionEndedAt: self.apoloLastInterruptionEndedAt
                        ) {
                            continue
                        }
                    }
                    Log.player.error("APOLO_BETA renderer error")
                    self.reportAudioFailure(url: url, videoId: videoId, generation: generation)
                    return
                case .loading:
                    if isLiveRadio {
                        NowPlaying.shared.radioPlaybackStatus =
                            loggedPlaying ? .reconnecting : .connecting
                    }
                    if isLiveRadio {
                        if liveRadioWatchdog.hasTimedOut(
                            now: Date(),
                            timeout: 40,
                            isInterrupted: self.apoloAudioInterruptionActive,
                            interruptionEndedAt: self.apoloLastInterruptionEndedAt
                        ) {
                            Log.player.warning("APOLO_BETA radio continuous loading timeout; using source recovery")
                            self.reportAudioFailure(
                                url: url, videoId: videoId, generation: generation
                            )
                            return
                        }
                    } else if finiteAudioWatchdog.hasTimedOut(
                        now: Date(),
                        isInterrupted: PlaybackPausePolicy.watchdogIsSuspended(
                            desiredPlaying: self.wantsPlayback,
                            audioInterruptionActive: self.apoloAudioInterruptionActive
                        ),
                        interruptionEndedAt: self.apoloLastInterruptionEndedAt
                    ) {
                        Log.player.warning("APOLO_BETA recovery loading timeout; using source recovery")
                        self.reportAudioFailure(
                            url: url, videoId: videoId, generation: generation
                        )
                        return
                    }
                case .playing:
                    finiteAudioWatchdog.reset()
                    liveRadioWatchdog.reset()
                    if playbackSuspended {
                        if correctivePauseCommand != self.playbackCommandGeneration {
                            correctivePauseCommand = self.playbackCommandGeneration
                            correctivePauseAttempts = 0
                            lastCorrectivePause = nil
                        }
                        let now = ContinuousClock.now
                        // A blocked decoder may ignore the first pause. Retry
                        // at a bounded cadence, never enqueue on every poll.
                        if correctivePauseAttempts < 3,
                           lastCorrectivePause.map({ $0.duration(to: now) >= .seconds(2) }) ?? true {
                            correctivePauseAttempts += 1
                            lastCorrectivePause = now
                            backend.pause()
                            Log.player.info("PLAYBACK_INTENT correctivePause attempt=\(correctivePauseAttempts)")
                        }
                        if self.playState.value != .paused { self.playState.send(.paused) }
                        NowPlaying.shared.isPlaying = false
                        if isLiveRadio { NowPlaying.shared.radioPlaybackStatus = .paused }
                        self.updateNowPlayingProgress()
                        continue
                    }
                    correctivePauseCommand = nil
                    correctivePauseAttempts = 0
                    lastCorrectivePause = nil
                    if isLiveRadio {
                        NowPlaying.shared.radioPlaybackStatus = .live
                    }
                    if !loggedPlaying {
                        loggedPlaying = true
                        firstObservedPlayingAt = Date()
                        self.traceRecovery("apoloPlaying")
                        let monitorMs = Self.msSince(begun)
                        Log.player.info(
                            "APOLO_BETA firstPlaying videoId=\(videoId ?? "nil") "
                                + "ms=\(monitorMs) "
                                + "decoderPosition=\(String(format: "%.3f", backend.currentTime)) "
                                + "mediaDuration=\(String(format: "%.3f", backend.duration))"
                        )
                        PlaybackPerf.firstAudio(
                            generation: selectionGeneration,
                            backend: "apolo",
                            videoId: videoId,
                            detail: "monitorMs=\(monitorMs) decoderPos=\(String(format: "%.3f", backend.currentTime))"
                        )
                    }
                    if self.playState.value != .playing,
                       !self.isAudioSessionResumePendingForCurrentSelection {
                        self.playState.send(.playing)
                    }
                    NowPlaying.shared.isPlaying = true
                    if let videoId, backend.currentExternalID == videoId,
                       self.currentVideoId == videoId {
                        NowPlaying.shared.confirmCatalogueWarmup(videoId:videoId,generation:warmupSelectionGeneration)
                    }
                case .paused:
                    correctivePauseCommand = nil
                    correctivePauseAttempts = 0
                    lastCorrectivePause = nil
                    finiteAudioWatchdog.reset()
                    liveRadioWatchdog.reset()
                    if isLiveRadio {
                        NowPlaying.shared.radioPlaybackStatus = .paused
                    }
                    if self.playState.value != .paused {
                        self.playState.send(.paused)
                    }
                    NowPlaying.shared.isPlaying = false
                case .idle:
                    if isLiveRadio {
                        NowPlaying.shared.radioPlaybackStatus =
                            loggedPlaying ? .reconnecting : .connecting
                    }
                    let idleTimedOut = isLiveRadio
                        ? liveRadioWatchdog.hasTimedOut(
                            now: Date(),
                            timeout: 40,
                            isInterrupted: self.apoloAudioInterruptionActive,
                            interruptionEndedAt: self.apoloLastInterruptionEndedAt
                        )
                        : finiteAudioWatchdog.hasTimedOut(
                            now: Date(),
                            isInterrupted: PlaybackPausePolicy.watchdogIsSuspended(
                                desiredPlaying: self.wantsPlayback,
                                audioInterruptionActive: self.apoloAudioInterruptionActive
                            ),
                            interruptionEndedAt: self.apoloLastInterruptionEndedAt
                        )
                    if idleTimedOut {
                        Log.player.warning(
                            "APOLO_BETA idle timeout; using source recovery"
                        )
                        self.reportAudioFailure(
                            url: url,
                            videoId: videoId,
                            generation: generation
                        )
                        return
                    }
                }
                if backend.duration > 0, NowPlaying.shared.duration <= 0 {
                    NowPlaying.shared.duration = backend.duration
                }
            }
        }
    }

    // Finish tracking before recovery; a later selection owns its own state.
    private func finishAudioFailure(videoId: String?, failedStreamURL: String) {
        guard NowPlaying.shared.videoId == videoId else { return }
        let failedStreamURL = activeStagedCarrier?.failedSource(videoId:videoId,playbackURL:failedStreamURL) ?? failedStreamURL
        activeStagedCarrier = nil
        preparedStagedCarrier = nil
        preparedCatalogueSource = nil
        preparedManualEnqueueCount = 0
        let previousTracking = apoloTrackingTask
        deactivateApoloPlayback()
        pendingMetadata = nil
        pendingSeek = nil
        sharedState.withLock {
            $0.currentVideoId = nil
            $0.pendingVideoId = nil
        }
        NowPlaying.shared.currentStreamURL = nil
        NowPlaying.shared.isPlaying = false
        playState.send(.stopped)
        updateNowPlayingProgress()
        let failureGeneration = apoloGeneration
        let failureSerial = playRequestSerial
        let selection = NowPlaying.shared.playbackGeneration
        Task { @MainActor [weak self] in
            await previousTracking?.value
            guard let self, self.apoloGeneration == failureGeneration,
                  self.playRequestSerial == failureSerial,
                  NowPlaying.shared.playbackGeneration == selection,
                  NowPlaying.shared.videoId == videoId else { return }
            await PlaybackStateService.shared.stopTracking()
            guard self.apoloGeneration == failureGeneration,
                  self.playRequestSerial == failureSerial,
                  NowPlaying.shared.playbackGeneration == selection,
                  NowPlaying.shared.videoId == videoId else { return }
            NowPlaying.shared.stopped(videoId: videoId, isEof: false, failedStreamURL: failedStreamURL)
        }
    }

    private func reportAudioFailure(url: URL, videoId: String?, generation: UInt64, confirmedPosition: TimeInterval? = nil) {
        guard apoloIsActive, apoloGeneration == generation,
              NowPlaying.shared.videoId == videoId else { return }
        if NowPlaying.shared.playbackKind != .radio, isBackendAlignedWithSelection, pendingSeek == nil,
           let observed = confirmedPosition ?? apoloBackend?.currentTime {
            NowPlaying.shared.rememberInterruptedPlayback(observed, for: videoId)
        }
        finishAudioFailure(videoId: videoId, failedStreamURL: url.absoluteString)
    }
}

// MARK: - Seek watchdog budget (standalone regression target)
struct SeekWatchdogBudget {
    private(set) var remaining: Duration

    init(limit: Duration) { remaining = max(.zero, limit) }

    mutating func observe(elapsed: Duration, interruptedBefore: Bool,
                          interruptedAfter: Bool, revisionBefore: UInt64,
                          revisionAfter: UInt64) {
        guard !interruptedBefore, !interruptedAfter,
              revisionBefore == revisionAfter else { return }
        remaining = max(.zero, remaining - max(.zero, elapsed))
    }

    func canRecover(interrupted: Bool) -> Bool {
        remaining == .zero && !interrupted
    }
}

// MARK: - Renderer admission (standalone regression target)
enum RendererAdmissionPolicy {
    static func allowsAllocation(retained: Int, pendingRetirement: Bool,
                                 stagedReservation: Bool, limit: Int) -> Bool {
        guard retained >= 0, limit > 0, retained < limit else { return false }
        let reservations = (pendingRetirement ? 1 : 0) + (stagedReservation ? 1 : 0)
        return reservations < limit - retained
    }
}
