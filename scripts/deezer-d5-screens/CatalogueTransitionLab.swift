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
        print("CATALOGUE_TRANSITION_PASS")
    }
}
