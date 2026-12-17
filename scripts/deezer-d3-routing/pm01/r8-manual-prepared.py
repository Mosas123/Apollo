#!/usr/bin/env python3
"""Canonical native manual skip ownership: real adapter method + mocked renderer."""
from pathlib import Path
import subprocess, tempfile

manager = Path("Apollo/Audio/PlaybackManager.swift").read_text()
controller = Path("Apollo/Audio/PlayerController/PlayerController.swift").read_text()
now = Path("Apollo/Audio/NowPlaying.swift").read_text()
adapter = Path("Apollo/Audio/Apolo/ApoloAudioBackend.swift").read_text()
assert 'if !automatic, PlayerController.shared.tryManualPreparedCatalogueNext() { return }\n        queueIndex += 1' in now
assert 'guard hasNext, queueSongs[queueIndex + 1].videoId == videoId else { return }' in now
assert 'backend.skipToPreparedNext()' in controller
assert 'canAdvanceQueueAutomatically, isBackendAlignedWithSelection' in controller
assert '!backend.usesLibavcodecRoute' in controller
assert 'DownloadManager.shared.isLoaded' in controller and '!DownloadManager.shared.isDownloaded' in controller
assert 'preparedManualEnqueueCount == 1' in controller
assert 'NowPlaying.shared.playbackGeneration == expectedSelectionGeneration' in controller
assert 'prepared.result.videoId == videoId, prepared.url == track.url' in controller
assert 'now.currentResult = prepared.result' in controller
assert 'preparedSource: preparedSource' in manager
assert '["jiosaavn","addon"].contains(source.result.clientName.lowercased())' in manager
method = next(line for line in adapter.splitlines() if 'func skipToPreparedNext()' in line)
harness = '''
import Foundation
final class MockEngine {
    var ready = true
    var openCount = 1
    var skipCount = 0
    func skipToPreparedNext() -> Bool {
        guard ready else { return false }
        skipCount += 1
        ready = false
        return true
    }
    func ordinaryReload() { openCount += 1 }
}
final class Adapter {
    let engine = MockEngine()
''' + method + '''
}
@main struct Test {
    static func main() {
        let a = "deezer:track:1", b = "deezer:track:2"
        let owner = PreparedCatalogueOwnership(currentID:a,nextID:b,generation:8,queueIndex:3,
            metadata:["recording"],configuration:["high","rev1"],preparedAt:10,lifetime:90)
        func allowed(current: String? = "deezer:track:1", next: String? = "deezer:track:2", gen: Int = 8, index: Int = 3,
                     metadata: [String] = ["recording"], config: [String] = ["high","rev1"], now: Double = 11) -> Bool {
            owner.allows(currentID:current,nextID:next,generation:gen,queueIndex:index,
                         metadata:metadata,configuration:config,now:now)
        }
        precondition(allowed())
        precondition(!allowed(current:b))
        precondition(!allowed(next:a))
        precondition(!allowed(next:nil))
        precondition(!allowed(gen:10))
        precondition(!allowed(index:4))
        precondition(!allowed(metadata:["different edition"]))
        precondition(!allowed(config:["lossless","rev1"]))
        precondition(!allowed(config:["high","rev2"]))
        precondition(!allowed(now:100))
        precondition(!allowed(now:9))
        let native = Adapter()
        precondition(native.skipToPreparedNext())
        precondition(native.engine.openCount == 1 && native.engine.skipCount == 1)
        if !native.skipToPreparedNext() { native.engine.ordinaryReload() }
        precondition(native.engine.openCount == 2 && native.engine.skipCount == 1)
        print("R8_MANUAL_PREPARED_PASS ownership=10 nativeReuse=mocked ordinaryFallback=true adapterMethod=actual")
    }
}
'''
with tempfile.TemporaryDirectory() as tmp:
    path=Path(tmp)
    swift=path/"Manual.swift"
    swift.write_text(harness)
    subprocess.run(["swiftc","-swift-version","6","-warnings-as-errors","-parse-as-library",
                    "Apollo/Audio/PlaybackIntentGuard.swift",str(swift),"-o",str(path/"lab")],check=True)
    subprocess.run([str(path/"lab")],check=True)
