//
//  PlayerController.swift
//  Apollo
//
//  Created by 686udjie on 28/06/2026.
//

import Foundation
import ApoloEngine
import Synchronization
import MediaPlayer
import Combine
import AVFoundation
import UIKit

// MARK: - PlayerController

/// Selection and playback intent state.
private struct AudioSelectionState: Sendable {
    var currentVideoId: String?
    var pendingVideoId: String?
    var desiredPlaying = false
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

    /// Deferred title/artwork metadata, applied to the new source so the UI never shows a new title while the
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
    private var apoloAudioInterruptionActive = false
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
    /// including delayed source recovery. An unrelated new selection can still play.
    private var explicitlyPausedSelectionGeneration: Int?
    private var explicitlyPausedSelectionVideoId: String?
    private var lastStartedSelectionGeneration: Int?
    private var lastStartedSelectionVideoId: String?
    var wantsPlayback: Bool { sharedState.withLock { $0.desiredPlaying } }
    private func userPauseGeneration(for videoId: String?) -> Int? {
        guard explicitlyPausedSelectionVideoId == videoId else { return nil }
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
        PlaybackPausePolicy.shouldAdvanceAutomatically(
            generation: NowPlaying.shared.playbackGeneration,
            explicitlyPausedGeneration: userPauseGeneration(for: NowPlaying.shared.videoId),
            desiredPlaying: wantsPlayback
        )
    }
    /// Resolve can fail before play() sets desiredPlaying for a new selection.
    /// Unlike EOF, recovery may use that fresh selection's intent, but not
    /// while interruption, deferred activation or headset privacy protection
    /// is withholding playback.
    var canRecoverAfterSourceFailure: Bool {
        guard !apoloAudioInterruptionActive,
              !isAudioSessionResumePendingForCurrentSelection,
              headsetHandoffIntent == nil,
              unplugManualPlayPermit == nil,
              let selected = NowPlaying.shared.videoId else { return false }
        return wantsPlaybackForSelection(videoId: selected)
    }
    // Diagnostics only. Never used to decide when to resume or fall back.
    private var recoveryID: UInt64 = 0
    private var recoveryBegin: TimeInterval?
    private var recoveryEnd: TimeInterval?
    private var recoveryPositionAtEnd: TimeInterval?
    private var recoveryAdvanced = false
    private var recoveryObservedState: String?


    let playState = CurrentValueSubject<State, Never>(.stopped)
    var nowPlayingInfo = [String: Any]()
    /// Temporary volume (0…1) used to mask the lossless hot-swap. `nil` means
    /// follow the user setting.
    private var volumeOverride: Double?
    private var pendingSeek: (target: TimeInterval, deadline: Date)?
    private var metadataDebounceTask: Task<Void, Never>?

    // Opt-in audio-only beta. Apollo retains queue, system commands and session.
    private var apoloBackend: ApoloAudioBackend?
    private var apoloIsActive = false
    private var apoloGeneration: UInt64 = 0
    private var apoloSelectionGeneration: Int?
    private var apoloLastObservedPosition: TimeInterval?
    /// Every explicit source load, not only queue-owned intents, receives a
    /// serial token. Older async operations cannot publish onto a new load.
    private var playRequestSerial: UInt64 = 0
    private var confirmedSourceHistory = ConfirmedSourceHistory(capacity: 100)

    // Only stable provider identities participate; generic add-on labels
    // cannot distinguish independent resolvers.
    func confirmedRecallEntry(for identity: String, intent: Int) -> ConfirmedSourceHistory.Entry? {
        guard NowPlaying.shared.playbackGeneration == intent else { return nil }
        return confirmedSourceHistory.entries.first {
            $0.identity == identity && ["qobuz", "jiosaavn"].contains($0.provider)
        }
    }
    private var sourceEvidenceSeekEpoch: UInt64 = 0
    private var sourceEvidenceSeeksInFlight = 0
    private struct UserSeekCommand {
        let time: TimeInterval
        let seekEpoch: UInt64
        let generation: UInt64
        let selection: Int?
        let videoId: String?
    }
    private var userSeekSlot = LatestSeekSlot<UserSeekCommand>()
    private var latestUserSeekTask: Task<Void, Never>?
    private var userSeekWorkerID: UInt64 = 0
    private var apoloMonitorTask: Task<Void, Never>?
    private var apoloTrackingTask: Task<Void, Never>?
    var isApoloActive: Bool { apoloIsActive }

    /// True only when the active backend (Apolo) is loaded with
    /// the track currently selected in `NowPlaying`, no skip/resolve is in
    /// flight, and no file load is pending. While a skip is resolving or
    /// loading, the backend still holds the previous song's `time-pos` and
    /// `duration`.
    var isBackendAlignedWithSelection: Bool {
        guard !NowPlaying.shared.isResolvingNext,
              let selected = NowPlaying.shared.videoId else { return false }
        let (active, pending) = sharedState.withLock {
            ($0.currentVideoId, $0.pendingVideoId)
        }
        guard pending == nil else { return false }
        return active == selected
    }

    var currentTime: TimeInterval {
        guard isBackendAlignedWithSelection else { return 0 }
        let rawPos = PlaybackClockPolicy.position(raw: apoloIsActive ? (apoloBackend?.currentTime ?? 0) : 0, fallback: NowPlaying.shared.currentTime, duration: duration)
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
        return PlaybackClockPolicy.duration(media: apoloIsActive ? (apoloBackend?.duration ?? 0) : 0, published: NowPlaying.shared.duration)
    }

    enum State: Equatable { case stopped, playing, paused }

    private init() {
        assertAudioSession()
        setupRemoteCommands()
        observeInterruptions()
        observeAudioSessionReset()
    }


    /// Radio titles come from whichever engine actually owns playback.
    /// Never read a stale ICY title from the preceding station.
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
        videoId: String?,
        bypassApolo: Bool
    ) -> Bool {
        guard videoId?.hasPrefix(NowPlaying.radioPrefix) == true,
              apoloSelectionGeneration == NowPlaying.shared.playbackGeneration else { return false }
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
            apoloRadioEnabled: true,
            isLoadingOrPlaying: isApoloLoadingOrPlaying,
            desiredPlaying: sharedState.withLock { $0.desiredPlaying },
            isInterrupted: apoloAudioInterruptionActive
        )
        let shouldSuppress = LiveRadioDuplicateRequestPolicy.shouldSuppress(
            requestedID: videoId,
            requestedURL: url,
            bypassApolo: bypassApolo,
            active: activeSession
        )
        if shouldSuppress {
            // No request serial/metadata/AVPlayerItem modification.
            Log.player.info("RADIO_DUPLICATE_SUPPRESSED videoId=\(videoId ?? "nil")")
        }
        return shouldSuppress
    }
    @discardableResult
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
        bypassApolo: Bool = false,
        intentGeneration: Int? = nil,
        sourceMIMEType: String? = nil,
        isAtmos: Bool = false,
        bypassSponsorBlock: Bool = false,
        addonRecoveryToken: UUID? = nil,
        confirmedSourceProvider: String? = nil,
        confirmedSourceQuality: String? = nil,
        recallPermit: RecallDispatchPermit? = nil
    ) async -> PlaybackDispatchOutcome {
        if let intentGeneration,
           intentGeneration != NowPlaying.shared.playbackGeneration {
            Log.player.info(
                "PLAY_INTENT drop gen=\(intentGeneration) current=\(NowPlaying.shared.playbackGeneration) videoId=\(videoId ?? "nil")"
            )
            return .superseded
        }
        guard NowPlaying.shared.allowsAddonRecoveryDispatch(videoId: videoId,
            generation: intentGeneration ?? NowPlaying.shared.playbackGeneration, token: addonRecoveryToken) else { return .superseded }
        let candidateURL = URL(string: url)
        if let candidateURL,
           shouldSuppressDuplicateLiveRadioLoad(
               url: candidateURL,
               videoId: videoId,
               bypassApolo: bypassApolo
           ) {
            return .superseded
        }
        playRequestSerial &+= 1
        let requestSerial = playRequestSerial
        guard let url = candidateURL else {
            Log.player.error("Invalid playback source URL")
            return .rejected
        }
        let currentSelectionGeneration = NowPlaying.shared.playbackGeneration
        let traceGeneration = intentGeneration ?? currentSelectionGeneration
        PlaybackPerf.step(
            generation: traceGeneration,
            "playerControllerPlay",
            videoId: videoId,
            detail: "bypassApolo=\(bypassApolo)"
        )
        if !bypassApolo {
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
        } else {
            Log.player.info(
                "PLAYBACK_INTENT unsupportedEngineBypass gen=\(currentSelectionGeneration) desired=\(wantsPlayback)"
            )
        }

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
        if let intentGeneration,
           intentGeneration != NowPlaying.shared.playbackGeneration {
            Log.player.info(
                "PLAY_INTENT drop post-await gen=\(intentGeneration) current=\(NowPlaying.shared.playbackGeneration) videoId=\(videoId ?? "nil")"
            )
            return .superseded
        }
        guard NowPlaying.shared.allowsAddonRecoveryDispatch(videoId: videoId,
            generation: intentGeneration ?? NowPlaying.shared.playbackGeneration, token: addonRecoveryToken) else { return .superseded }
        guard PlaybackIntentGuard.isLatest(
            serial: requestSerial, latestSerial: playRequestSerial
        ) else {
            Log.player.info(
                "PLAY_INTENT drop superseded source request videoId=\(videoId ?? "nil") serial=\(requestSerial)"
            )
            return .superseded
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
        guard NowPlaying.shared.videoId == videoId else { return .superseded }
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

        // The three Apolo beta routes are independent. Apollo still owns
        // queue, session and remote commands. Podcasts are finite/seekeable;
        // only the radio route uses Apolo.loadLive.
        let playbackKind = NowPlaying.shared.playbackKind
        let isLiveRadio = playbackKind == .radio
        if isLiveRadio {
            NowPlaying.shared.radioPlaybackStatus = .connecting
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if !bypassApolo,
           (isLiveRadio
                ? ["http", "https"].contains(scheme)
                : ["file", "http", "https"].contains(scheme)) {
            // A station is a continuous live session: no intro skip or
            // saved playback position may be applied to it.
            var playbackStart = isLiveRadio ? 0 : (startAt > 0 ? startAt : skipStart)
            if !isLiveRadio, startAt == 0, addonRecoveryToken == nil,
               let recovery = NowPlaying.shared.failureResumePosition(
                   for: videoId, duration: duration ?? NowPlaying.shared.duration
               ) {
                // Failure recovery is not a persisted resume: it may legitimately
                // be within the final five seconds of a recording.
                playbackStart = recovery
                Log.player.info("FAILURE_RESUME applying gen=\(traceGeneration) position=\(String(format: "%.3f", recovery))")
            } else if !isLiveRadio, startAt == 0, addonRecoveryToken == nil,
               let resume = NowPlaying.shared.takeResumePosition(for: videoId),
               resume > 5,
               resume < (duration ?? .greatestFiniteMagnitude) - 5 {
                playbackStart = resume
            }
            let sourceEntry = ConfirmedSourceHistory.dispatchEntry(
                intent: intentGeneration, currentGeneration: NowPlaying.shared.playbackGeneration,
                identity: videoId, provider: confirmedSourceProvider, rawQuality: confirmedSourceQuality
            )
            return await playWithApolo(
                url: url,
                videoId: videoId,
                title: title,
                artist: artist,
                duration: duration,
                startAt: playbackStart,
                sourceMIMEType: sourceMIMEType,
                isAtmos: isAtmos,
                isLiveRadio: isLiveRadio,
                selectionGeneration: traceGeneration,
                confirmedSourceEntry: sourceEntry,
                recallPermit: recallPermit
            )
        }
        // No second playback engine. Source recovery remains owned by NowPlaying.
        Log.player.error("APOLO_ONLY unsupported source or engine bypass requested")
        finishApoloOnlyFailure(videoId: videoId)
        return .failureHandled
    }

    func seek(to requestedTime: TimeInterval) {
        guard let time = PlaybackClockPolicy.seekTarget(requestedTime, duration: duration) else { return }
        // Never seek an outgoing or still-loading renderer on behalf of a new selection.
        guard NowPlaying.shared.playbackKind != .radio,
              apoloIsActive, isBackendAlignedWithSelection,
              Self.ownsResumeSelection(
                selected: NowPlaying.shared.videoId, active: currentVideoId,
                pending: pendingVideoId,
                selectedGeneration: NowPlaying.shared.playbackGeneration,
                loadedGeneration: apoloSelectionGeneration
              ) else { return }
        sourceEvidenceSeekEpoch &+= 1
        let seekEpoch = sourceEvidenceSeekEpoch
        let generation = apoloGeneration
        let selection = apoloSelectionGeneration
        let videoId = NowPlaying.shared.videoId
        NowPlaying.shared.clearFailureResume()
        apoloLastObservedPosition = nil
        pendingSeek = (time, Date().addingTimeInterval(1.5))
        NowPlaying.shared.currentTime = time
        userSeekSlot.submit(UserSeekCommand(time: time, seekEpoch: seekEpoch,
            generation: generation, selection: selection, videoId: videoId))
        guard latestUserSeekTask == nil else { return }
        userSeekWorkerID &+= 1
        let workerID = userSeekWorkerID
        sourceEvidenceSeeksInFlight += 1
        latestUserSeekTask = Task { @MainActor [weak self] in
            guard let self else { return }
            defer {
                self.sourceEvidenceSeeksInFlight -= 1
                if self.userSeekWorkerID == workerID {
                    self.latestUserSeekTask = nil
                }
            }
            while !Task.isCancelled, self.userSeekWorkerID == workerID,
                  let command = self.userSeekSlot.take() {
                let (time, seekEpoch, generation, selection, videoId) =
                    (command.time, command.seekEpoch, command.generation, command.selection, command.videoId)
                guard self.sourceEvidenceSeekEpoch == seekEpoch,
                      Self.ownsRendererEvent(
                        active: self.apoloIsActive, cancelled: Task.isCancelled,
                        eventID: videoId, selectedID: NowPlaying.shared.videoId,
                        eventEpoch: generation, rendererEpoch: self.apoloGeneration,
                        eventSelection: selection, loadedSelection: self.apoloSelectionGeneration,
                        selectedGeneration: NowPlaying.shared.playbackGeneration
                      ) else { continue }
                await self.apoloBackend?.seek(to: time)
                guard self.sourceEvidenceSeekEpoch == seekEpoch,
                      self.userSeekWorkerID == workerID,
                      Self.ownsRendererEvent(
                        active: self.apoloIsActive, cancelled: Task.isCancelled,
                        eventID: videoId, selectedID: NowPlaying.shared.videoId,
                        eventEpoch: generation, rendererEpoch: self.apoloGeneration,
                        eventSelection: selection, loadedSelection: self.apoloSelectionGeneration,
                        selectedGeneration: NowPlaying.shared.playbackGeneration
                      ) else { continue }
                self.updateNowPlayingProgress()
            }
        }
    }

    private func invalidateUserSeekWorker() {
        userSeekWorkerID &+= 1
        userSeekSlot.clear()
        latestUserSeekTask?.cancel()
        latestUserSeekTask = nil
    }

    nonisolated static func ownsResumeSelection(
        selected: String?, active: String?, pending: String?,
        selectedGeneration: Int, loadedGeneration: Int?
    ) -> Bool {
        guard let selected, pending == nil else { return false }
        return active == selected && loadedGeneration == selectedGeneration
    }

    func setPaused(
        _ paused: Bool,
        forceBackendCommand: Bool = false,
        systemRecovery: Bool = false
    ) {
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
        // Play is authorized by the loaded selection, not the provider type.
        // A pending load consumes the intent when its own generation completes.
        if !paused, apoloIsActive,
           !Self.ownsResumeSelection(
                selected: NowPlaying.shared.videoId,
                active: currentVideoId, pending: pendingVideoId,
                selectedGeneration: NowPlaying.shared.playbackGeneration,
                loadedGeneration: apoloSelectionGeneration) {
            playbackCommandGeneration &+= 1
            sharedState.withLock { $0.desiredPlaying = true }
            // A current-generation pending load owns this intent. Do not
            // send a pause command into that load just because it is pending.
            if apoloSelectionGeneration != NowPlaying.shared.playbackGeneration
                || currentVideoId != NowPlaying.shared.videoId {
                apoloBackend?.pause()
            }
            playState.send(.paused)
            NowPlaying.shared.isPlaying = false
            updateNowPlayingProgress()
            Log.player.info("PLAY_DEFER_UNALIGNED gen=\(NowPlaying.shared.playbackGeneration)")
            return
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
                || apoloNeedsResume || explicitInterruptionRecovered
                || (!paused && !systemRecovery && NowPlaying.shared.hasPendingAddonFailure) else {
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
                if apoloIsActive { apoloBackend?.pause() }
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
        guard apoloIsActive, let backend = apoloBackend else {
            // Explicit Play on a failed add-on is a new bounded resolver attempt,
            // not a command to an absent backend. System recovery cannot start one.
            if !paused, !systemRecovery { NowPlaying.shared.retryAddonFailureExplicitly() }
            // Preserve the intent for a pending source, never publish phantom Play.
            if paused { playState.send(.paused) }
            NowPlaying.shared.isPlaying = false
            updateNowPlayingProgress()
            return
        }
        if paused { backend.pause() } else { backend.play() }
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
        let selectionWantsPlayback = np.videoId.map {
            wantsPlaybackForSelection(videoId: $0)
        } ?? wantsPlayback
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
        // source recovery from starting after this explicit Pause.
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

    func applyPlaybackSettings() {
        // Audio settings requiring the engine DSP adapter are not yet wired.
        applyPlayerVolume()
    }
}

// MARK: - Audio-only video compatibility
extension PlayerController {
    // Until a validated native video route is available, keep artwork mode.
    func handleVideoStreamFailure() {
        NowPlaying.shared.isVideoMode = false
        NowPlaying.shared.isVideoReady = false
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

    @discardableResult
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
            recoveryID &+= 1
            recoveryBegin = ProcessInfo.processInfo.systemUptime
            recoveryEnd = nil
            recoveryPositionAtEnd = nil
            recoveryAdvanced = false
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
            let optionsValue = userInfo[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let options = AVAudioSession.InterruptionOptions(rawValue: optionsValue)
            let systemAllowsResume = options.contains(.shouldResume) || wasPlayingBeforeInterruption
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
                      !self.isExplicitlyPausedForCurrentSelection else {
                    self.traceRecovery("resumeDroppedSupersededIntent")
                    return
                }
                guard let interruptedIdentity,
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
                let autoResumeAllowed = userWantsPlaying && systemAllowsResume
                    && (self.headsetHandoffIntent == nil || handoffAllowed)
                guard handoffAllowed || autoResumeAllowed else {
                    self.traceRecovery("resumeBlocked.userOrSpeakerOrIdentity")
                    self.wasPlayingBeforeInterruption = false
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
        Task { @MainActor in
            self.assertAudioSession()
            self.setNowPlayingMetadata()
            if self.sharedState.withLock({ $0.desiredPlaying }), self.playState.value != .playing {
                self.setPaused(false)
            }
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
                desiredPlaying: desired || handoffAllowed,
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
        let liveDur: Double = aligned && apoloIsActive ? (apoloBackend?.duration ?? 0) : 0
        let duration = PlaybackClockPolicy.duration(media: liveDur, published: np.duration)
        if !isLiveRadio, aligned, duration > 0 { np.duration = duration }

        let livePos: Double = aligned && apoloIsActive ? (apoloBackend?.currentTime ?? 0) : 0
        let effectiveLivePos: Double
        if aligned, let seek = pendingSeek, Date() < seek.deadline, abs(livePos - seek.target) > 0.5 {
            effectiveLivePos = seek.target
        } else {
            effectiveLivePos = livePos
        }
        let elapsed = PlaybackClockPolicy.position(raw: aligned && apoloIsActive ? effectiveLivePos : np.currentTime, fallback: np.currentTime, duration: duration)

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
        MPRemoteCommandCenter.shared().changePlaybackPositionCommand.isEnabled = !isLiveRadio
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackQueueIndex] = np.queueIndex
        nowPlayingInfo[MPNowPlayingInfoPropertyPlaybackQueueCount] = np.queueSongs.count
        if let image = np.thumbnailUIImage {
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
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] =
                np.failureResumePosition(for: np.videoId, duration: np.duration) ?? 0
            info[MPNowPlayingInfoPropertyPlaybackRate] = 0
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = np.queueIndex
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = np.queueSongs.count
            nowPlayingInfo = info
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            MPNowPlayingInfoCenter.default().playbackState = np.isPlaying ? .playing : .paused
            return
        }
        guard apoloIsActive, let backend = apoloBackend else { return }
        let clockDuration = PlaybackClockPolicy.duration(media: backend.duration, published: np.duration)
        var props = (dur: clockDuration, pos: PlaybackClockPolicy.position(raw: backend.currentTime, fallback: np.currentTime, duration: clockDuration))
        guard props.dur > 0 else { return }

        if let seek = pendingSeek {
            if Date() < seek.deadline, abs(props.pos - seek.target) > 0.5 {
                props.pos = PlaybackClockPolicy.position(raw: seek.target, fallback: props.pos, duration: props.dur)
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
                self.traceRecovery("appActive")
                self.retryDeferredAudioSessionResume(reason: "didBecomeActive")
                NowPlaying.shared.refreshRadioMetadataForCurrentStation()
            }
        }
    }
}


// MARK: - ApoloEngine beta (music, podcasts, and opt-in live radio)

extension PlayerController {
    /// Releases the experimental renderer before replacing a source. Also makes
    /// outstanding FFmpeg probe results and monitor ticks obsolete.
    private func deactivateApoloPlayback() {
        apoloGeneration &+= 1
        invalidateUserSeekWorker()
        apoloSelectionGeneration = nil
        apoloLastObservedPosition = nil
        apoloMonitorTask?.cancel()
        apoloMonitorTask = nil
        apoloTrackingTask?.cancel()
        apoloTrackingTask = nil
        if apoloIsActive {
            apoloBackend?.stop()
            apoloIsActive = false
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
                && !apoloAudioInterruptionActive
                && sharedState.withLock { $0.desiredPlaying }
        }
        guard canProceed(), let outgoing = apoloBackend else { return false }

        let traceStart = Date()
        let outStartPos = currentTime
        let staged = ApoloAudioBackend()
        staged.volume = 0
        do {
            try await staged.load(
                audioURL: url,
                title: NowPlaying.shared.displayTitle,
                artist: NowPlaying.shared.displayArtist,
                sourceMIMEType: sourceMIMEType,
                isAtmos: isAtmos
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
        invalidateUserSeekWorker()
        let newGeneration = apoloGeneration
        apoloSelectionGeneration = intentGeneration
        apoloLastObservedPosition = nil
        apoloMonitorTask?.cancel()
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
        selectionGeneration: Int? = nil,
        confirmedSourceEntry: ConfirmedSourceHistory.Entry? = nil,
        recallPermit: RecallDispatchPermit? = nil
    ) async -> PlaybackDispatchOutcome {
        if let recallPermit {
            guard !isLiveRadio, recallPermit.consume(url: url.absoluteString,
                entry: confirmedSourceEntry, generation: NowPlaying.shared.playbackGeneration,
                now: ProcessInfo.processInfo.systemUptime, cancelled: Task.isCancelled) else { return .rejected }
        }
        let oldId = sharedState.withLock { $0.currentVideoId }
        let isNewSong = oldId != nil && oldId != videoId
        let pending = pendingMetadata
        deactivateApoloPlayback()
        apoloIsActive = true
        apoloSelectionGeneration = selectionGeneration ?? NowPlaying.shared.playbackGeneration
        switch NowPlaying.shared.playbackKind {
        case .radio: NowPlaying.shared.activePlaybackEngine = "ApoloEngine (Radio Beta)"
        case .podcast: NowPlaying.shared.activePlaybackEngine = "ApoloEngine (Podcast Beta)"
        case .music: NowPlaying.shared.activePlaybackEngine = "ApoloEngine (Beta)"
        }
        let generation = apoloGeneration
        pendingMetadata = nil
        pendingSeek = nil
        NowPlaying.shared.isVideoMode = false
        NowPlaying.shared.isVideoReady = false
        sharedState.withLock {
            $0.currentVideoId = videoId
            $0.pendingVideoId = videoId
            // Do not overwrite a user Pause received while the stream
            // was resolving or during AVFoundation load.
        }
        assertAudioSession()
        guard apoloIsActive, apoloGeneration == generation,
              NowPlaying.shared.videoId == videoId,
                  apoloSelectionGeneration == NowPlaying.shared.playbackGeneration else { return .superseded }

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
        backend.volume = Float(max(0, min(1, SettingsStore.shared.playerVolume)))
        let apoloBegan = Date()
        // The watchdog must cover the load itself: a slow asset track lookup
        // must be able to fall back instead of waiting forever.
        monitorApolo(
            url: url, videoId: videoId,
            generation: generation, isLiveRadio: isLiveRadio,
            selectionGeneration: selectionGeneration,
            confirmedSourceEntry: confirmedSourceEntry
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
                    isAtmos: isAtmos
                )
            }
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
                  apoloSelectionGeneration == NowPlaying.shared.playbackGeneration else { return .superseded }
            if let failedMessage = apoloFailedMessage(from: backend.state) {
                Log.player.error("APOLO_BETA load ended in failed state: \(failedMessage)")
                reportApoloFailure(url: url, videoId: videoId, generation: generation)
                return .failureHandled
            }
            // Live streams have no seekable timeline or resume position.
            if !isLiveRadio, startAt > 0 {
                let seekStart = PlaybackPerf.now()
                await backend.seek(to: startAt)
                PlaybackPerf.step(
                    generation: selectionGeneration,
                    "apoloInitialSeek",
                    videoId: videoId,
                    stepMs: PlaybackPerf.elapsedMs(since: seekStart),
                    detail: "startAt=\(String(format: "%.2f", startAt))"
                )
                guard apoloIsActive, apoloGeneration == generation,
                      NowPlaying.shared.videoId == videoId,
                  apoloSelectionGeneration == NowPlaying.shared.playbackGeneration else { return .superseded }
                if let failedMessage = apoloFailedMessage(from: backend.state) {
                    Log.player.error("APOLO_BETA seek ended in failed state: \(failedMessage)")
                    reportApoloFailure(url: url, videoId: videoId, generation: generation)
                    return .failureHandled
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
            guard Self.ownsRendererEvent(
                active: apoloIsActive, cancelled: Task.isCancelled,
                eventID: videoId, selectedID: NowPlaying.shared.videoId,
                eventEpoch: generation, rendererEpoch: apoloGeneration,
                eventSelection: apoloSelectionGeneration, loadedSelection: apoloSelectionGeneration,
                selectedGeneration: NowPlaying.shared.playbackGeneration
            ) else { return .superseded }
            Log.player.error("APOLO_BETA load failed: \(error)")
            reportApoloFailure(url: url, videoId: videoId, generation: generation)
            return .failureHandled
        }
        return .accepted
    }

    /// Playback must not wait for the history service: load first, then book the play. The generation guard keeps a
    /// fast skip from starting tracking for a stale song.
    private func scheduleApoloTracking(
        isNewSong: Bool,
        videoId: String?,
        generation: UInt64
    ) {
        apoloTrackingTask?.cancel()
        let trackingSelection = apoloSelectionGeneration
        apoloTrackingTask = Task { @MainActor [weak self] in
            guard let self, Self.ownsRendererEvent(
                active: self.apoloIsActive, cancelled: Task.isCancelled,
                eventID: videoId, selectedID: NowPlaying.shared.videoId,
                eventEpoch: generation, rendererEpoch: self.apoloGeneration,
                eventSelection: trackingSelection, loadedSelection: self.apoloSelectionGeneration,
                selectedGeneration: NowPlaying.shared.playbackGeneration
            ) else { return }
            if isNewSong {
                await PlaybackStateService.shared.stopTracking()
            }
            guard Self.ownsRendererEvent(
                active: self.apoloIsActive, cancelled: Task.isCancelled,
                eventID: videoId, selectedID: NowPlaying.shared.videoId,
                eventEpoch: generation, rendererEpoch: self.apoloGeneration,
                eventSelection: trackingSelection, loadedSelection: self.apoloSelectionGeneration,
                selectedGeneration: NowPlaying.shared.playbackGeneration
            ) else { return }
            if let videoId {
                await PlaybackStateService.shared.startTracking(
                    videoId: videoId,
                    initialPosition: NowPlaying.shared.currentTime
                )
            }
        }
    }

    // Renderer epoch and catalog selection epoch are independent. Re-selecting
    // the same ID must not grant an old monitor authority over the new intent.
    nonisolated static func ownsRendererEvent(
        active: Bool, cancelled: Bool, eventID: String?, selectedID: String?,
        eventEpoch: UInt64, rendererEpoch: UInt64,
        eventSelection: Int?, loadedSelection: Int?, selectedGeneration: Int
    ) -> Bool {
        guard active, !cancelled, let eventID, eventID == selectedID,
              let eventSelection else { return false }
        return eventEpoch == rendererEpoch
            && eventSelection == loadedSelection
            && eventSelection == selectedGeneration
    }

    private func monitorApolo(
        url: URL,
        videoId: String?,
        generation: UInt64,
        isLiveRadio: Bool,
        selectionGeneration: Int? = nil,
        confirmedSourceEntry: ConfirmedSourceHistory.Entry? = nil
    ) {
        apoloMonitorTask?.cancel()
        let evidenceSerial = playRequestSerial
        let evidenceSelection = apoloSelectionGeneration
        apoloMonitorTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let begun = Date()
            var evidence = ConfirmedSourceSampler()
            var loggedPlaying = false
            var firstObservedPlayingAt: Date?
            var liveRadioWatchdog = ApoloLiveRadioWatchdog()
            var finiteAudioWatchdog = ApoloFiniteAudioWatchdog()
            while !Task.isCancelled {
                let pollMs = loggedPlaying ? 300 : 60
                try? await Task.sleep(for: .milliseconds(pollMs))
                guard Self.ownsRendererEvent(
                    active: self.apoloIsActive, cancelled: Task.isCancelled,
                    eventID: videoId, selectedID: NowPlaying.shared.videoId,
                    eventEpoch: generation, rendererEpoch: self.apoloGeneration,
                    eventSelection: evidenceSelection, loadedSelection: self.apoloSelectionGeneration,
                    selectedGeneration: NowPlaying.shared.playbackGeneration
                ), let backend = self.apoloBackend else { return }
                // Diagnostic only: no URL is cached and no playback state is changed.
                if !isLiveRadio, NowPlaying.shared.playbackKind == .music {
                    let playing: Bool
                    if case .playing = backend.state { playing = true } else { playing = false }
                    let eligible = evidenceSelection != nil
                        && evidenceSelection == self.apoloSelectionGeneration
                        && evidenceSelection == NowPlaying.shared.playbackGeneration
                        && videoId != nil && self.playRequestSerial == evidenceSerial
                        && NowPlaying.shared.currentStreamURL == url.absoluteString
                        && playing && self.wantsPlayback && self.isBackendAlignedWithSelection
                        && self.pendingSeek == nil && self.sourceEvidenceSeeksInFlight == 0
                        && !self.apoloAudioInterruptionActive
                    if evidence.observe(eligible: eligible, seekEpoch: self.sourceEvidenceSeekEpoch,
                        commandEpoch: self.playbackCommandGeneration, position: backend.currentTime) {
                        Log.player.info("CONFIRMED_SOURCE_EVIDENCE gen=\(generation) serial=\(evidenceSerial) notAcousticProof")
                        if let entry = confirmedSourceEntry, entry.identity == videoId {
                            self.confirmedSourceHistory.record(entry, confirmed: true)
                        }
                    }
                } else {
                    evidence.reset()
                }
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
                switch backend.state {
                case .finished:
                    let decoderPosition = backend.currentTime
                    let mediaDuration = backend.duration
                    let publishedDuration = NowPlaying.shared.duration
                    let terminal = PlaybackEndEvidence.snapshot(
                        rawPosition: decoderPosition, mediaDuration: mediaDuration,
                        publishedDuration: publishedDuration,
                        observedPosition: self.apoloLastObservedPosition,
                        seekPending: self.pendingSeek != nil || self.sourceEvidenceSeeksInFlight > 0
                            || self.apoloAudioInterruptionActive
                    )
                    let early = terminal.classification == .materiallyEarly
                    let elapsedPlaying = firstObservedPlayingAt.map {
                        String(format: "%.3f", Date().timeIntervalSince($0))
                    } ?? "unconfirmed"
                    Log.player.warning(
                        "APOLO_BETA finished videoId=\(videoId ?? "nil") gen=\(generation) "
                            + "decoderPosition=\(String(format: "%.3f", decoderPosition)) "
                            + "mediaDuration=\(String(format: "%.3f", mediaDuration)) "
                            + "publishedDuration=\(String(format: "%.3f", publishedDuration)) "
                            + "elapsedPlaying=\(elapsedPlaying) early=\(early) evidence=\(terminal.classification.rawValue) "
                            + "desired=\(self.wantsPlayback)"
                    )
                    if isLiveRadio {
                        // A live station ending is a stream error, not an EOF
                        // that advances the user's music queue.
                        self.reportApoloFailure(url: url, videoId: videoId, generation: generation)
                    } else {
                        self.playState.send(.stopped)
                        NowPlaying.shared.stopped(videoId: videoId, isEof: true, terminal: terminal)
                    }
                    return
                case .failed(let message):
                    if isLiveRadio {
                        NowPlaying.shared.radioPlaybackStatus = .reconnecting
                        // Apolo itself owns three bounded reconnect attempts.
                        // Give those a grace window before reporting a failure.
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
                    Log.player.error("APOLO_BETA renderer error: \(message)")
                    self.reportApoloFailure(url: url, videoId: videoId, generation: generation)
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
                            Log.player.warning("APOLO_BETA radio continuous loading timeout; no alternate playback engine")
                            self.reportApoloFailure(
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
                        Log.player.warning("APOLO_BETA recovery loading timeout; no alternate playback engine")
                        self.reportApoloFailure(
                            url: url, videoId: videoId, generation: generation
                        )
                        return
                    }
                case .playing:
                    if !isLiveRadio, self.isBackendAlignedWithSelection,
                       self.apoloSelectionGeneration == NowPlaying.shared.playbackGeneration,
                       self.pendingSeek == nil {
                        let observed = backend.currentTime
                        if InterruptedPlaybackPosition.valid(observed, duration: NowPlaying.shared.duration) {
                            self.apoloLastObservedPosition = observed
                            NowPlaying.shared.confirmFailureResume(
                                for: videoId, generation: NowPlaying.shared.playbackGeneration,
                                observed: observed
                            )
                        }
                    }
                    finiteAudioWatchdog.reset()
                    liveRadioWatchdog.reset()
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
                        NowPlaying.shared.isPlaying = true
                    }
                case .paused:
                    finiteAudioWatchdog.reset()
                    liveRadioWatchdog.reset()
                    if isLiveRadio {
                        NowPlaying.shared.radioPlaybackStatus = .paused
                    }
                    if self.playState.value != .paused {
                        self.playState.send(.paused)
                        NowPlaying.shared.isPlaying = false
                    }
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
                            "APOLO_BETA idle timeout; no alternate playback engine"
                        )
                        self.reportApoloFailure(
                            url: url,
                            videoId: videoId,
                            generation: generation
                        )
                        return
                    }
                }
                if backend.duration.isFinite, backend.duration > 0, NowPlaying.shared.duration <= 0 {
                    NowPlaying.shared.duration = backend.duration
                }
            }
        }
    }

    private func finishApoloOnlyFailure(videoId: String?) {
        guard NowPlaying.shared.videoId == videoId else { return }
        if NowPlaying.shared.playbackKind != .radio, apoloIsActive,
           apoloSelectionGeneration == NowPlaying.shared.playbackGeneration,
           let position = InterruptedPlaybackPosition.capture(
               raw: apoloBackend?.currentTime, observed: apoloLastObservedPosition,
               aligned: isBackendAlignedWithSelection, seekPending: pendingSeek != nil,
               duration: NowPlaying.shared.duration
           ) {
            NowPlaying.shared.rememberInterruptedPlayback(
                position, for: videoId, generation: NowPlaying.shared.playbackGeneration
            )
        }
        if apoloIsActive, apoloSelectionGeneration == NowPlaying.shared.playbackGeneration {
            NowPlaying.shared.markAddonFailure(videoId: videoId)
        }
        let previousTracking = apoloTrackingTask
        deactivateApoloPlayback()
        pendingMetadata = nil
        pendingSeek = nil
        sharedState.withLock {
            $0.currentVideoId = nil
            $0.pendingVideoId = nil
        }
        NowPlaying.shared.activePlaybackEngine = "ApoloEngine (Experimental)"
        NowPlaying.shared.isPlaying = false
        playState.send(.stopped)
        let failureGeneration = apoloGeneration
        let failureSerial = playRequestSerial
        let selectionGeneration = NowPlaying.shared.playbackGeneration
        // Finish tracking before recovery; a newer selection owns its own state.
        Task { @MainActor [weak self] in
            await previousTracking?.value
            guard let self, self.apoloGeneration == failureGeneration,
                  self.playRequestSerial == failureSerial,
                  NowPlaying.shared.playbackGeneration == selectionGeneration,
                  NowPlaying.shared.videoId == videoId else { return }
            await PlaybackStateService.shared.stopTracking()
            guard self.apoloGeneration == failureGeneration,
                  self.playRequestSerial == failureSerial,
                  NowPlaying.shared.playbackGeneration == selectionGeneration,
                  NowPlaying.shared.videoId == videoId else { return }
            NowPlaying.shared.stopped(videoId: videoId, isEof: false)
        }
    }

    private func reportApoloFailure(url: URL, videoId: String?, generation: UInt64) {
        guard Self.ownsRendererEvent(
            active: apoloIsActive, cancelled: Task.isCancelled,
            eventID: videoId, selectedID: NowPlaying.shared.videoId,
            eventEpoch: generation, rendererEpoch: apoloGeneration,
            eventSelection: apoloSelectionGeneration, loadedSelection: apoloSelectionGeneration,
            selectedGeneration: NowPlaying.shared.playbackGeneration
        ) else { return }
        Log.player.error("APOLO_ONLY playback failed; no alternate engine")
        finishApoloOnlyFailure(videoId: videoId)
    }
}
