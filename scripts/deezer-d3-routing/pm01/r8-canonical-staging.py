#!/usr/bin/env python3
"""Offline R8 canonical staging policy, exact source provenance and production wiring."""
from pathlib import Path
import tempfile
import subprocess

manager = Path("Apollo/Audio/PlaybackManager.swift").read_text()
controller = Path("Apollo/Audio/PlayerController/PlayerController.swift").read_text()
prebuffer = Path("Apollo/Audio/StreamPrebuffer.swift").read_text()
assert "localCheck = await canonicalM4AURLIfRequired(for:videoId,result:audioResult" in manager
assert "staging = await self.canonicalM4AURLIfRequired(for:next.videoId,result:source.result)" in manager
assert "!staging.required || staging.url != nil" in manager
assert "if prebufferedURL == nil, needsLocalM4A, proxyInfo == nil" in manager
assert "canonicalSourceURL: canonical && prebufferedURL != nil ? audioResult.streamUrl : nil" in manager
assert "canonicalSourceURL: canonicalNext && staging.url != nil ? source.result.streamUrl : nil" in manager
assert "expectedSelectionGeneration: expectedGeneration" in manager
assert "activeStagedCarrier?.failedSource(videoId:videoId,playbackURL:failedStreamURL)" in controller
assert "preparedStagedCarrier?.matches(videoId:videoId,playbackURL:track.url.absoluteString)" in controller
assert "await StreamPrebuffer.shared.invalidateCanonicalStaging(videoId:videoId,sourceURL:recovery.failedURL)" in manager
assert "guard inflight[videoId]?.token == token else { return }" in prebuffer
assert "to: attemptFile" in prebuffer
method = manager[manager.index("    private func canonicalM4AURLIfRequired("):manager.index("    /// Optional mid-track upgrade")]
method = method.replace("private func canonicalM4AURLIfRequired(","func canonicalM4AURLIfRequired(",1)
harness = r'''
import Foundation
struct PlaybackResult: Sendable {
    let videoId: String
    let streamUrl: String
    let mimeType: String
    let clientName: String
    var duration: Int? = 180
}
enum PlaybackPerf {
    static func now() -> Double { 0 }
    static func elapsedMs(since: Double) -> Int { 0 }
}
enum Log {
    struct Logger { func info(_ text: String) {} }
    static var perf: Logger { Logger() }
}
actor LocalAudioProxy {
    static let shared = LocalAudioProxy()
    nonisolated static func shouldProxyChunks(mimeType: String,remoteURL: URL) -> Bool { false }
    func warmPrefix(videoId: String,result: PlaybackResult) {}
}
actor PlaybackManager {
    private(set) var calls: [(String,String,Double)] = []
    func localM4AURLIfRequired(for videoId: String,result: PlaybackResult,timeoutSeconds: Double,generation: Int?) async -> (url: URL?,required: Bool) {
        calls.append((videoId,result.streamUrl,timeoutSeconds))
        if result.streamUrl.contains("failed") { return (nil,true) }
        return (URL(fileURLWithPath:"/tmp/staged.m4a"),true)
    }
'''
test = r'''
}
@main struct Test {
    static func main() async {
        let id = "deezer:track:42", other = "deezer:track:43"
        let remote = "https://example.invalid/audio?token=a"
        let otherRemote = "https://example.invalid/audio?token=b"
        let manager = PlaybackManager()
        let a = PlaybackResult(videoId:id,streamUrl:remote,mimeType:"audio/mp4",clientName:"addon")
        let staged = await manager.canonicalM4AURLIfRequired(for:id,result:a)
        precondition(staged.required && staged.url?.isFileURL == true)
        let b = PlaybackResult(videoId:id,streamUrl:otherRemote,mimeType:"audio/aac",clientName:"addon")
        let alternate = await manager.canonicalM4AURLIfRequired(for:id,result:b)
        precondition(alternate.required && alternate.url != nil)
        let failed = PlaybackResult(videoId:id,streamUrl:"https://example.invalid/failed",mimeType:"audio/mp4",clientName:"addon")
        let unavailable = await manager.canonicalM4AURLIfRequired(for:id,result:failed)
        precondition(unavailable.required && unavailable.url == nil)
        let controls: [PlaybackResult] = [
            .init(videoId:id,streamUrl:"https://example.invalid/track.mp4",mimeType:"audio/mp4",clientName:"jiosaavn"),
            .init(videoId:id,streamUrl:remote,mimeType:"audio/flac",clientName:"addon"),
            .init(videoId:id,streamUrl:remote,mimeType:"application/vnd.apple.mpegurl",clientName:"addon"),
            .init(videoId:id,streamUrl:"https://example.invalid/audio?mime=audio%2Fmp4",mimeType:"audio/mp4",clientName:"addon"),
            .init(videoId:id,streamUrl:"file:///tmp/track.m4a",mimeType:"audio/mp4",clientName:"addon"),
            .init(videoId:other,streamUrl:remote,mimeType:"audio/mp4",clientName:"addon")
        ]
        for result in controls {
            let control = await manager.canonicalM4AURLIfRequired(for:id,result:result)
            precondition(!control.required && control.url == nil)
        }
        let calls = await manager.calls
        precondition(calls.count == 3 && calls.allSatisfy { $0.2 == 5.0 })
        let key = StreamPrebuffer.canonicalCacheID(videoId:id,sourceURL:remote)
        precondition(calls[0].0 == key && key == StreamPrebuffer.canonicalCacheID(videoId:id,sourceURL:remote))
        precondition(calls[1].0 != key && !key.contains("token="))
        precondition(key != StreamPrebuffer.canonicalCacheID(videoId:other,sourceURL:remote))
        let local = staged.url!
        let provenance = StagedCatalogueCarrier(videoId:id,playbackURL:local,sourceURL:remote)!
        precondition(provenance.failedSource(videoId:id,playbackURL:local.absoluteString) == remote)
        precondition(provenance.failedSource(videoId:other,playbackURL:local.absoluteString) == nil)
        precondition(provenance.failedSource(videoId:id,playbackURL:"file:///tmp/other.m4a") == nil)
        precondition(StagedCatalogueCarrier(videoId:id,playbackURL:local,sourceURL:"file:///tmp/remote.m4a") == nil)
        print("R8_CANONICAL_STAGING_PASS required=2 failedClosed=1 directControls=6 exactSourceKeys=true remoteFailureProvenance=true")
    }
}
'''
with tempfile.TemporaryDirectory() as tmp:
    path=Path(tmp)
    swift=path/"Staging.swift"
    swift.write_text(harness+method+test)
    files=["Apollo/Core/Metadata/TextMatch.swift","Apollo/Core/Metadata/MusicRecordingSelectionPolicy.swift","Apollo/Audio/PlaybackIntentGuard.swift","Apollo/Audio/StreamPrebuffer.swift","Apollo/Services/LocalAudioFilePolicy.swift"]
    subprocess.run(["swiftc","-swift-version","6","-warnings-as-errors","-parse-as-library",*files,str(swift),"-o",str(path/"lab")],check=True)
    subprocess.run([str(path/"lab")],check=True)
