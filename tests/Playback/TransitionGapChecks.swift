import Foundation

/// Checks for the song-transition metric and policies, replayed with the
/// real timelines of builds 1057 and 1058 (docs/SONG_TRANSITIONS_PLAN.md).
@main
struct TransitionGapChecks {
    static func main() {
        addonFlacAfterLibav()
        warmProxyFlacToFlac()
        appleRouteIsAnEstimate()
        tapsCancelAndCarriersRetarget()
        staleEndsAreIgnored()
        diagnosticValues()
        endPolling()
        preparedSources()
        print("TransitionGapChecks passed")
    }

    /// Build 1057 gen 48: add-on FLAC resolved again at play time, cold HTTPS.
    static func addonFlacAfterLibav() {
        var tracker = TransitionGapTracker()
        tracker.decoderEOF(remaining: 0.850, at: 20.061)
        tracker.finishFired(at: 21.287)
        tracker.selection(generation: 48, automatic: true, from: "FkZnPD3_0K4", to: "addon:x", at: 21.497)
        tracker.dispatch(generation: 48, source: "https/-/-", at: 22.980)
        tracker.firstPCM(at: 24.142)
        let line = tracker.firstAudio(generation: 48, at: 24.176) ?? ""
        print(line)
        expect(line.contains("totalMs=3231"), "1057: 3.2 s from the real end to the first PCM")
        expect(line.contains("engineEndMs=376"), "the engine's finish padding")
        expect(line.contains("noticeMs=210"), "Apollo's notice of the finish")
        expect(line.contains("dispatchMs=1483"), "the add-on resolved again")
        expect(line.contains("startMs=1162"), "the cold HTTPS open")
        expect(line.contains("estimate=false"), "a libav end is measured, not estimated")
        expect(tracker.pending == nil, "one line per advance")
        expect(tracker.firstAudio(generation: 48, at: 25) == nil, "never twice")
    }

    /// Build 1058 14:37: FLAC to FLAC through a warm proxy.
    static func warmProxyFlacToFlac() {
        var tracker = TransitionGapTracker()
        tracker.decoderEOF(remaining: 1.430, at: 55.040)
        tracker.finishFired(at: 56.884)
        tracker.selection(generation: 5, automatic: true, from: "RVIx8G-hc8M", to: "18Do3PRZYSU", at: 57.056)
        tracker.dispatch(generation: 5, source: "http/flac/-", at: 57.091)
        tracker.firstPCM(at: 57.167)
        let line = tracker.firstAudio(generation: 5, at: 57.216) ?? ""
        print(line)
        expect(line.contains("totalMs=697"), "1058: 0.7 s with a warm proxy")
        expect(line.contains("engineEndMs=414"), "of which 0.41 s is the engine's padding")
        expect(line.contains("noticeMs=172"), "and 0.17 s the 300 ms poll")
        expect(line.contains("startMs=76"), "the load itself is fast")
        expect(line.contains("source=http/flac/-"), "with its source")
    }

    /// Build 1058 14:56: the AVPlayer route reports no decoder EOF.
    static func appleRouteIsAnEstimate() {
        var tracker = TransitionGapTracker()
        tracker.selection(generation: 13, automatic: true, from: "18Do3PRZYSU", to: "Es6yYN0iEj4", at: 47.764)
        tracker.dispatch(generation: 13, source: "file/m4a/-", at: 47.803)
        let line = tracker.firstAudio(generation: 13, at: 48.115) ?? ""
        print(line)
        expect(line.contains("estimate=true"), "no decoder EOF: the gap is at least what is shown")
        expect(line.contains("totalMs=351") && line.contains("engineEndMs=-"), "measured from Apollo's notice")
    }

    static func tapsCancelAndCarriersRetarget() {
        var tracker = TransitionGapTracker()
        tracker.selection(generation: 7, automatic: true, from: "a", to: "b", at: 10)
        tracker.selection(generation: 8, automatic: false, from: "b", to: "c", at: 11)
        expect(tracker.firstAudio(generation: 7, at: 12) == nil, "a tap cancels the measurement")
        expect(tracker.firstAudio(generation: 8, at: 12) == nil, "and a tap is never measured")

        // A Spotify row advances, then its carrier gets its own generation.
        tracker.selection(generation: 2, automatic: true, from: "a", to: "spotify:track:x", at: 20)
        tracker.selection(generation: 3, automatic: true, from: "a", to: "KgxOZD7KZKY", at: 20.026)
        tracker.dispatch(generation: 3, source: "file/m4a/-", at: 20.5)
        let line = tracker.firstAudio(generation: 3, at: 20.8) ?? ""
        expect(line.contains("gen=3") && line.contains("totalMs=800"), "the carrier keeps the row's notice")
        expect(line.contains("to=KgxOZD7KZKY"), "and names the carrier")

        // A retry dispatches again; the first dispatch stays.
        tracker.selection(generation: 9, automatic: true, from: "a", to: "b", at: 30)
        tracker.dispatch(generation: 9, source: "http/flac/-", at: 30.05)
        tracker.dispatch(generation: 9, source: "https/-/-", at: 30.6)
        let retried = tracker.firstAudio(generation: 9, at: 31.5) ?? ""
        expect(retried.contains("dispatchMs=50") && retried.contains("startMs=1450"), "a retry counts in the start")
    }

    static func staleEndsAreIgnored() {
        var tracker = TransitionGapTracker()
        tracker.decoderEOF(remaining: 1, at: 0)
        tracker.finishFired(at: 1.3)
        tracker.selection(generation: 4, automatic: true, from: "a", to: "b", at: 30)
        let line = tracker.firstAudio(generation: 4, at: 30.5) ?? ""
        expect(line.contains("estimate=true"), "an end from an earlier song is not this one's")
    }

    static func diagnosticValues() {
        let eof = "renderer.decoderEOF epoch=3 clock=230.157 timelineEnd=231.587 remaining=1.430 wantsPlay=true"
        expect(TransitionGapTracker.value(of: "remaining", in: eof) == 1.430, "remaining is read from the diagnostic")
        expect(TransitionGapTracker.value(of: "clock", in: eof) == 230.157, "and other keys too")
        expect(TransitionGapTracker.value(of: "missing", in: eof) == nil, "an absent key is nil")
    }

    static func endPolling() {
        expect(PlaybackEndPollPolicy.intervalMs(loggedPlaying: false, remaining: nil) == 60, "loading polls at 60 ms")
        expect(PlaybackEndPollPolicy.intervalMs(loggedPlaying: true, remaining: nil) == 300, "a live stream stays at 300 ms")
        expect(PlaybackEndPollPolicy.intervalMs(loggedPlaying: true, remaining: 40) == 300, "mid-song stays at 300 ms")
        expect(PlaybackEndPollPolicy.intervalMs(loggedPlaying: true, remaining: 2) == 50, "the last seconds poll at 50 ms")
        expect(PlaybackEndPollPolicy.intervalMs(loggedPlaying: true, remaining: -0.3) == 50, "and past the end too")
    }

    static func preparedSources() {
        expect(PreparedSourcePolicy.decision(age: 30, samePolicy: true) == .use, "a fresh source is used")
        expect(PreparedSourcePolicy.decision(age: 120, samePolicy: true) == .verifyFirst, "an older one is verified")
        expect(PreparedSourcePolicy.decision(age: 250, samePolicy: true) == .discard, "past 240 s it is resolved again")
        expect(PreparedSourcePolicy.decision(age: 10, samePolicy: false) == .discard, "a changed quality setting discards it")
        expect(PreparedSourcePolicy.decision(age: -1, samePolicy: true) == .discard, "a clock jump discards it")
    }

    static func expect(_ condition: Bool, _ message: String) {
        if !condition {
            print("FAIL: \(message)")
            exit(1)
        }
    }
}
