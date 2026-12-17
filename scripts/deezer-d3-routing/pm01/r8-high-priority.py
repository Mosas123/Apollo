#!/usr/bin/env python3
"""Coalesced canonical High: real registry, gate and provider race; no network."""
from pathlib import Path
import subprocess
import tempfile

manager = Path("Apollo/Audio/PlaybackManager.swift").read_text()
client = Path("Apollo/Core/MusicAddons/MusicAddonClient.swift").read_text()
assert 'promoteExisting:urgent' in manager
assert 'onPromotion:{ lossyPriority.promote() }' in manager
assert 'EclipseStreamGate.$lookupPriority.withValue(lossyPriority, operation:' in manager
assert 'key:key + (recovery?.keySuffix ?? "")' in manager
assert 'if promoteExisting { existing.onPromotion?() }' in manager
assert 'timeout: .seconds(20), operations: hasAddonAAC ? [jio, addon] : [jio]' in manager

harness = r'''
import Foundation
actor Latch {
    var continuation: CheckedContinuation<Void, Never>?
    var released = false
    var order: [Int] = []
    func wait() async {
        if released { return }
        await withCheckedContinuation { continuation = $0 }
    }
    func open() {
        released = true
        continuation?.resume()
        continuation = nil
    }
    func mark(_ id: Int) { order.append(id) }
}
@main struct Test {
    enum Failure: Error { case timeout }
    static func until(_ check: @Sendable () async -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if await check() { return }
            try await Task.sleep(for:.milliseconds(1))
        }
        throw Failure.timeout
    }
    static func main() async throws {
        for cancelWarm in [false,true] {
            for _ in 0..<24 {
                let gate = EclipseStreamGate(limit:1)
                let registry = SharedPlaybackResolution<Int>()
                let latch = Latch()
                let current = EclipseStreamGate.LookupPriority()
                let unrelated = EclipseStreamGate.LookupPriority()
                let joinUnused = EclipseStreamGate.LookupPriority()
                let holder = Task { try await gate.run { await latch.wait(); return 0 } }
                try await until { await gate.snapshot().active == 1 }
                let normal = Task {
                    try await gate.run(priority:.normal) { await latch.mark(1); return 1 }
                }
                try await until { await gate.snapshot().queued == 1 }
                let addon: @Sendable () async -> Int? = {
                    try? await gate.run(priority:.background) { await latch.mark(2); return 2 }
                }
                let warm = Task<Int, Error> {
                    try await registry.resolve(key:"id:metadata:config",onPromotion:{ current.promote() }) {
                        let r = await EclipseStreamGate.$lookupPriority.withValue(current) {
                            await FirstAvailablePlaybackRace.value(timeout:.seconds(10),operations:[addon])
                        }
                        guard let r else { throw CancellationError() }
                        return r
                    }
                }
                try await until { await gate.snapshot().queued == 2 }
                let other = Task {
                    try await registry.resolve(key:"id:metadata:other-config",onPromotion:{ unrelated.promote() }) {
                        try await EclipseStreamGate.$lookupPriority.withValue(unrelated) {
                            try await gate.run(priority:.background) { await latch.mark(3); return 3 }
                        }
                    }
                }
                try await until { await gate.snapshot().queued == 3 }
                let foreground = Task {
                    try await registry.resolve(key:"id:metadata:config",promoteExisting:true,
                        onPromotion:{ joinUnused.promote() }) {
                        fatalError("Foreground must not launch duplicate provider operation")
                    }
                }
                try await until { await registry.consumerCount(for:"id:metadata:config") == 2 }
                precondition(current.effective(.background) == .urgent)
                precondition(unrelated.effective(.background) == .background)
                precondition(joinUnused.effective(.background) == .background)
                if cancelWarm {
                    warm.cancel()
                    do { _ = try await warm.value; fatalError("Cancelled warm survived") }
                    catch is CancellationError {}
                    try await until { await registry.consumerCount(for:"id:metadata:config") == 1 }
                }
                await latch.open()
                _ = try await holder.value
                let f = try await foreground.value
                let n = try await normal.value
                let o = try await other.value
                precondition(f == 2 && n == 1 && o == 3)
                if !cancelWarm {
                    let w = try await warm.value
                    precondition(w == 2)
                }
                let order = await latch.order
                precondition(order == [2,1,3])
                try await until { await gate.snapshot().active == 0 }
                // A new epoch with the same key owns a fresh context.
                let replacement = EclipseStreamGate.LookupPriority()
                let value = try await registry.resolve(key:"id:metadata:config",
                        onPromotion:{ replacement.promote() }) {
                    precondition(replacement.effective(.background) == .background)
                    return 4
                }
                precondition(value == 4)
            }
        }
        print("R8_COALESCED_HIGH_PRIORITY_PASS rounds=48 cancelledWarm=24 exactKey=true noDuplicate=true freshEpoch=true providerRace=true")
    }
}
'''
with tempfile.TemporaryDirectory() as tmp:
    root=Path(tmp)
    (root/"Registry.swift").write_text("import Foundation\n"+manager[manager.index("actor SharedPlaybackResolution<"):])
    (root/"Gate.swift").write_text("import Foundation\n"+client[client.index("actor EclipseStreamGate {"):client.index("enum EclipsePreparationPolicy")])
    (root/"Test.swift").write_text(harness)
    subprocess.run(["swiftc","-swift-version","6","-warnings-as-errors","-parse-as-library",str(root/"Registry.swift"),str(root/"Gate.swift"),"Apollo/Audio/PlaybackIntentGuard.swift",str(root/"Test.swift"),"-o",str(root/"lab")],check=True)
    subprocess.run([str(root/"lab")],check=True)
