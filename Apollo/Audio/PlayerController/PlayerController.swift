//
//  PlayerController.swift
//  Apollo
//
//  Created by 686udjie on 28/06/2026.
//

import Foundation
import ApoloEngine
import Synchronization
import Libmpv
import MediaPlayer
import Combine
import AVFoundation
import UIKit
import Metal
import CallKit

// MARK: - DetectedCrop (parsed from mpv log)

struct DetectedCrop {
    let width: Int
    let height: Int
    let x: Int
    let y: Int
}

// MARK: - PlayerController

/// Mutable state shared between the mpv event-loop thread and the main actor.
/// Guarded by a single mutex; `String?` fields are read cross-thread, which is
/// the one thing a torn read can actually crash on.
/// A `@unchecked Sendable` box for non-Sendable handles (`OpaquePointer`, `Thread`)
/// whose access is serialized by `mpvAccessQueue` or written once and never read.
private final class SendableBox<Value>: @unchecked Sendable {
    let value: Value
    init(_ value: Value) { self.value = value }
}

private struct MPVSharedState: Sendable {
    var isRunning = false
    var currentVideoId: String?
    var pendingVideoId: String?
    var pendingGeneration: Int?
    var desiredPlaying = false
    var videoFlipAwaitingRestart = false
}

@MainActor
final class PlayerController {
    static let shared = PlayerController()

    nonisolated private let sharedState = Mutex(MPVSharedState())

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

    nonisolated private let mpvHandle = Mutex<SendableBox<OpaquePointer>?>(nil)
    /// Serial queue for all mpv property read/write calls
    let mpvAccessQueue = DispatchQueue(label: "com.686udjie.PlayerController.mpvAccess")

    nonisolated private let mpvThread = Mutex<SendableBox<Thread>?>(nil)

    private var lastDetectedCrop: String?
    private var detectedCropRepeatCount = 0
    var currentLoudnessDb: Double?
    var pendingURL: String?
    struct PendingMetadata {
        let title: String
        let artist: String?
        let videoId: String
        let artists: [YTArtist]
        let thumbnailUrl: String?
    }

    /// Deferred title/artwork metadata, applied when mpv actually starts the
    /// new file (FILE_LOADED) so the UI never shows a new title while the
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
    /// A phone or FaceTime call was active during the CURRENT interruption.
    /// iOS often never sends that interruption's end (build 1061: a FaceTime
    /// call left Apollo paused until a manual Play 14 minutes later).
    private var interruptionCallSeen = false
    /// Calls on the system (cellular, FaceTime, VoIP), read-only.
    private let callObserver = CXCallObserver()
    /// Kept alive: tells the player when a call ends, even in the background.
    private var callEndWatcher: CallEndWatcher?
    /// When the call observer saw the CURRENT interruption's call end; the
    /// automatic resume window counts from here.
    private var callEndedAt: TimeInterval?
    /// Watches an mpv fallback until it plays (see `FallbackProgressPolicy`).
    private var fallbackProgressWatch: Task<Void, Never>?
    private var thermalObserver: NSObjectProtocol?
    /// Loopback ports the proxy replaced. A paused song still holding one
    /// is reloaded on Play instead of failing its first read.
    private var staleProxyPorts: Set<UInt16> = []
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
    /// including mpv fallback. An unrelated new selection can still play.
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

    /// Video-mode state. Reads happen on the event loop thread from event handlers;
    /// writes happen on the main actor from `setVideoMode` / `loadFileReplacing`.
    /// Cross-thread access is serialized by the event loop reading these values
    /// synchronously before dispatching work to the main actor.
    var videoModeSwitchInFlight = false
    var loadedMuxedURL: String?
    var loadedVideoOnlyURL: String?
    var voWarmedVideoId: String?
    var muxedActive = false
    var muxedVideoId: String?
    var hasPresentedVideo = false
    var voInitDrawableSize: CGSize = .zero
    private var lastGeometryRefreshAt = Date.distantPast
    private var videoAttachTask: Task<Bool, Never>?
    private var videoAttachTaskId: String?

    var videoLayer: CAMetalLayer = {
        let layer = CAMetalLayer()
        layer.device = MTLCreateSystemDefaultDevice()
        layer.framebufferOnly = true
        layer.isOpaque = false
        layer.contentsScale = 1
        layer.contentsGravity = .resizeAspect
        layer.backgroundColor = UIColor.clear.cgColor
        let bounds = CGRect(x: 0, y: 0, width: 320, height: 180)
        layer.frame = bounds
        layer.drawableSize = CGSize(
            width: bounds.width * layer.contentsScale,
            height: bounds.height * layer.contentsScale
        )
        return layer
    }()

    let playState = CurrentValueSubject<State, Never>(.stopped)
    var pendingResumeAt: TimeInterval = 0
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
    /// Every explicit source load, not only queue-owned intents, receives a
    /// serial token. Older async operations cannot publish onto a new load.
    private var playRequestSerial: UInt64 = 0
    /// The selection that already used its one ApoloEngine retry after a
    /// loopback transport failure; a second failure goes to mpv, direct.
    private var apoloTransportRetry: (videoId: String?, selection: Int)?
    private var apoloMonitorTask: Task<Void, Never>?
    private var apoloTrackingTask: Task<Void, Never>?
    private var mpvTrackingTask: Task<Void, Never>?
    var isApoloActive: Bool { apoloIsActive }

    /// True only when the active backend (`mpv` or `Apolo`) is loaded with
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
        let rawPos: TimeInterval
        if apoloIsActive {
            rawPos = apoloBackend?.currentTime ?? 0
        } else {
            rawPos = withMpv { mpv in
                var val = Double(0)
                mpv_get_property(mpv, "time-pos", MPV_FORMAT_DOUBLE, &val)
                return val
            } ?? 0
        }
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
        if apoloIsActive { return max(apoloBackend?.duration ?? 0, NowPlaying.shared.duration) }
        return withMpv { mpv in
            var val = Double(0)
            mpv_get_property(mpv, "duration", MPV_FORMAT_DOUBLE, &val)
            return val
        } ?? 0
    }

    enum State: Equatable { case stopped, playing, paused }

    private init() {
        assertAudioSession()
        setupRemoteCommands()
        observeInterruptions()
        observeAudioSessionReset()
        observeCallEnds()
        observeThermalState()
        startMpv()
    }

    deinit {
        sharedState.withLock { $0.isRunning = false }
        mpvHandle.withLock { if let box = $0 { mpv_wakeup(box.value) } }
    }

    /// Radio titles come from whichever engine actually owns playback.
    /// Never read a stale mpv/Apolo ICY title from the preceding station.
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
        if apoloIsActive { return apoloBackend?.liveTitle }
        return withMpv { mpv -> String? in
            guard let cstr = mpv_get_property_string(mpv, "icy-title") else { return nil }
            defer { mpv_free(UnsafeMutableRawPointer(cstr)) }
            let value = String(cString: cstr)
            return value.isEmpty ? nil : value
        } ?? nil
    }

    nonisolated func withMpv<T: Sendable>(_ body: @escaping @Sendable (OpaquePointer) -> T) -> T? {
        var result: T?
        mpvHandle.withLock { box in
            guard let box else { return }
            result = body(box.value)
        }
        return result
    }

    // MARK: - Layer helper

    func clearVideoLayer() {
        guard let device = videoLayer.device,
              let queue = device.makeCommandQueue(),
              let commandBuffer = queue.makeCommandBuffer(),
              let drawable = videoLayer.nextDrawable() else { return }
        let descriptor = MTLRenderPassDescriptor()
        descriptor.colorAttachments[0].texture = drawable.texture
        descriptor.colorAttachments[0].loadAction = .clear
        descriptor.colorAttachments[0].clearColor = MTLClearColor(red: 0, green: 0, blue: 0, alpha: 0)
        if let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: descriptor) {
            encoder.endEncoding()
        }
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }

    @MainActor
    func applyPendingResumeIfNeeded() {
        guard pendingResumeAt > 0 else { return }
        let target = pendingResumeAt
        pendingResumeAt = 0
        seek(to: target)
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
            apoloRadioEnabled: SettingsStore.shared.apoloRadioBetaEnabled,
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
        bypassSponsorBlock: Bool = false
    ) async {
        if let intentGeneration,
           intentGeneration != NowPlaying.shared.playbackGeneration {
            Log.player.info(
                "PLAY_INTENT drop gen=\(intentGeneration) current=\(NowPlaying.shared.playbackGeneration) videoId=\(videoId ?? "nil")"
            )
            return
        }
        let candidateURL = URL(string: url)
        if let candidateURL,
           shouldSuppressDuplicateLiveRadioLoad(
               url: candidateURL,
               videoId: videoId,
               bypassApolo: bypassApolo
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
                "PLAYBACK_INTENT mpvFallback gen=\(currentSelectionGeneration) desired=\(wantsPlayback)"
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

        // The three Apolo beta routes are independent. Apollo still owns
        // queue, session and remote commands. Podcasts are finite/seekeable;
        // only the radio route uses Apolo.loadLive.
        let playbackKind = NowPlaying.shared.playbackKind
        let isLiveRadio = playbackKind == .radio
        if isLiveRadio {
            NowPlaying.shared.radioPlaybackStatus = .connecting
        }
        let useApolo: Bool
        switch playbackKind {
        case .radio: useApolo = SettingsStore.shared.apoloRadioBetaEnabled
        case .podcast: useApolo = SettingsStore.shared.apoloPodcastsBetaEnabled
        case .music: useApolo = SettingsStore.shared.apoloBetaEnabled
        }
        let scheme = url.scheme?.lowercased() ?? ""
        if !bypassApolo,
           useApolo,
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
        deactivateApoloPlayback()
        NowPlaying.shared.activePlaybackEngine = bypassApolo ? "MPVKit (Fallback)" : "MPVKit"

        let prevVideoId = sharedState.withLock { $0.currentVideoId }
        let isNewSong = prevVideoId != nil && videoId != prevVideoId

        // The source may have resolved AFTER the user pressed Pause.
        // Never reset desiredPlaying merely because mpv is loading.
        assertAudioSession()
        loadedMuxedURL = nil
        loadedVideoOnlyURL = nil
        voWarmedVideoId = nil
        muxedActive = false
        muxedVideoId = nil
        pendingResumeAt = 0
        pendingSeek = nil
        videoModeSwitchInFlight = false
        sharedState.withLock { $0.videoFlipAwaitingRestart = false }
        NowPlaying.shared.isVideoMode = false
        NowPlaying.shared.isVideoReady = false
        if hasPresentedVideo { clearVideoLayer() }
        let isReady = withMpv { _ in true } ?? false
        guard isReady else {
            Log.player.info("mpv not ready yet, parking URL for deferred load")
            pendingURL = url.absoluteString
            sharedState.withLock { $0.pendingVideoId = videoId }
            return
        }

        applyPlaybackSettings()
        setVideoCrop(.none)

        sharedState.withLock {
            $0.pendingVideoId = videoId
            $0.pendingGeneration = traceGeneration
        }
        // `startAt` lets an in-place quality upgrade resume at the same
        // position instead of restarting the track.
        var playbackStart = startAt > 0 ? startAt : skipStart
        if startAt == 0,
           let resume = NowPlaying.shared.takeResumePosition(for: videoId),
           resume > 5,
           resume < (duration ?? .greatestFiniteMagnitude) - 5 {
            playbackStart = resume
        }
        let loadStart = playbackStart > 0 ? Int(playbackStart.rounded(.up)) : 0
        let loadArguments = loadStart > 0
            ? ["loadfile", url.absoluteString, "replace", "-1", "start=\(loadStart)"]
            : ["loadfile", url.absoluteString, "replace"]
        Log.player.info(
            "TRANSITION play videoId=\(videoId ?? "nil") isNewSong=\(isNewSong) muxedActive=\(muxedActive) "
                + "source=\(Self.apoloSource(url))"
        )
        let holdForPauseOrInterruption = apoloAudioInterruptionActive || !wantsPlayback
        let cmdStart = PlaybackPerf.now()
        let cmdResult = withMpv { mpv -> Int32 in
            mpv_set_property_string(
                mpv, "pause", holdForPauseOrInterruption ? "yes" : "no"
            )
            return loadArguments.withUnsafeCArg { mpv_command(mpv, $0) }
        } ?? -1
        PlaybackPerf.step(
            generation: traceGeneration,
            "mpvLoadfileSent",
            videoId: videoId,
            stepMs: PlaybackPerf.elapsedMs(since: cmdStart),
            detail: "result=\(cmdResult) startAt=\(loadStart)"
        )
        if cmdResult != 0 {
            Log.player.error("mpv_command loadfile failed result=\(cmdResult)")
            sharedState.withLock { $0.pendingVideoId = nil }
            if let videoId {
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(300))
                    NowPlaying.shared.reportPlaybackFailure(videoId: videoId)
                }
            }
            return
        }
        let canStartAudio = !apoloAudioInterruptionActive
            && sharedState.withLock { $0.desiredPlaying }
        if apoloAudioInterruptionActive {
            interruptedPlaybackIdentity = (
                id: videoId, generation: NowPlaying.shared.playbackGeneration
            )
        }
        playState.send(canStartAudio ? .playing : .paused)
        NowPlaying.shared.isPlaying = canStartAudio
        pendingSeek = (playbackStart, Date().addingTimeInterval(1.0))
        NowPlaying.shared.currentTime = playbackStart
        NowPlaying.shared.duration = max(0, duration ?? 0)
        setNowPlayingMetadata()
        if startAt == 0, volumeOverride != nil {
            setVolumeOverride(nil)
        }
        let previousTracking = mpvTrackingTask
        mpvTrackingTask = Task { @MainActor [weak self] in
            await previousTracking?.value
            guard let self,
                  PlaybackIntentGuard.isLatest(
                      serial: requestSerial, latestSerial: self.playRequestSerial
                  ) else { return }
            if isNewSong {
                await PlaybackStateService.shared.stopTracking()
            }
            guard PlaybackIntentGuard.isLatest(
                      serial: requestSerial, latestSerial: self.playRequestSerial
                  ),
                  let videoId else { return }
            await PlaybackStateService.shared.startTracking(
                videoId: videoId, initialPosition: playbackStart
            )
        }
    }

    func seek(to time: TimeInterval) {
        // A live station is nonseekable, regardless of MPV or Apolo route.
        guard NowPlaying.shared.playbackKind != .radio else { return }
        pendingSeek = (time, Date().addingTimeInterval(1.5))
        NowPlaying.shared.currentTime = time
        if apoloIsActive {
            let generation = apoloGeneration
            Task { @MainActor [weak self] in
                guard let self, self.apoloIsActive,
                      self.apoloGeneration == generation else { return }
                await self.apoloBackend?.seek(to: time)
                self.updateNowPlayingProgress()
            }
            return
        }
        withMpv { mpv in
            var val = time
            let result = mpv_set_property(mpv, "time-pos", MPV_FORMAT_DOUBLE, &val)
            if result < 0 { Log.player.error("seek failed: mpv error \(result)") }
        }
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
                if apoloIsActive {
                    apoloBackend?.pause()
                } else {
                    withMpv { mpv in
                        var flag: Int32 = 1
                        mpv_set_property(mpv, "pause", MPV_FORMAT_FLAG, &flag)
                    }
                }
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
            if paused {
                apoloBackend?.pause()
            } else if !reloadIfOnStaleProxyPort() {
                apoloBackend?.play()
            }
        } else {
            withMpv { mpv in
                var flag: Int32 = paused ? 1 : 0
                mpv_set_property(mpv, "pause", MPV_FORMAT_FLAG, &flag)
            }
        }
        playState.send(paused ? .paused : .playing)
        NowPlaying.shared.isPlaying = !paused
        if !paused { traceRecovery("uiPlaying.notAudioConfirmed") }
        if NowPlaying.shared.playbackKind == .radio {
            NowPlaying.shared.radioPlaybackStatus = paused
                ? .paused : (apoloIsActive ? .connecting : .live)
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
        // Apolo -> mpv fallback from starting after this explicit Pause.
        setPaused(shouldPause, forceBackendCommand: np.isResolvingNext && shouldPause)
    }

    func setVolumeOverride(_ value: Double?) {
        volumeOverride = value
        applyPlayerVolume()
    }

    func applyPlayerVolume() {
        let vol = volumeOverride ?? SettingsStore.shared.playerVolume
        if apoloIsActive {
            apoloBackend?.volume = Float(max(0, min(1, vol)))
            return
        }
        withMpv { mpv in
            var val = Double(vol * 100)
            mpv_set_property(mpv, "volume", MPV_FORMAT_DOUBLE, &val)
        }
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
        if apoloIsActive {
            // Beta intentionally uses Apolo's default flat DSP. The existing
            // mpv ten-band EQ cannot be mapped one-to-one to Apolo's five bands.
            applyPlayerVolume()
            return
        }
        let settings = SettingsStore.shared
        let loudness = currentLoudnessDb
        let eqEnabled = settings.equalizerEnabled
        let eqGains = settings.equalizerGains
        let gapless = settings.gaplessPlayback
        let norm = settings.audioNormalization

        let chain: String = {
            var filters: [String] = []
            if eqEnabled {
                let entries = zip(equalizerFrequencies, eqGains)
                    .map { "entry(\(Self.fmt($0.0)),\(Self.fmt($0.1)))" }
                    .joined(separator: ";")
                if !entries.isEmpty {
                    filters.append("firequalizer=gain_entry=\"\(entries)\"")
                }
            }
            if norm, let loudness, loudness.isFinite {
                let gain = max(-12, min(12, -14 - loudness))
                filters.append("volume=\(Self.fmt(gain))dB")
            }
            return filters.joined(separator: ",")
        }()

        withMpv { mpv in
            mpv_set_property_string(mpv, "gapless-audio", gapless ? "yes" : "no")
            let result = mpv_set_property_string(mpv, "af", chain.isEmpty ? "" : chain)
            if result < 0 { Log.player.error("Failed to set af chain '\(chain)': mpv error \(result)") }
        }
        applyPlayerVolume()
    }

    private static func fmt(_ value: Double) -> String {
        String(format: "%.4f", value)
    }
}

// MARK: - mpv lifecycle & event loop

extension PlayerController {
    fileprivate func startMpv() {
        mpvAccessQueue.async { [weak self] in
            guard let self else { return }
            guard let mpv = mpv_create() else {
                Log.player.error("mpv_create failed")
                return
            }

            _ = setenv("MVK_CONFIG_LOG_LEVEL", "1", 1)

            mpv_request_log_messages(mpv, "warn")
            Self.applyMpvStartupOptions(mpv)

            Log.player.info("mpv initializing...")
            let initResult = mpv_initialize(mpv)
            guard initResult >= 0 else {
                let errStr = String(cString: mpv_error_string(initResult))
                Log.player.error("mpv_initialize failed: \(initResult) (\(errStr))")
                mpv_destroy(mpv)
                return
            }
            Log.player.info("mpv initialized successfully")

            Self.applyPostInitProperties(mpv)
            Self.applyObservedProperties(mpv)

            mpvHandle.withLock { $0 = SendableBox(mpv) }
            Log.player.info("mpv handle published — event loop starting")

            Task { @MainActor [weak self] in
                guard let self else { return }
                self.applyPlaybackSettings()
                if let url = self.pendingURL {
                    self.pendingURL = nil
                    Log.player.info("mpv ready: loading deferred URL \(LogRedaction.url(url))")
                    _ = self.withMpv { mpv in
                        mpv_set_property_string(mpv, "pause", "no")
                        return ["loadfile", url, "replace"].withUnsafeCArg { mpv_command(mpv, $0) }
                    }
                }
            }

            let thread = Thread { [weak self] in
                guard let self else { return }
                self.sharedState.withLock { $0.isRunning = true }
                self.eventLoop(mpv)
            }
            mpvThread.withLock { $0 = SendableBox(thread) }
            thread.name = "com.686udjie.PlayerController.eventLoop"
            thread.start()
        }
    }

    nonisolated private static func applyMpvStartupOptions(_ mpv: OpaquePointer) {
        mpv_set_option_string(mpv, "vo", "null")
        mpv_set_option_string(mpv, "vid", "no")
        mpv_set_option_string(mpv, "force-window", "no")
        mpv_set_option_string(mpv, "msg-level", "all=error")

        #if targetEnvironment(simulator)
        mpv_set_option_string(mpv, "hwdec", "no")
        mpv_set_option_string(mpv, "audio-exclusive", "no")
        #else
        mpv_set_option_string(mpv, "hwdec", "videotoolbox")
        mpv_set_option_string(mpv, "audio-exclusive", "yes")
        #endif

        mpv_set_option_string(mpv, "keep-open", "no")
        mpv_set_option_string(mpv, "cache", "yes")
        mpv_set_option_string(mpv, "cache-secs", "120")
        mpv_set_option_string(mpv, "demuxer-max-bytes", "200M")
        mpv_set_option_string(mpv, "gapless-audio", "yes")
    }

    nonisolated private static func applyPostInitProperties(_ mpv: OpaquePointer) {
        if let caPath = Bundle.main.path(forResource: "cacert", ofType: "pem") {
            mpv_set_property_string(mpv, "tls-ca-file", caPath)
            Log.player.info("mpv tls-ca-file set: \(caPath)")
        } else {
            Log.player.warning("mpv cacert.pem not found in main bundle")
        }
        let userAgent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15" +
            " (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"
        mpv_set_property_string(mpv, "user-agent", userAgent)
        mpv_set_property_string(mpv, "video-unscaled", "no")
        mpv_set_property_string(mpv, "keepaspect", "no")
    }

    nonisolated private static func applyObservedProperties(_ mpv: OpaquePointer) {
        mpv_observe_property(mpv, 0, "duration", MPV_FORMAT_DOUBLE)
        mpv_observe_property(mpv, 1, "video-params/w", MPV_FORMAT_INT64)
        mpv_observe_property(mpv, 2, "video-out-params", MPV_FORMAT_NODE)
    }

    nonisolated fileprivate func eventLoop(_ mpv: OpaquePointer) {
        while sharedState.withLock({ $0.isRunning }) {
            guard let event = mpv_wait_event(mpv, 0.2) else { continue }
            switch event.pointee.event_id {
            case MPV_EVENT_NONE:
                break
            case MPV_EVENT_LOG_MESSAGE:
                handleLogMessage(event)
            case MPV_EVENT_FILE_LOADED:
                handleFileLoaded(mpv)
            case MPV_EVENT_PROPERTY_CHANGE:
                handlePropertyChange(event)
            case MPV_EVENT_START_FILE:
                Log.player.debug("TRANSITION START_FILE")
            case MPV_EVENT_END_FILE:
                handleEndFile(event)
            case MPV_EVENT_VIDEO_RECONFIG:
                handleVideoReconfig()
            case MPV_EVENT_PLAYBACK_RESTART:
                handlePlaybackRestart()
            default:
                break
            }
        }
        mpvHandle.withLock { $0 = nil }
        mpv_destroy(mpv)
    }

    nonisolated private func handleLogMessage(_ event: UnsafeMutablePointer<mpv_event>) {
        if let prop = event.pointee.data?.load(as: mpv_event_log_message.self),
           let textPtr = prop.text {
            let text = String(cString: textPtr)
            let prefix = prop.prefix.map { String(cString: $0) } ?? ""
            let level = prop.level.map { String(cString: $0) } ?? ""
            let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmed.isEmpty {
                if trimmed.range(of: "primitive restart", options: .caseInsensitive) != nil { return }
                Log.mpv.debug("[\(prefix)] [\(level)] \(trimmed)")
                if let crop = detectedCrop(from: trimmed) {
                    Task { @MainActor in self.applyDetectedCrop(crop) }
                }
            }
        }
    }

    nonisolated private func handleFileLoaded(_ mpv: OpaquePointer) {
        var pauseFlag = Int32(1)
        mpv_get_property(mpv, "pause", MPV_FORMAT_FLAG, &pauseFlag)
        if pauseFlag != 0, sharedState.withLock({ $0.desiredPlaying }) {
            var unpause = Int32(0)
            mpv_set_property(mpv, "pause", MPV_FORMAT_FLAG, &unpause)
            mpv_get_property(mpv, "pause", MPV_FORMAT_FLAG, &pauseFlag)
        }
        let actuallyPlaying = pauseFlag == 0
        let (pendingVideoId, pendingGeneration) = self.sharedState.withLock {
            ($0.pendingVideoId, $0.pendingGeneration)
        }
        PlaybackPerf.firstAudio(
            generation: pendingGeneration,
            backend: "mpv",
            videoId: pendingVideoId,
            detail: "playing=\(actuallyPlaying)"
        )
        Task { @MainActor [weak self] in
            guard let self, !self.apoloIsActive else { return }
            if let meta = self.pendingMetadata {
                self.pendingMetadata = nil
                NowPlaying.shared.update(
                    title: meta.title,
                    artist: meta.artist,
                    videoId: meta.videoId,
                    artists: meta.artists,
                    thumbnailUrl: meta.thumbnailUrl,
                    preserveMissingArtist: true
                )
            }
            Log.player.debug("TRANSITION FILE_LOADED videoId=\(pendingVideoId ?? "nil") playing=\(actuallyPlaying)")
            self.playState.send(actuallyPlaying ? .playing : .paused)
            NowPlaying.shared.isPlaying = actuallyPlaying
            if NowPlaying.shared.playbackKind == .radio {
                NowPlaying.shared.radioPlaybackStatus = actuallyPlaying ? .live : .paused
            }
            self.sharedState.withLock { $0.currentVideoId = pendingVideoId }
            self.sharedState.withLock { $0.pendingVideoId = nil }
            if self.pendingSeek == nil {
                let expectedStart = self.pendingResumeAt > 0 ? self.pendingResumeAt : 0
                self.pendingSeek = (expectedStart, Date().addingTimeInterval(1.0))
            }
            self.assertAudioSession()
            self.setNowPlayingMetadata()
            self.applyPendingResumeIfNeeded()
            let checkId = pendingVideoId
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard self.sharedState.withLock({ $0.currentVideoId }) == checkId else { return }
                self.updateNowPlayingArtwork()
                self.updateNowPlayingProgress()
            }
        }
    }

    nonisolated private func handlePropertyChange(_ event: UnsafeMutablePointer<mpv_event>) {
        guard let prop = event.pointee.data?.load(as: mpv_event_property.self),
              let namePtr = prop.name else { return }
        let name = String(cString: namePtr)

        if name == "duration", prop.format == MPV_FORMAT_DOUBLE {
            let newDur: Double = prop.data?.load(as: Double.self) ?? 0
            if newDur > 0 {
                Task { @MainActor in
                    guard !self.apoloIsActive, self.isBackendAlignedWithSelection else { return }
                    NowPlaying.shared.duration = newDur
                    // mpv can emit several duration updates as a stream
                    // settles; coalesce the (expensive) metadata rebuild.
                    self.scheduleNowPlayingMetadata()
                }
            }
        } else if name == "video-params/w", prop.format == MPV_FORMAT_INT64 {
            let width: Int64 = prop.data?.load(as: Int64.self) ?? 0
            if width > 0 {
                Task { @MainActor in
                    let ok = self.muxedActive && NowPlaying.shared.videoId == self.muxedVideoId
                    guard ok else { return }
                    if self.hasPresentedVideo { self.clearVideoLayer() }
                    // Only the flip owns the mount; background prerender must
                    // never pop the UI (ready is still recorded below).
                    if self.videoModeSwitchInFlight { NowPlaying.shared.isVideoMode = true }
                    self.hasPresentedVideo = true
                }
            }
        } else if name == "video-out-params", prop.format == MPV_FORMAT_NODE {
            Task { @MainActor in
                let ok = self.muxedActive && NowPlaying.shared.videoId == self.muxedVideoId
                guard ok else { return }
                if self.videoModeSwitchInFlight { NowPlaying.shared.isVideoMode = true }
                NowPlaying.shared.isVideoReady = true
                self.hasPresentedVideo = true
            }
        }
    }

    nonisolated private func handleVideoReconfig() {
        Task { @MainActor in
            let ok = self.muxedActive && NowPlaying.shared.videoId == self.muxedVideoId
            guard ok else { return }
            if self.videoModeSwitchInFlight { NowPlaying.shared.isVideoMode = true }
            NowPlaying.shared.isVideoReady = true
            self.hasPresentedVideo = true
        }
    }

    nonisolated private func handlePlaybackRestart() {
        let flipPending = self.sharedState.withLock { $0.videoFlipAwaitingRestart }
        Task { @MainActor in
            guard flipPending else { return }
            let ok = self.muxedActive && NowPlaying.shared.videoId == self.muxedVideoId
            self.sharedState.withLock { $0.videoFlipAwaitingRestart = false }
            guard ok else { return }
            if self.videoModeSwitchInFlight { NowPlaying.shared.isVideoMode = true }
            NowPlaying.shared.isVideoReady = true
            self.hasPresentedVideo = true
        }
    }

    nonisolated private func handleEndFile(_ event: UnsafeMutablePointer<mpv_event>) {
        guard let data = event.pointee.data else { return }
        let endFile = data.load(as: mpv_event_end_file.self)
        let reason = endFile.reason
        let isEof = reason == MPV_END_FILE_REASON_EOF
        let isError = reason == MPV_END_FILE_REASON_ERROR
        let stoppedVideoId = self.sharedState.withLock { $0.currentVideoId }
        Task { @MainActor [weak self] in
            guard let self, !self.apoloIsActive else { return }
            let videoId = stoppedVideoId
            Log.player.debug(
                "TRANSITION END_FILE reason=\(reason.rawValue) isEof=\(isEof) isError=\(isError) stoppedVideoId=\(videoId ?? "nil")"
            )
            if isError, videoId != nil {
                Task { await PlaybackStateService.shared.stopTracking() }
            }
            if isEof {
                self.playState.send(.stopped)
                NowPlaying.shared.stopped(videoId: videoId, isEof: true)
            } else if isError {
                self.sharedState.withLock { $0.currentVideoId = nil }
                self.playState.send(.stopped)
                NowPlaying.shared.stopped(videoId: videoId, isEof: false)
            } else {
                Log.player.debug("END_FILE non-EOF ignored for auto-advance")
            }
        }
    }
}

// MARK: - Video mode

extension PlayerController {
    func setVideoMode() {
        guard !SettingsStore.shared.apoloBetaEnabled, !apoloIsActive else { return }
        // No real video (e.g. art-track): stay in the big player, do nothing.
        guard NowPlaying.shared.hasVideo else { return }
        guard let videoId = NowPlaying.shared.videoId else { return }
        if muxedActive {
            NowPlaying.shared.isVideoMode = true
            NowPlaying.shared.isVideoReady = true
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard NowPlaying.shared.videoId == videoId,
                      NowPlaying.shared.isVideoMode else { return }
                guard self.videoLayerDrifted() else { return }
                NowPlaying.shared.isVideoReady = false
                self.setVideoTrack()
                try? await Task.sleep(nanoseconds: 4_000_000_000)
                guard NowPlaying.shared.videoId == videoId,
                      NowPlaying.shared.isVideoMode,
                      !NowPlaying.shared.isVideoReady else { return }
                NowPlaying.shared.isVideoReady = true
            }
            return
        }
        guard !videoModeSwitchInFlight else { return }
        videoModeSwitchInFlight = true
        NowPlaying.shared.isVideoMode = true
        NowPlaying.shared.isVideoReady = false
        Task {
            defer { videoModeSwitchInFlight = false }
            if loadedVideoOnlyURL != nil {
                try? await Task.sleep(nanoseconds: 100_000_000)
                guard NowPlaying.shared.videoId == videoId else { return }
            }
            do {
                guard await ensureVideoAttached(videoId: videoId) else {
                    throw StreamError.noSuitableFormat
                }
                guard NowPlaying.shared.videoId == videoId, NowPlaying.shared.isVideoMode else { return }
                try? await Task.sleep(nanoseconds: 250_000_000)
                guard NowPlaying.shared.videoId == videoId, NowPlaying.shared.isVideoMode else { return }
                Log.player.debug("TRANSITION video flipped videoId=\(videoId)")
                NowPlaying.shared.isVideoReady = true
                return
            } catch {
                Log.player.debug("video attach failed, falling back to EDL replace: \(error)")
            }
            do {
                sharedState.withLock { $0.videoFlipAwaitingRestart = false }
                let resumeAt = currentTime
                let url: String
                if let loaded = loadedMuxedURL {
                    url = loaded
                } else {
                    url = try await PlaybackManager.shared.resolveMuxedURL(videoId: videoId)
                    guard NowPlaying.shared.videoId == videoId else { return }
                    loadedMuxedURL = url
                }
                guard NowPlaying.shared.videoId == videoId else { return }
                setVideoTrack()
                Log.player.debug("TRANSITION entering video mode videoId=\(videoId) url=\(LogRedaction.url(url))")
                muxedVideoId = videoId
                sharedState.withLock { $0.pendingVideoId = videoId }
                loadFileReplacing(url, startAt: resumeAt)
                muxedActive = true
            } catch {
                Log.player.error("setVideoMode failed: \(error)")
                NowPlaying.shared.isVideoMode = false
                NowPlaying.shared.isVideoReady = false
            }
        }
    }

    func ensureVideoAttached(videoId: String) async -> Bool {
        if muxedActive, muxedVideoId == videoId { return true }
        if let task = videoAttachTask, videoAttachTaskId == videoId {
            return await task.value
        }
        let task = Task<Bool, Never> { [weak self] in
            guard let self else { return false }
            return await self.attachVideoTrack(videoId: videoId)
        }
        videoAttachTask = task
        videoAttachTaskId = videoId
        let result = await task.value
        if videoAttachTaskId == videoId {
            videoAttachTask = nil
            videoAttachTaskId = nil
        }
        return result
    }

    private func attachVideoTrack(videoId: String) async -> Bool {
        do {
            // Already initialized at the right size by preload? Don't churn.
            if voWarmedVideoId != videoId || videoLayerDrifted() {
                setVideoTrack()
            }
            let videoURL: String
            if let preloaded = loadedVideoOnlyURL {
                videoURL = preloaded
            } else {
                videoURL = try await PlaybackManager.shared.resolveVideoOnlyURL(videoId: videoId)
                guard NowPlaying.shared.videoId == videoId else { return false }
                loadedVideoOnlyURL = videoURL
            }
            guard NowPlaying.shared.videoId == videoId else { return false }
            let addResult = withMpv { mpv in
                ["video-add", videoURL, "select"].withUnsafeCArg { mpv_command(mpv, $0) }
            } ?? -1
            guard addResult == 0 else { throw StreamError.noSuitableFormat }
            guard await waitForVideoTrack(videoId: videoId) else { throw StreamError.noSuitableFormat }
            guard NowPlaying.shared.videoId == videoId else { return false }
            muxedVideoId = videoId
            muxedActive = true
            voInitDrawableSize = videoLayer.drawableSize
            // video-add starts at 0 while audio is live — seek both to now.
            let syncAt = currentTime
            sharedState.withLock { $0.videoFlipAwaitingRestart = true }
            let seekResult = withMpv { mpv in
                ["seek", String(syncAt), "absolute"].withUnsafeCArg { mpv_command(mpv, $0) }
            } ?? -1
            guard seekResult == 0 else {
                sharedState.withLock { $0.videoFlipAwaitingRestart = false }
                throw StreamError.noSuitableFormat
            }
            _ = await waitForFlipRestart(videoId: videoId)
            guard NowPlaying.shared.videoId == videoId else { return false }
            sharedState.withLock { $0.videoFlipAwaitingRestart = false }
            return true
        } catch {
            sharedState.withLock { $0.videoFlipAwaitingRestart = false }
            Log.player.debug("video attach failed videoId=\(videoId): \(error)")
            return false
        }
    }

    private func waitForVideoTrack(videoId: String) async -> Bool {
        for _ in 0..<60 {
            guard NowPlaying.shared.videoId == videoId else { return false }
            let width: Int64 = withMpv { mpv in
                var w = Int64(0)
                mpv_get_property(mpv, "video-params/w", MPV_FORMAT_INT64, &w)
                return w
            } ?? 0
            if width > 0 { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    private func waitForFlipRestart(videoId: String) async -> Bool {
        for _ in 0..<50 {
            guard NowPlaying.shared.videoId == videoId else { return false }
            if !sharedState.withLock({ $0.videoFlipAwaitingRestart }) { return true }
            try? await Task.sleep(nanoseconds: 100_000_000)
        }
        return false
    }

    func preloadVideoURL() {
        guard let videoId = NowPlaying.shared.videoId else { return }
        guard !isVideoPrerendered(videoId: videoId) else { return }
        Task {
            if loadedVideoOnlyURL == nil {
                do {
                    let url = try await PlaybackManager.shared.resolveVideoOnlyURL(videoId: videoId)
                    guard NowPlaying.shared.videoId == videoId, loadedVideoOnlyURL == nil else { return }
                    loadedVideoOnlyURL = url
                } catch {
                    Log.player.error("Video preload failed: \(error)")
                    return
                }
            }
        }
    }

    private func isVideoPrerendered(videoId: String) -> Bool {
        loadedVideoOnlyURL != nil && voWarmedVideoId == videoId
            && muxedActive && muxedVideoId == videoId
    }

    func handleVideoStreamFailure() {
        guard muxedActive || videoModeSwitchInFlight else { return }
        loadedMuxedURL = nil
        loadedVideoOnlyURL = nil
        voWarmedVideoId = nil
        muxedActive = false
        muxedVideoId = nil
        videoModeSwitchInFlight = false
        sharedState.withLock { $0.videoFlipAwaitingRestart = false }
        NowPlaying.shared.isVideoMode = false
        NowPlaying.shared.isVideoReady = false
    }

    private func setVideoTrack() {
        lastDetectedCrop = nil
        detectedCropRepeatCount = 0
        if videoLayer.superlayer == nil {
            presizeVideoLayerForExpectedFrame()
        }
        voInitDrawableSize = videoLayer.drawableSize
        let wid: Int64 = unsafeBitCast(videoLayer, to: Int64.self)
        withMpv { mpv in
            mpv_set_property_string(mpv, "vo", "null")
            mpv_set_property_string(mpv, "vo", "gpu-next")
            mpv_set_property_string(mpv, "gpu-api", "vulkan")
            mpv_set_property_string(mpv, "gpu-context", "moltenvk")
            var widCopy = wid
            mpv_set_property(mpv, "wid", MPV_FORMAT_INT64, &widCopy)
            mpv_set_property_string(mpv, "vid", "auto")
        }
        setVideoCrop(.none)
    }

    private func presizeVideoLayerForExpectedFrame() {
        let windows = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap { $0.windows }
        guard let window = windows.first(where: { $0.isKeyWindow }) ?? windows.first else { return }
        let width = window.bounds.width - 64
        guard width > 0 else { return }
        let height = width * 9 / 16
        let scale = window.screen.nativeScale > 0 ? window.screen.nativeScale : 3
        videoLayer.frame = CGRect(x: 0, y: 0, width: width, height: height)
        videoLayer.contentsScale = scale
        videoLayer.drawableSize = CGSize(width: (width * scale).rounded(), height: (height * scale).rounded())
    }

    func videoLayerDrifted() -> Bool {
        let baseline = voInitDrawableSize
        guard baseline.width > 0, baseline.height > 0 else { return false }
        let current = videoLayer.drawableSize
        return abs(current.width - baseline.width) > 2 || abs(current.height - baseline.height) > 2
    }

    func refreshVideoGeometryIfNeeded() {
        guard muxedActive || hasPresentedVideo else { return }
        guard videoLayerDrifted() else { return }
        guard Date().timeIntervalSince(lastGeometryRefreshAt) > 0.5 else { return }
        lastGeometryRefreshAt = Date()
        Log.player.debug("TRANSITION video VO restart for geometry")
        setVideoTrack()
    }

    nonisolated private func detectedCrop(from log: String) -> DetectedCrop? {
        guard let marker = log.range(of: "crop=") else { return nil }
        let values = log[marker.upperBound...]
            .split(whereSeparator: { $0 == Character(":") || $0 == Character(" ") || $0 == Character("\n") })
            .prefix(4)
            .compactMap { Int($0) }
        guard values.count == 4 else { return nil }
        return DetectedCrop(width: values[0], height: values[1], x: values[2], y: values[3])
    }

    private func applyDetectedCrop(_ crop: DetectedCrop) {
        guard crop.width > 0, crop.height > 0 else { return }
        let signature = "\(crop.width)x\(crop.height)+\(crop.x)+\(crop.y)"
        if lastDetectedCrop == signature {
            detectedCropRepeatCount += 1
        } else {
            lastDetectedCrop = signature
            detectedCropRepeatCount = 1
        }
        guard detectedCropRepeatCount >= 2 else { return }
        _ = withMpv { mpv in
            mpv_set_property_string(mpv, "video-crop", signature)
        }
    }

    enum VideoCropMode { case none, square }

    private struct VideoDims: Sendable {
        var width: Int64
        var height: Int64
        var hasVid: Bool
    }

    private func setVideoCrop(_ mode: VideoCropMode) {
        switch mode {
        case .none:
            _ = withMpv { mpv in
                mpv_set_property_string(mpv, "video-crop", "")
            }
        case .square:
            let dims: VideoDims = withMpv { mpv in
                var w = Int64(0), h = Int64(0)
                mpv_get_property(mpv, "video-params/w", MPV_FORMAT_INT64, &w)
                mpv_get_property(mpv, "video-params/h", MPV_FORMAT_INT64, &h)
                var vid: UnsafeMutablePointer<CChar>?
                defer { if let vid { mpv_free(vid) } }
                let hasVid = mpv_get_property(mpv, "vid", MPV_FORMAT_STRING, &vid) == 0
                    && vid.map { String(cString: $0) != "no" } ?? false
                return VideoDims(width: w, height: h, hasVid: hasVid)
            } ?? VideoDims(width: 0, height: 0, hasVid: false)
            if dims.width > 0, dims.height > 0 {
                let side = min(dims.width, dims.height)
                _ = withMpv { mpv in
                    mpv_set_property_string(mpv, "video-crop", "\(side)x\(side)")
                }
            } else if dims.hasVid {
                Task { @MainActor in
                    try? await Task.sleep(nanoseconds: 100_000_000)
                    self.setVideoCrop(.square)
                }
            }
        }
    }

    private func loadFileReplacing(_ url: String, startAt: TimeInterval = 0) {
        pendingResumeAt = startAt
        Log.player.debug("TRANSITION loadFileReplacing startAt=\(startAt) url=\(LogRedaction.url(url))")
        withMpv { mpv in
            let args = ["loadfile", url, "replace"]
            _ = args.withUnsafeCArg { mpv_command(mpv, $0) }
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
        isAtmos: Bool = false
    ) async {
        guard apoloIsActive, let backend = apoloBackend else { return }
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
        interruptionCallSeen = false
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
            interruptionCallSeen = callObserver.calls.contains { !$0.hasEnded }
            callEndedAt = nil
            traceRecovery("legacyBegan")
            logAudioSessionState(reason: "interruptionBegan")
            // The call can register a moment after the interruption starts.
            let callCheckID = recoveryID
            Task { @MainActor [weak self] in
                try? await Task.sleep(for: .milliseconds(1500))
                guard let self, self.apoloAudioInterruptionActive,
                      self.recoveryID == callCheckID else { return }
                if self.callObserver.calls.contains(where: { !$0.hasEnded }) {
                    self.interruptionCallSeen = true
                }
                self.traceRecovery("callCheck.seen=\(self.interruptionCallSeen)")
            }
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
            interruptionCallSeen = false
            callEndedAt = nil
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
            Task { @MainActor [weak self] in
                if let change = await LocalAudioProxy.shared.noteLifecycle("interruptionEnded") {
                    self?.noteProxyRebind(change)
                }
            }
            let interruptedIdentity = interruptedPlaybackIdentity
            Task { @MainActor in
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
        Task { @MainActor [weak self] in self?.logAudioSessionState(reason: "routeChange\(reason.rawValue)") }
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
        let liveDur: Double = !aligned ? 0 : (apoloIsActive
            ? (apoloBackend?.duration ?? 0)
            : (withMpv { mpv in
                var val = Double(0)
                mpv_get_property(mpv, "duration", MPV_FORMAT_DOUBLE, &val)
                return val
            } ?? 0))
        let duration = liveDur > 0 ? liveDur : np.duration
        if !isLiveRadio, aligned, duration > 0 { np.duration = duration }

        let livePos: Double = !aligned ? 0 : (apoloIsActive
            ? (apoloBackend?.currentTime ?? 0)
            : (withMpv { mpv in
                var val = Double(0)
                mpv_get_property(mpv, "time-pos", MPV_FORMAT_DOUBLE, &val)
                return val
            } ?? 0))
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
            info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = 0
            info[MPNowPlayingInfoPropertyPlaybackRate] = 0
            info[MPNowPlayingInfoPropertyPlaybackQueueIndex] = np.queueIndex
            info[MPNowPlayingInfoPropertyPlaybackQueueCount] = np.queueSongs.count
            nowPlayingInfo = info
            MPNowPlayingInfoCenter.default().nowPlayingInfo = info
            MPNowPlayingInfoCenter.default().playbackState = np.isPlaying ? .playing : .paused
            return
        }
        let props: (dur: Double, pos: Double)? = apoloIsActive
            ? (max(apoloBackend?.duration ?? 0, np.duration),
               apoloBackend?.currentTime ?? 0)
            : withMpv { mpv in
                var dur = Double(0)
                mpv_get_property(mpv, "duration", MPV_FORMAT_DOUBLE, &dur)
                var pos = Double(0)
                mpv_get_property(mpv, "time-pos", MPV_FORMAT_DOUBLE, &pos)
                return (dur, pos)
            }
        guard var props else { return }
        guard props.dur > 0 else { return }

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

        // No UI shows Stop; it is handled (as Pause) and logged so a device
        // log shows every command iOS sends, e.g. when an AirPod comes out
        // (build 1062: Apple Music paused, Apollo received nothing).
        center.stopCommand.removeTarget(nil)
        center.stopCommand.isEnabled = true
        center.stopCommand.addTarget { [weak self] _ in
            Log.player.info("REMOTE_COMMAND stop fired")
            Task { @MainActor [weak self] in self?.setPaused(true) }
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
            Task { await LocalAudioProxy.shared.noteLifecycle("background") }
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
            // iOS may have reclaimed the loopback socket while suspended:
            // check it (and replace it) before the next song needs it.
            Task { @MainActor [weak self] in
                if let change = await LocalAudioProxy.shared.noteLifecycle("foreground") {
                    self?.noteProxyRebind(change)
                }
            }
            Task { @MainActor [weak self] in
                guard let self else { return }
                self.traceRecovery("appForeground")
                self.assertAudioSession(reason: "willEnterForeground")
                self.updateNowPlayingProgress()
                self.logAudioSessionState(reason: "foreground")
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
                self.resumeAfterCallIfSafe(trigger: "appActive")
                self.retryDeferredAudioSessionResume(reason: "didBecomeActive")
                NowPlaying.shared.refreshRadioMetadataForCurrentStation()
            }
        }
    }
}

extension Array where Element == String {
    func withUnsafeCArg<T>(_ body: (UnsafeMutablePointer<UnsafePointer<CChar>?>?) -> T) -> T {
        let cstrings = map { strdup($0) }
        defer { cstrings.forEach { free($0) } }
        var ptrs = cstrings.map { UnsafePointer($0) } + [nil]
        return ptrs.withUnsafeMutableBufferPointer { buf in
            body(buf.baseAddress)
        }
    }
}

// MARK: - Call ends, proxy rebinds and audio-session diagnostics

/// Tells the player when a call (cellular, FaceTime, VoIP) ends.
private final class CallEndWatcher: NSObject, CXCallObserverDelegate {
    private let onCallEnded: @Sendable () -> Void

    init(onCallEnded: @escaping @Sendable () -> Void) {
        self.onCallEnded = onCallEnded
    }

    func callObserver(_ callObserver: CXCallObserver, callChanged call: CXCall) {
        if call.hasEnded { onCallEnded() }
    }
}

extension PlayerController {
    /// Logs every thermal state change with the time, so a cut can be
    /// checked against heat directly. Build 1063 only had the state at
    /// engine events: "fair" from a FaceTime call on, the same for songs
    /// that played cleanly and for the one that cut.
    fileprivate func observeThermalState() {
        Log.player.info("THERMAL_STATE state=\(Self.thermalName(ProcessInfo.processInfo.thermalState)) reason=launch")
        thermalObserver = NotificationCenter.default.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { _ in
            let state = ProcessInfo.processInfo.thermalState
            Task { @MainActor in
                Log.player.info(
                    "THERMAL_STATE state=\(PlayerController.thermalName(state)) reason=change "
                        + "videoId=\(NowPlaying.shared.videoId ?? "nil") "
                        + "at=\(String(format: "%.1f", PlayerController.shared.currentTime))"
                )
            }
        }
    }

    nonisolated static func thermalName(_ state: ProcessInfo.ThermalState) -> String {
        switch state {
        case .nominal: return "nominal"
        case .fair: return "fair"
        case .serious: return "serious"
        case .critical: return "critical"
        @unknown default: return "unknown"
        }
    }

    fileprivate func observeCallEnds() {
        let watcher = CallEndWatcher { [weak self] in
            Task { @MainActor [weak self] in
                guard let self else { return }
                if self.apoloAudioInterruptionActive,
                   !self.callObserver.calls.contains(where: { !$0.hasEnded }) {
                    self.callEndedAt = ProcessInfo.processInfo.systemUptime
                }
                self.traceRecovery("callObserver.ended")
                self.resumeAfterCallIfSafe(trigger: "callEnded")
            }
        }
        callObserver.setDelegate(watcher, queue: nil)
        callEndWatcher = watcher
    }

    /// iOS often never ends a call's interruption (build 1061: FaceTime, no
    /// `.ended`, Apollo silent until a manual Play 14 minutes later). When
    /// the call is over, the user was listening, nothing else plays, the
    /// headphones didn't change and less than 10 minutes passed, resume as
    /// Apple Music does. Any other interruption still waits for the user.
    fileprivate func resumeAfterCallIfSafe(trigger: String) {
        guard apoloAudioInterruptionActive, interruptionCallSeen else { return }
        let callActive = callObserver.calls.contains { !$0.hasEnded }
        let sameSelection = interruptedPlaybackIdentity.map {
            $0.id == NowPlaying.shared.videoId && $0.generation == NowPlaying.shared.playbackGeneration
        } ?? false
        let routeChanged = interruptionRouteGeneration.map { $0 != routeChangeGeneration } ?? true
        let elapsed = CallEndResumePolicy.secondsSinceCallEnded(
            now: ProcessInfo.processInfo.systemUptime,
            callEndedAt: callEndedAt,
            interruptionBeganAt: recoveryBegin
        )
        let otherAudio = AVAudioSession.sharedInstance().secondaryAudioShouldBeSilencedHint
        let decision = CallEndResumePolicy.decide(
            callActive: callActive,
            wasPlaying: wasPlayingBeforeInterruption,
            desiredPlaying: wantsPlayback,
            sameSelection: sameSelection,
            routeChangedSinceInterruption: routeChanged,
            otherAudioPlaying: otherAudio,
            secondsSinceCallEnded: elapsed
        )
        guard decision == .resume else {
            traceRecovery("callEnded.resumeBlocked.\(trigger).\(decision.rawValue)")
            return
        }
        guard assertAudioSession(reason: "callEndedWithoutNotice") else {
            traceRecovery("callEnded.activationDenied.\(trigger)")
            return
        }
        apoloAudioInterruptionActive = false
        interruptionCallSeen = false
        interruptionRouteGeneration = nil
        explicitRecoverySelection = nil
        apoloLastInterruptionEndedAt = Date()
        recoveryEnd = ProcessInfo.processInfo.systemUptime
        recoveryPositionAtEnd = apoloIsActive ? apoloBackend?.currentTime : nil
        interruptedPlaybackIdentity = nil
        pendingAudioSessionResume = nil
        wasPlayingBeforeInterruption = false
        traceRecovery("callEnded.autoResume.\(trigger)")
        Log.player.notice(
            "AUDIO_INTERRUPTION ended inferred=callEnded trigger=\(trigger) sinceCallEndSec=\(Int(elapsed))"
        )
        callEndedAt = nil
        Task { @MainActor [weak self] in
            if let change = await LocalAudioProxy.shared.noteLifecycle("interruptionEnded") {
                self?.noteProxyRebind(change)
            }
            self?.setPaused(false, forceBackendCommand: true, systemRecovery: true)
        }
    }

    /// The proxy replaced its listener: URLs on the old port are dead.
    fileprivate func noteProxyRebind(_ change: (old: UInt16, new: UInt16)) {
        staleProxyPorts.insert(change.old)
        staleProxyPorts.remove(change.new)
        let current = NowPlaying.shared.currentStreamURL.flatMap { URL(string: $0) }
        Log.player.info(
            "PROXY_REBIND_NOTED oldPort=\(change.old) newPort=\(change.new) "
                + "currentOnOld=\(current?.port == Int(change.old))"
        )
    }

    /// Play on a song still loaded from a replaced proxy port would read
    /// from a dead socket, play its buffer and cut (build 1061: 0.6 s).
    /// Reload it at the same position through the new port instead.
    fileprivate func reloadIfOnStaleProxyPort() -> Bool {
        guard !staleProxyPorts.isEmpty,
              NowPlaying.shared.playbackKind != .radio,
              let raw = NowPlaying.shared.currentStreamURL,
              let url = URL(string: raw),
              LocalAudioProxy.token(in: url) != nil,
              let port = url.port.flatMap({ UInt16(exactly: $0) }),
              staleProxyPorts.contains(port) else { return false }
        let videoId = NowPlaying.shared.videoId
        let selection = NowPlaying.shared.playbackGeneration
        let position = currentTime
        let title = NowPlaying.shared.displayTitle
        let artist = NowPlaying.shared.displayArtist
        let duration = NowPlaying.shared.duration
        let losslessLabel = NowPlaying.shared.losslessFormatLabel
        let qualityLabel = NowPlaying.shared.qualityBadgeLabel
        let requestSerial = playRequestSerial
        Log.player.notice(
            "PROXY_REPOINT videoId=\(videoId ?? "nil") oldPort=\(port) at=\(String(format: "%.1f", position))"
        )
        Task { @MainActor [weak self] in
            let recovery = await LocalAudioProxy.shared.recoverPlaybackURL(after: url)
            guard let self, NowPlaying.shared.videoId == videoId,
                  NowPlaying.shared.playbackGeneration == selection,
                  PlaybackIntentGuard.isLatest(serial: requestSerial, latestSerial: self.playRequestSerial),
                  self.wantsPlayback else { return }
            if recovery?.sourceRefusal != nil {
                NowPlaying.shared.rememberInterruptedPlayback(position, for: videoId)
                NowPlaying.shared.stopped(videoId: videoId, isEof: false)
                return
            }
            guard let recovery else {
                self.apoloBackend?.play()
                return
            }
            await self.play(
                url: recovery.url.absoluteString,
                title: title,
                artist: artist,
                videoId: videoId,
                duration: duration,
                losslessLabel: losslessLabel,
                qualityLabel: qualityLabel,
                startAt: position,
                intentGeneration: selection,
                sourceMIMEType: recovery.mimeType,
                bypassSponsorBlock: true
            )
        }
        return true
    }

    /// One line describing the audio session and output, for device logs
    /// (no device names: port types only).
    fileprivate func logAudioSessionState(reason: String) {
        let session = AVAudioSession.sharedInstance()
        let outputs = session.currentRoute.outputs.map(\.portType.rawValue).joined(separator: ",")
        let rate = MPNowPlayingInfoCenter.default().nowPlayingInfo?[MPNowPlayingInfoPropertyPlaybackRate]
        Log.player.info(
            "AUDIO_SESSION_STATE reason=\(reason) category=\(session.category.rawValue) "
                + "mode=\(session.mode.rawValue) policy=\(session.routeSharingPolicy.rawValue) "
                + "options=\(session.categoryOptions.rawValue) outputs=[\(outputs)] "
                + "otherAudio=\(session.isOtherAudioPlaying) silenceHint=\(session.secondaryAudioShouldBeSilencedHint) "
                + "calls=\(callObserver.calls.filter { !$0.hasEnded }.count) "
                + "nowPlayingRate=\(rate.map { "\($0)" } ?? "none")"
        )
    }
}

// MARK: - ApoloEngine beta (music, podcasts, and opt-in live radio)

extension PlayerController {
    /// Releases the experimental renderer before mpv takes over. Also makes
    /// outstanding FFmpeg probe results and monitor ticks obsolete.
    private func deactivateApoloPlayback() {
        apoloGeneration &+= 1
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
              SettingsStore.shared.apoloBetaEnabled,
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
        let wasApoloActive = apoloIsActive
        deactivateApoloPlayback()
        apoloIsActive = true
        switch NowPlaying.shared.playbackKind {
        case .radio: NowPlaying.shared.activePlaybackEngine = "ApoloEngine (Radio Beta)"
        case .podcast: NowPlaying.shared.activePlaybackEngine = "ApoloEngine (Podcast Beta)"
        case .music: NowPlaying.shared.activePlaybackEngine = "ApoloEngine (Beta)"
        }
        let generation = apoloGeneration
        pendingURL = nil
        pendingMetadata = nil
        pendingSeek = nil
        loadedMuxedURL = nil
        loadedVideoOnlyURL = nil
        muxedActive = false
        muxedVideoId = nil
        NowPlaying.shared.isVideoMode = false
        NowPlaying.shared.isVideoReady = false
        sharedState.withLock {
            $0.currentVideoId = videoId
            $0.pendingVideoId = videoId
            // Do not overwrite a user Pause received while the stream
            // was resolving or during AVFoundation load.
        }
        // Stop mpv when transitioning into Apolo; an EOF emitted by an old
        // mpv item must never advance Apollo's queue while Apolo owns playback.
        if !wasApoloActive {
            _ = withMpv { mpv in
                ["stop"].withUnsafeCArg { mpv_command(mpv, $0) }
            }
        }
        assertAudioSession()
        guard apoloIsActive, apoloGeneration == generation,
              NowPlaying.shared.videoId == videoId else { return }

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
            guard let self, let videoId = track.externalID else { return }
            self.sharedState.withLock {
                $0.currentVideoId = videoId
                $0.pendingVideoId = nil
            }
            NowPlaying.shared.engineAdvanced(to: videoId)
            // The engine advanced inside its own queue; the old monitor ends
            // on the videoId guard, so start one for the new track and prepare
            // its successor. Without this the next EOF has no observer and no
            // prepared item.
            self.monitorApolo(
                url: track.url,
                videoId: videoId,
                generation: self.apoloGeneration,
                isLiveRadio: false
            )
            Task {
                await PlaybackManager.shared.prepareGaplessAfterEngineAdvance(
                    videoId: videoId
                )
            }
        }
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
                  NowPlaying.shared.videoId == videoId else { return }
            if let failedMessage = apoloFailedMessage(from: backend.state) {
                Log.player.error("APOLO_BETA load ended in failed state: \(failedMessage)")
                fallbackFromApolo(url: url, videoId: videoId, generation: generation)
                return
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
                      NowPlaying.shared.videoId == videoId else { return }
                if let failedMessage = apoloFailedMessage(from: backend.state) {
                    Log.player.error("APOLO_BETA seek ended in failed state: \(failedMessage)")
                    fallbackFromApolo(url: url, videoId: videoId, generation: generation)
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
            Log.player.error("APOLO_BETA load failed: \(error)")
            fallbackFromApolo(url: url, videoId: videoId, generation: generation)
        }
    }

    /// Playback must not wait for the history service: the mpv path loads
    /// first and books the play afterwards too. The generation guard keeps a
    /// fast skip from starting tracking for a stale song.
    private func scheduleApoloTracking(
        isNewSong: Bool,
        videoId: String?,
        generation: UInt64
    ) {
        apoloTrackingTask?.cancel()
        apoloTrackingTask = Task { @MainActor [weak self] in
            guard let self, self.apoloGeneration == generation else { return }
            if isNewSong {
                await PlaybackStateService.shared.stopTracking()
            }
            guard self.apoloGeneration == generation else { return }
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
        apoloMonitorTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let begun = Date()
            var loggedPlaying = false
            var firstObservedPlayingAt: Date?
            var liveRadioWatchdog = ApoloLiveRadioWatchdog()
            var finiteAudioWatchdog = ApoloFiniteAudioWatchdog()
            while !Task.isCancelled {
                let pollMs = loggedPlaying ? 300 : 60
                try? await Task.sleep(for: .milliseconds(pollMs))
                guard !Task.isCancelled, self.apoloIsActive,
                      self.apoloGeneration == generation,
                      NowPlaying.shared.videoId == videoId,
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
                switch backend.state {
                case .finished:
                    let decoderPosition = backend.currentTime
                    let mediaDuration = backend.duration
                    let publishedDuration = NowPlaying.shared.duration
                    let early = PlaybackEndEvidence.isMateriallyEarly(
                        decoderPosition: decoderPosition,
                        expectedDuration: mediaDuration > 0 ? mediaDuration : publishedDuration
                    )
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
                    if isLiveRadio {
                        // A live station ending is a stream error, not an EOF
                        // that advances the user's music queue.
                        self.fallbackFromApolo(url: url, videoId: videoId, generation: generation)
                    } else {
                        self.playState.send(.stopped)
                        NowPlaying.shared.stopped(videoId: videoId, isEof: true)
                    }
                    return
                case .failed(let message):
                    if isLiveRadio {
                        NowPlaying.shared.radioPlaybackStatus = .reconnecting
                        // Apolo itself owns three bounded reconnect attempts.
                        // Give those a grace window before switching to mpv.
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
                    self.fallbackFromApolo(url: url, videoId: videoId, generation: generation)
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
                            Log.player.warning("APOLO_BETA radio continuous loading timeout; using mpv fallback")
                            self.fallbackFromApolo(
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
                        Log.player.warning("APOLO_BETA recovery loading timeout; using mpv fallback")
                        self.fallbackFromApolo(
                            url: url, videoId: videoId, generation: generation
                        )
                        return
                    }
                case .playing:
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
                            "APOLO_BETA idle timeout; using mpv fallback"
                        )
                        self.fallbackFromApolo(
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

    private func fallbackFromApolo(url: URL, videoId: String?, generation: UInt64) {
        guard apoloIsActive, apoloGeneration == generation,
              NowPlaying.shared.videoId == videoId else { return }
        let isLiveRadio = NowPlaying.shared.playbackKind == .radio
        if isLiveRadio {
            NowPlaying.shared.radioPlaybackStatus = .connecting
        }
        let position = isLiveRadio ? 0 : currentTime
        traceRecovery("mpvFallback")
        Log.player.info(
            "PLAYBACK_INTENT fallback preserving desired=\(wantsPlayback) pausedGen=\(explicitlyPausedSelectionGeneration ?? -1)"
        )
        if !isLiveRadio {
            NowPlaying.shared.rememberInterruptedPlayback(position, for: videoId)
        }
        let title = NowPlaying.shared.displayTitle
        let artist = NowPlaying.shared.displayArtist
        let duration = NowPlaying.shared.duration
        deactivateApoloPlayback()
        // The fallback is queued onto the main actor. Another song selection
        // can supersede it before this Task executes; don't let an old mpv
        // fallback steal the player from that newer request (including ABA).
        let fallbackRequestSerial = playRequestSerial

        if !isLiveRadio, LocalAudioProxy.token(in: url) != nil {
            // A loopback URL that failed is a transport failure, not a
            // decoder one: mpv would get the same dead port. Retry Apolo
            // once with a fresh proxy URL (or the source itself), then mpv
            // with the source itself.
            let selection = NowPlaying.shared.playbackGeneration
            let retryUsed = apoloTransportRetry.map {
                $0.videoId == videoId && $0.selection == selection
            } ?? false
            let losslessLabel = NowPlaying.shared.losslessFormatLabel
            let qualityLabel = NowPlaying.shared.qualityBadgeLabel
            Task { @MainActor [weak self] in
                let recovery = await LocalAudioProxy.shared.recoverPlaybackURL(after: url)
                guard let self, NowPlaying.shared.videoId == videoId,
                      NowPlaying.shared.playbackGeneration == selection,
                      PlaybackIntentGuard.isLatest(
                          serial: fallbackRequestSerial,
                          latestSerial: self.playRequestSerial
                      ) else { return }
                if let refusal = recovery?.sourceRefusal {
                    // The source's server refused the URL itself (an expired
                    // or revoked link): the same URL direct or on mpv cannot
                    // work. Go straight to a fresh source at this position
                    // (build 1062: two dead retries before that, 0.5 s).
                    Log.player.notice(
                        "APOLO_SOURCE_REFUSED videoId=\(videoId ?? "nil") status=\(refusal) "
                            + "at=\(String(format: "%.1f", position)) action=reResolve"
                    )
                    NowPlaying.shared.stopped(videoId: videoId, isEof: false)
                    return
                }
                if !retryUsed, let recovery {
                    self.apoloTransportRetry = (videoId, selection)
                    Log.player.notice(
                        "APOLO_TRANSPORT_RETRY videoId=\(videoId ?? "nil") via=\(recovery.viaProxy ? "proxy" : "direct") "
                            + "at=\(String(format: "%.1f", position))"
                    )
                    await self.play(
                        url: recovery.url.absoluteString,
                        title: title,
                        artist: artist,
                        videoId: videoId,
                        duration: duration,
                        losslessLabel: losslessLabel,
                        qualityLabel: qualityLabel,
                        startAt: position,
                        intentGeneration: selection,
                        sourceMIMEType: recovery.mimeType,
                        // Same recording, same position: no intro skip.
                        bypassSponsorBlock: true
                    )
                    return
                }
                let direct: URL?
                if let recovery, !recovery.viaProxy {
                    direct = recovery.url
                } else {
                    direct = await LocalAudioProxy.shared.directSource(for: url)
                }
                guard NowPlaying.shared.videoId == videoId,
                      PlaybackIntentGuard.isLatest(
                          serial: fallbackRequestSerial,
                          latestSerial: self.playRequestSerial
                      ) else { return }
                Log.player.notice("APOLO_BETA switching back to mpv source=\(direct == nil ? "loopback" : "direct")")
                await self.play(
                    url: (direct ?? url).absoluteString,
                    title: title,
                    artist: artist,
                    videoId: videoId,
                    duration: duration,
                    startAt: position,
                    bypassApolo: true
                )
                self.watchFallbackProgress(videoId: videoId, from: position)
            }
            return
        }

        Log.player.notice("APOLO_BETA switching back to mpv")
        Task { @MainActor [weak self] in
            guard let self, NowPlaying.shared.videoId == videoId,
                  PlaybackIntentGuard.isLatest(
                      serial: fallbackRequestSerial,
                      latestSerial: self.playRequestSerial
                  ) else { return }
            await self.play(
                url: url.absoluteString,
                title: title,
                artist: artist,
                videoId: videoId,
                duration: duration,
                startAt: position,
                bypassApolo: true
            )
            if !isLiveRadio {
                self.watchFallbackProgress(videoId: videoId, from: position)
            }
        }
    }

    /// After an mpv fallback has loaded: if it is still on the second it
    /// started from once `FallbackProgressPolicy.grace` has passed, it never
    /// played. Find a fresh source at that position, or go on to the next
    /// song when one was just tried. mpv stays the fallback either way.
    private func watchFallbackProgress(videoId: String?, from position: TimeInterval) {
        fallbackProgressWatch?.cancel()
        guard let videoId else { return }
        let selection = NowPlaying.shared.playbackGeneration
        let serial = playRequestSerial
        fallbackProgressWatch = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .seconds(FallbackProgressPolicy.grace))
            guard let self, !Task.isCancelled else { return }
            let sameSelection = NowPlaying.shared.videoId == videoId
                && NowPlaying.shared.playbackGeneration == selection
                && PlaybackIntentGuard.isLatest(serial: serial, latestSerial: self.playRequestSerial)
                && !self.apoloIsActive
            let now = self.currentTime
            let action = FallbackProgressPolicy.decide(
                sameSelection: sameSelection,
                wantsPlayback: self.wantsPlayback,
                startPosition: position,
                position: now,
                recoveredRecently: NowPlaying.shared.recoveredRecently(videoId)
            )
            guard action != .none else { return }
            Log.player.notice(
                "MPV_FALLBACK_STALLED videoId=\(videoId) from=\(String(format: "%.1f", position)) "
                    + "at=\(String(format: "%.1f", now)) afterSec=\(Int(FallbackProgressPolicy.grace)) "
                    + "action=\(action.rawValue)"
            )
            switch action {
            case .reResolve:
                NowPlaying.shared.rememberInterruptedPlayback(position, for: videoId)
                NowPlaying.shared.stopped(videoId: videoId, isEof: false)
            case .next:
                NowPlaying.shared.playNext(automatic: true)
            case .none:
                break
            }
        }
    }
}
