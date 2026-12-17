import Foundation

@main struct CatalogueTransitionLab {
    static func check(_ name: String, _ value: Bool) {
        guard value else { print("FAIL \(name)"); exit(1) }
        print("PASS \(name)")
    }
    static func main() {
        typealias P = CatalogueSelectionTransition
        let a = "deezer:track:3818963601", b = "deezer:track:536485"
        check("previous decoder cannot own Kids", !P.hasLoadedSelection(id: b, generation: 8,
            activeID: a, pendingID: nil, startedID: a, startedGeneration: 6, backendActive: true))
        check("ABA previous generation cannot own current selection", !P.hasLoadedSelection(id: a, generation: 9,
            activeID: a, pendingID: nil, startedID: a, startedGeneration: 6, backendActive: true))
        check("same selection loading not yet loaded", !P.hasLoadedSelection(id: b, generation: 8,
            activeID: b, pendingID: b, startedID: b, startedGeneration: 8, backendActive: true))
        check("current load owns decoder", P.hasLoadedSelection(id: b, generation: 8,
            activeID: b, pendingID: nil, startedID: b, startedGeneration: 8, backendActive: true))
        check("no active decoder cannot own selection", !P.hasLoadedSelection(id: b, generation: 8,
            activeID: b, pendingID: nil, startedID: b, startedGeneration: 8, backendActive: false))
        check("owned cancellation before load holds selection", P.holdsCancelledSelection(canonical: true, ownsIntent: true, loadedSelection: false))
        check("superseded cancellation does not affect newer song", !P.holdsCancelledSelection(canonical: true,
            ownsIntent: PlaybackIntentGuard.owns(expectedGeneration: 8, expectedVideoId: b, generation: 9, videoId: a), loadedSelection: false))
        check("loaded selection not marked failed by late cancellation", !P.holdsCancelledSelection(canonical: true, ownsIntent: true, loadedSelection: true))
        check("legacy behavior unchanged", !P.holdsCancelledSelection(canonical: false, ownsIntent: true, loadedSelection: false))
        check("fresh selection allowed after internal pause", PlaybackPausePolicy.shouldPlay(generation: 8,
            explicitlyPausedGeneration: nil, desiredPlaying: false, isNewSelection: true, isEngineFallback: false))
        check("explicit Pause still fences delayed load", !PlaybackPausePolicy.shouldPlay(generation: 8,
            explicitlyPausedGeneration: 8, desiredPlaying: true, isNewSelection: true, isEngineFallback: false))
        var warmup = CatalogueWarmupGate()
        check("selected catalogue remains cold during resolving/loading", !warmup.allows(id:a,generation:8))
        check("stale renderer cannot admit next", !warmup.confirm(id:a,generation:7,currentID:a,currentGeneration:8))
        check("wrong renderer cannot admit next", !warmup.confirm(id:b,generation:8,currentID:a,currentGeneration:8))
        check("renderer-confirmed current enables warmup", warmup.confirm(id:a,generation:8,currentID:a,currentGeneration:8))
        check("no next yet on Search radio seed", !warmup.claimNext(id:a,generation:8,nextID:nil))
        check("radio grows after first playing", warmup.claimNext(id:a,generation:8,nextID:b))
        check("same successor not re-enqueued", !warmup.claimNext(id:a,generation:8,nextID:b))
        check("same renderer samples do not clear successor", !warmup.confirm(id:a,generation:8,currentID:a,currentGeneration:8))
        check("duplicate successor still fenced", !warmup.claimNext(id:a,generation:8,nextID:b))
        check("queue edit replaces next", warmup.claimNext(id:a,generation:8,nextID:"deezer:track:3"))
        check("new generation same ID starts cold", !warmup.allows(id:a,generation:9))
        check("new generation same ID old work fenced", !warmup.claimNext(id:a,generation:9,nextID:b))
        warmup.reset()
        check("failure closes gate on same generation", !warmup.allows(id:a,generation:8))
        check("recovered renderer reopens same generation", warmup.confirm(id:a,generation:8,currentID:a,currentGeneration:8))
        check("recovery can warm successor again", warmup.claimNext(id:a,generation:8,nextID:b))
        check("natural engine advance owns new generation", warmup.confirm(id:b,generation:9,currentID:b,currentGeneration:9))
        check("old generation no longer owns warming", !warmup.allows(id:a,generation:8))
        print("R8_CATALOGUE_WARMUP_GATE_PASS")
        print("CATALOGUE_TRANSITION_PASS")
    }
}
