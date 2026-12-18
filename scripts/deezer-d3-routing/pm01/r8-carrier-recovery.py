#!/usr/bin/env python3
"""Compile exact scoped failure policy and addon URL cache; assert controller ownership."""
from pathlib import Path
import subprocess
import tempfile

manager = Path("Apollo/Audio/PlaybackManager.swift").read_text()
controller = Path("Apollo/Audio/PlayerController/PlayerController.swift").read_text()
now = Path("Apollo/Audio/NowPlaying.swift").read_text()
addon = Path("Apollo/Core/MusicAddons/AddonSourceResolver.swift").read_text()
assert controller.count("finishAudioFailure(videoId: videoId, failedStreamURL: url.absoluteString)") == 2
assert "stopped(videoId: videoId, isEof: false, failedStreamURL: failedStreamURL)" in controller
assert "failedCatalogueURL: failedStreamURL" in now
assert "lastFailureAt[videoId] = Date()" in now
assert "key:key + (recovery?.keySuffix" in manager
assert "bypassCache:recovery != nil" in manager
assert "request.policy.useCache = false" in manager
assert "request.policy.expiredCacheFallback = false" in manager
assert "resolutionRegistry.cancelMatching(prefix: resolutionKey(videoId: videoId, forDownload: false) + \":\")" in manager
assert "catalogueFallbackCache.filter { $0.value.result.videoId != videoId }" in manager
assert "await invalidateCanonicalJio(videoId: videoId)" in manager
assert "await AddonMatchCache.shared.removeFailedURL(recovery.failedURL)" in manager
assert addon.count("CatalogueRecoveryContext.attempt(for: song.videoId) == nil") == 2
assert addon.count("acceptsRecoveryStream(stream)") == 3  # two carrier gates and one diagnostic
scope = manager[manager.index("enum CatalogueRecoveryContext {"):manager.index("// MARK: - Shared resolution lifecycle")]
start = addon.index("    private static func acceptsRecoveryStream(")
end = addon.index("    private static func resolveLossy(", start)
guard = addon[start:end].replace("private static func","static func",1)
cache = addon[addon.index("actor AddonMatchCache {"):addon.index("/// Album track lists per addon")]
harness = r'''
import Foundation
struct AddonTrack: Sendable, Equatable { let id: String }
struct AddonStream: Sendable {
    enum Kind: Sendable { case url(URL), other }
    let kind: Kind
    var isEncrypted: Bool { false }
    func isFresh(at: Date) -> Bool { true }
}
enum AddonSourceResolver {
    struct Match: Sendable { let track: AddonTrack; let stream: AddonStream; var verifiedURL: URL? = nil }
'''
test = r'''
@main struct Lab {
    static func main() async {
        let url = "https://example.invalid/broken?token=opaque"
        let good = "https://example.invalid/new"
        let id = "deezer:track:42"
        let attempt = CatalogueRecoveryContext.Attempt(videoId:id,failedURL:url)!
        let other = CatalogueRecoveryContext.Attempt(videoId:id,failedURL:url)!
        precondition(attempt.keySuffix != other.keySuffix && !attempt.keySuffix.contains("opaque"))
        precondition(CatalogueRecoveryContext.Attempt(videoId:id,failedURL:"file:///tmp/local") == nil)
        let badStream = AddonStream(kind:.url(URL(string:url)!))
        let goodStream = AddonStream(kind:.url(URL(string:good)!))
        precondition(AddonSourceResolver.acceptsRecoveryStream(badStream))
        await CatalogueRecoveryContext.$current.withValue(attempt) {
            let inherited = Task { AddonSourceResolver.acceptsRecoveryStream(badStream) }
            let accepted = await inherited.value
            precondition(!accepted && AddonSourceResolver.acceptsRecoveryStream(goodStream))
            precondition(CatalogueRecoveryContext.attempt(for:"deezer:track:43") == nil)
        }
        precondition(CatalogueRecoveryContext.current == nil)
        let cache = AddonMatchCache()
        await cache.store(.init(track:.init(id:"bad"),stream:badStream),for:"failed")
        await cache.store(.init(track:.init(id:"ok"),stream:goodStream),for:"unrelated")
        await cache.removeFailedURL(url)
        let removed = await cache.get("failed")
        let retained = await cache.get("unrelated")
        let recent = await cache.recentTrack("failed")
        precondition(removed == nil && retained?.track.id == "ok" && recent?.id == "bad")
        await cache.store(.init(track:.init(id:"redirected"),stream:goodStream,verifiedURL:URL(string:url)),for:"redirected")
        await cache.removeFailedURL(url)
        let redirected = await cache.get("redirected")
        precondition(redirected == nil)
        print("R8_CARRIER_RECOVERY_PASS urlOwnership=true attemptIsolation=true exactCacheEviction=true retainedTrack=true")
    }
}
'''
with tempfile.TemporaryDirectory() as tmp:
    path = Path(tmp)
    swift = path/"Recovery.swift"
    swift.write_text(harness + guard + "\n}\n" + cache + scope + test)
    subprocess.run(["swiftc","-swift-version","6","-warnings-as-errors","-parse-as-library",str(swift),"-o",str(path/"lab")],check=True)
    subprocess.run([str(path/"lab")],check=True)
