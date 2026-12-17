import Foundation

/// Pure ownership fence for asynchronous playback work. Track identity
/// alone is insufficient: A -> B -> A is an ABA transition, so the monotonic
/// intent generation must match as well.
enum PlaybackIntentGuard {
    static func owns(
        expectedGeneration: Int,
        expectedVideoId: String,
        generation: Int,
        videoId: String?
    ) -> Bool {
        expectedGeneration == generation && expectedVideoId == videoId
    }

    static func isLatest(
        serial: UInt64,
        latestSerial: UInt64
    ) -> Bool {
        serial == latestSerial
    }
}


/// A catalogue selection may be requested before any matching carrier is loaded.
enum CatalogueSelectionTransition {
    static func hasLoadedSelection(id: String, generation: Int, activeID: String?,
                                   pendingID: String?, startedID: String?,
                                   startedGeneration: Int?, backendActive: Bool) -> Bool {
        backendActive && pendingID == nil && activeID == id
            && PlaybackIntentGuard.owns(expectedGeneration: generation,
                expectedVideoId: id, generation: startedGeneration ?? -1, videoId: startedID)
    }

    static func holdsCancelledSelection(canonical: Bool, ownsIntent: Bool,
                                        loadedSelection: Bool) -> Bool {
        canonical && ownsIntent && !loadedSelection
    }
}

/// Manual queue navigation is a fresh playback intent, even while a previous
/// song's source is still resolving. Generation + track ownership fences
/// prevent the stale resolver from publishing after a skip. Only an automatic
/// EOF advance must wait for the active resolution to settle.
enum QueueAdvancePolicy {
    static func allowsNext(automatic: Bool, isResolvingNext: Bool) -> Bool {
        !automatic || !isResolvingNext
    }

    /// A failed playlist head can be skipped, but only while the same
    /// selection still intends playback and the audio route is safe.
    /// Bound consecutive attempts so an unavailable catalogue cannot loop.
    static func allowsSourceFailureSkip(
        hasNext: Bool,
        consecutiveFailures: Int,
        failureLimit: Int,
        canRecoverSelection: Bool
    ) -> Bool {
        hasNext && consecutiveFailures > 0
            && consecutiveFailures < failureLimit && canRecoverSelection
    }
}


/// A pause belongs to a playback selection, not to an audio backend.
///
/// A new *user selection* may begin playing after an older selection was
/// paused. A delayed load, quality switch or Apolo -> mpv fallback for the
/// SAME selection must never turn an explicit Pause into Play.
enum PlaybackPausePolicy {
    /// While Next/Previous resolves, the backend state can still belong to the
    /// previous track. The button reflects the new selection's play intent,
    /// so a tap must invert that intent instead of the stale backend state.
    static func shouldPauseOnToggle(
        isResolvingSelection: Bool,
        selectionWantsPlayback: Bool,
        backendReportsPlaying: Bool
    ) -> Bool {
        isResolvingSelection ? selectionWantsPlayback : backendReportsPlaying
    }

    /// During catalogue resolution the displayed carrier can still be the
    /// previous track. The current generation owns the user's pause.
    static func pauseApplies(
        generation: Int,
        pausedGeneration: Int?,
        pausedID: String?,
        selectedID: String?,
        isResolvingSelection: Bool
    ) -> Bool {
        pausedGeneration == generation
            && (isResolvingSelection || pausedID == selectedID)
    }

    static func shouldPlay(
        generation: Int,
        explicitlyPausedGeneration: Int?,
        desiredPlaying: Bool,
        isNewSelection: Bool,
        isEngineFallback: Bool
    ) -> Bool {
        if explicitlyPausedGeneration == generation { return false }
        if isEngineFallback { return desiredPlaying }
        return isNewSelection || desiredPlaying
    }

    static func shouldAdvanceAutomatically(
        generation: Int,
        explicitlyPausedGeneration: Int?,
        desiredPlaying: Bool
    ) -> Bool {
        desiredPlaying && explicitlyPausedGeneration != generation
    }

    static func allowsAutomaticQueueAdvance(
        generation: Int, explicitlyPausedGeneration: Int?, desiredPlaying: Bool,
        interruptionActive: Bool, activationPending: Bool,
        handoffPending: Bool, manualPlayRequired: Bool
    ) -> Bool {
        !interruptionActive && !activationPending && !handoffPending && !manualPlayRequired
            && shouldAdvanceAutomatically(generation: generation,
                explicitlyPausedGeneration: explicitlyPausedGeneration, desiredPlaying: desiredPlaying)
    }

    /// Loading and terminal events must not initiate recovery or advance
    /// the queue while playback permission is suspended.
    static func recoveryIsSuspended(
        desiredPlaying: Bool, explicitlyPaused: Bool,
        interruptionActive: Bool, activationPending: Bool
    ) -> Bool {
        !desiredPlaying || explicitlyPaused || interruptionActive || activationPending
    }

    /// An intentionally paused decoder is not stalled. Re-start the timeout
    /// budget only after the user asks the backend to play again.
    static func watchdogIsSuspended(
        desiredPlaying: Bool,
        audioInterruptionActive: Bool
    ) -> Bool {
        !desiredPlaying || audioInterruptionActive
    }
}


/// Conservative evidence for diagnosing EOF and narrowly scoped seek recovery.
/// Not every reported duration is exact; require both a meaningful absolute
/// and relative gap before flagging a suspicious early finish in device logs.
enum PlaybackEndEvidence {
    /// Capture the terminal backend clock once, before publishing stopped.
    /// A pending UI seek target must not replace this observation.
    struct Sample: Sendable {
        let position: TimeInterval
        let mediaDuration: TimeInterval
        let publishedDuration: TimeInterval

        var expectedDuration: TimeInterval {
            mediaDuration.isFinite && mediaDuration > 0 ? mediaDuration : publishedDuration
        }

        var isMateriallyEarly: Bool {
            PlaybackEndEvidence.isMateriallyEarly(
                decoderPosition: position, expectedDuration: expectedDuration
            )
        }
    }

    /// Do not infer completion from an Apolo sample showing a material
    /// underrun. Missing evidence preserves legacy behavior.
    static func shouldRecordCompletion(sample: Sample?) -> Bool {
        sample?.isMateriallyEarly != true
    }

    /// A diagnostic duration discrepancy alone is insufficient for recovery.
    /// Require a recent seek target and the decoder position to both be
    /// materially before the backend's own finite duration.
    static func shouldRecoverAfterSeek(
        decoderPosition: TimeInterval,
        backendDuration: TimeInterval,
        recentSeekTarget: TimeInterval?,
        desiredPlaying: Bool,
        interruptionActive: Bool
    ) -> Bool {
        guard desiredPlaying, !interruptionActive,
              let target = recentSeekTarget else { return false }
        return isMateriallyEarly(decoderPosition: decoderPosition, expectedDuration: backendDuration)
            && isMateriallyEarly(decoderPosition: target, expectedDuration: backendDuration)
    }

    static func isMateriallyEarly(
        decoderPosition: TimeInterval,
        expectedDuration: TimeInterval
    ) -> Bool {
        guard decoderPosition.isFinite,
              expectedDuration.isFinite,
              decoderPosition >= 0,
              expectedDuration >= 30 else { return false }
        let missing = expectedDuration - decoderPosition
        return missing >= 8 && missing / expectedDuration >= 0.05
    }
}


/// A deferred Play belongs to the interrupted selection, not to whichever
/// track happens to be current when iOS eventually allows session activation.
/// Explicit Pause, a changed selection, or another active interruption wins.
enum AudioSessionResumePolicy {
    static func shouldRetry(
        pendingVideoId: String?,
        pendingGeneration: Int,
        currentVideoId: String?,
        currentGeneration: Int,
        desiredPlaying: Bool,
        interruptionActive: Bool,
        explicitlyPaused: Bool
    ) -> Bool {
        pendingVideoId == currentVideoId
            && pendingGeneration == currentGeneration
            && desiredPlaying
            && !interruptionActive
            && !explicitlyPaused
    }
}


/// Pure policy for interruption recovery. Neither clock nor firstPCM proves
/// audible output; a fallback requires corroborated finite-track stall evidence.
enum InterruptionRecoveryPolicy {
    static func allowsAutomaticResume(systemAllowsResume: Bool, speakerBlocked: Bool,
                                      handoffAllowed: Bool, hasHandoff: Bool,
                                      userWantsPlaying: Bool) -> Bool {
        systemAllowsResume && !speakerBlocked
            && (handoffAllowed || (userWantsPlaying && !hasHandoff))
    }

    static func shouldRecoverStall(isLive: Bool, reportsPlaying: Bool,
                                   newPCM: Bool, position: TimeInterval,
                                   baseline: TimeInterval, duration: TimeInterval) -> Bool {
        !isLive && reportsPlaying && !newPCM
            && position.isFinite && baseline.isFinite && baseline >= 0
            && abs(position - baseline) <= 0.15
            && PlaybackEndEvidence.isMateriallyEarly(decoderPosition: position, expectedDuration: duration)
    }
}

/// Pure comparison of already classified sources; no network or settings access.
enum PlaybackQualityUpgradePolicy {
    static func prefersUpgrade(
        upgradeAtmos: Bool, currentAtmos: Bool,
        upgradeLossless: Bool, currentLossless: Bool,
        upgradeHiRes: Bool, currentHiRes: Bool,
        upgradeRate: Int, currentRate: Int,
        cdMode: Bool, offMode: Bool, preferAtmos: Bool, preferHiRes: Bool
    ) -> Bool {
        if currentAtmos { return false }
        if upgradeAtmos { return !cdMode && !offMode && preferAtmos }
        if upgradeHiRes && (cdMode || !preferHiRes) { return false }
        if upgradeLossless != currentLossless { return upgradeLossless }
        if upgradeLossless {
            return !cdMode && preferHiRes && upgradeHiRes && !currentHiRes
        }
        if currentRate <= 0 { return upgradeRate > 0 }
        return upgradeRate > currentRate
    }
}

/// A cache entry must have a finite, nonnegative age strictly below its TTL.
enum PlaybackCachePolicy {
    static func isFresh(age: TimeInterval, ttl: TimeInterval) -> Bool {
        age.isFinite && ttl.isFinite && age >= 0 && age < ttl
    }
}

/// Queue prefetch ownership is tied to both selection identity and generation.
enum PlaybackPrefetchPolicy {
    static func ownsSelection(expectedID: String, expectedGeneration: Int,
                              currentID: String?, currentGeneration: Int,
                              cancelled: Bool) -> Bool {
        !cancelled && currentID == expectedID && currentGeneration == expectedGeneration
    }

    static func containsTarget(upcomingIDs: [String], catalogID: String, sourceID: String) -> Bool {
        upcomingIDs.contains(catalogID) || upcomingIDs.contains(sourceID)
    }
}

/// Positional identity is separate from the playable carrier and catalogue ID.
enum QueuePositionPolicy {
    struct Identity {
        let videoID: String
        let catalogID: String?
    }

    static func validates(positions: [Int], current: [Identity], original: [Identity]) -> Bool {
        guard positions.count == current.count,
              positions.count == original.count,
              Set(positions).count == positions.count else { return false }
        for (index, position) in positions.enumerated() {
            guard original.indices.contains(position) else { return false }
            let lhs = current[index]
            let rhs = original[position]
            guard (lhs.catalogID ?? lhs.videoID) == (rhs.catalogID ?? rhs.videoID)
                    || lhs.videoID == rhs.videoID else { return false }
        }
        return true
    }

    static func remap(positions: [Int], order: [Int]) -> [Int]? {
        guard positions.count == order.count,
              Set(order).count == order.count,
              order.allSatisfy({ positions.indices.contains($0) }) else { return nil }
        return order.map { positions[$0] }
    }
}

/// A single consumer's deadline never cancels its shared producer.
enum PlaybackBudgetWait {
    static func value<Value: Sendable>(of task: Task<Value?, Never>, seconds: Double) async -> Value? {
        guard !Task.isCancelled, seconds.isFinite, seconds > 0 else { return nil }
        let race = Race<Value>()
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Task { await race.start(continuation, task: task, seconds: seconds) }
            }
        } onCancel: {
            Task { await race.finish(nil) }
        }
        return Task.isCancelled ? nil : result
    }

    private actor Race<Value: Sendable> {
        private var continuation: CheckedContinuation<Value?, Never>?
        private var timer: Task<Void, Never>?
        private var finished = false

        func start(_ continuation: CheckedContinuation<Value?, Never>,
                   task: Task<Value?, Never>, seconds: Double) {
            guard !finished else {
                continuation.resume(returning: nil)
                return
            }
            self.continuation = continuation
            timer = Task { [weak self] in
                do {
                    try await Task.sleep(for: .seconds(seconds))
                } catch {
                    return
                }
                await self?.finish(nil)
            }
            Task { [weak self] in
                let result = await task.value
                await self?.finish(result)
            }
        }

        func finish(_ value: Value?) {
            guard !finished else { return }
            finished = true
            timer?.cancel()
            timer = nil
            let pending = continuation
            continuation = nil
            pending?.resume(returning: value)
        }
    }
}

 
/// Unlike a structured task group, a non-cooperative loser cannot hold the
/// winner or the next quality tier. Losing tasks receive cancellation only.
enum FirstAvailablePlaybackRace {
    static func value<Value: Sendable>(
        timeout: Duration, operations: [@Sendable () async -> Value?],
        preferred: (@Sendable (Value) -> Bool)? = nil
    ) async -> Value? {
        guard !Task.isCancelled, timeout > .zero, !operations.isEmpty else { return nil }
        let race = Race<Value>(preferred: preferred)
        let deadline = ContinuousClock.now + timeout
        let result = await withTaskCancellationHandler {
            await withCheckedContinuation { continuation in
                Task { await race.start(continuation, deadline: deadline, operations: operations) }
            }
        } onCancel: {
            Task { await race.finish(nil) }
        }
        return Task.isCancelled ? nil : result
    }

    private actor Race<Value: Sendable> {
        private var continuation: CheckedContinuation<Value?, Never>?
        private var workers: [Task<Void, Never>] = []
        private var timer: Task<Void, Never>?
        private var deadline = ContinuousClock.now
        private var remaining = 0
        private var finished = false
        private let preferred: (@Sendable (Value) -> Bool)?
        private var fallback: Value?

        init(preferred: (@Sendable (Value) -> Bool)?) { self.preferred = preferred }

        func start(_ continuation: CheckedContinuation<Value?, Never>,
                   deadline: ContinuousClock.Instant,
                   operations: [@Sendable () async -> Value?]) {
            guard !finished, deadline > .now else {
                continuation.resume(returning: nil)
                return
            }
            self.continuation = continuation
            self.deadline = deadline
            remaining = operations.count
            timer = Task { [weak self] in
                do { try await ContinuousClock().sleep(until: deadline) }
                catch { return }
                await self?.finishAtDeadline()
            }
            for operation in operations {
                workers.append(Task { [weak self] in
                    let result = await operation()
                    await self?.completed(result)
                })
            }
        }

        private func completed(_ value: Value?) {
            guard !finished else { return }
            guard deadline > .now else { finishAtDeadline(); return }
            remaining -= 1
            if let value {
                if preferred?(value) ?? true { finish(value); return }
                if fallback == nil { fallback = value }
            }
            if remaining == 0 { finish(fallback) }
        }

        private func finishAtDeadline() { finish(fallback) }

        func finish(_ value: Value?) {
            guard !finished else { return }
            finished = true
            timer?.cancel()
            timer = nil
            workers.forEach { $0.cancel() }
            workers.removeAll()
            fallback = nil
            let pending = continuation
            continuation = nil
            pending?.resume(returning: value)
        }
    }
}


/// Queue warming is owned by a renderer-confirmed catalogue selection,
/// not an optimistic UI update or a resolver returning a URL.
struct CatalogueWarmupGate {
    private var readyID: String?
    private var readyGeneration: Int?
    private var claimedNextID: String?

    mutating func reset() {
        readyID = nil
        readyGeneration = nil
        claimedNextID = nil
    }

    func allows(id: String?, generation: Int) -> Bool {
        id != nil && readyID == id && readyGeneration == generation
    }

    @discardableResult
    mutating func confirm(id: String, generation: Int, currentID: String?, currentGeneration: Int) -> Bool {
        guard PlaybackIntentGuard.owns(expectedGeneration:generation, expectedVideoId:id,
                                       generation:currentGeneration, videoId:currentID),
              !allows(id:id,generation:generation) else { return false }
        readyID = id
        readyGeneration = generation
        claimedNextID = nil
        return true
    }

    mutating func claimNext(id: String, generation: Int, nextID: String?) -> Bool {
        guard allows(id:id,generation:generation) else { return false }
        guard let nextID else { claimedNextID = nil; return false }
        guard claimedNextID != nextID else { return false }
        claimedNextID = nextID
        return true
    }
}

/// A local staging path is not the failed provider URL. Retain provenance only
/// for the exact catalogue ID and exact local file dispatched to the renderer.
struct StagedCatalogueCarrier {
    let videoId: String
    let playbackURL: URL
    let sourceURL: String

    init?(videoId: String?, playbackURL: URL, sourceURL: String?) {
        guard let videoId, videoId.hasPrefix("deezer:track:"), playbackURL.isFileURL,
              let sourceURL, let remote = URL(string:sourceURL),
              ["http","https"].contains(remote.scheme?.lowercased() ?? ""),
              let host = remote.host, !host.isEmpty else { return nil }
        self.videoId = videoId
        self.playbackURL = playbackURL
        self.sourceURL = sourceURL
    }

    func matches(videoId: String?, playbackURL: String) -> Bool {
        self.videoId == videoId && self.playbackURL.absoluteString == playbackURL
    }

    func failedSource(videoId: String?, playbackURL: String) -> String? {
        matches(videoId:videoId,playbackURL:playbackURL) ? sourceURL : nil
    }
}


/// A manual native skip can use only the first successfully prepared successor
/// of this renderer/selection. No identity, queue, preference or age guesses.
struct PreparedCatalogueOwnership: Sendable {
    let currentID: String
    let nextID: String
    let generation: Int
    let queueIndex: Int
    let metadata: [String]
    let configuration: [String]
    let preparedAt: TimeInterval
    let lifetime: TimeInterval

    func allows(currentID: String?, nextID: String?, generation: Int, queueIndex: Int,
                metadata: [String], configuration: [String], now: TimeInterval) -> Bool {
        self.currentID == currentID && self.nextID == nextID && self.currentID != self.nextID
            && self.generation == generation && self.queueIndex == queueIndex
            && self.metadata == metadata && self.configuration == configuration
            && now >= preparedAt && now - preparedAt < lifetime
    }
}
