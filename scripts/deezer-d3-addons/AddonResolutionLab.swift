import Foundation

enum ResolutionLabFailure: Error { case assertion, transport }

@MainActor
final class Rig {
    let wanted = CatalogueRecordingRequest(catalogueID:"deezer:track:9",title:"GANG GANG",
        performers:["JACKBOYS","Sheck Wes"],album:"JACKBOYS",durationSeconds:240,isrc:"USSM12503074",explicit:true)
    let date = Date(timeIntervalSince1970:1000)
    var context: CatalogueAddonResolutionContext
    var clock: Date
    var calls = 0
    init() {
        context = .init(catalogueID:"deezer:track:9",selectionGeneration:UUID(),configurationRevision:1,
                        enabledKeys:["a"],mode:.lossless,preferHiRes:false,preferAtmos:false)
        clock = date
    }
    func change(mode: MusicQualityMode? = nil, revision:UInt64? = nil, keys:Set<String>? = nil,
                reselect:Bool = false, hiRes:Bool? = nil) {
        let c = context
        context = .init(catalogueID:c.catalogueID,selectionGeneration:reselect ? UUID() : c.selectionGeneration,
                        configurationRevision:revision ?? c.configurationRevision,enabledKeys:keys ?? c.enabledKeys,
                        mode:mode ?? c.mode,preferHiRes:hiRes ?? c.preferHiRes,preferAtmos:c.preferAtmos)
    }
    func track(artist:String = "JACKBOYS",key:String = "a") -> AddonTrack {
        .init(installationKey:key,type:"track",id:"provider:9",title:"GANG GANG",poster:nil,
              detail:nil,artist:artist,album:"JACKBOYS",durationSeconds:240,isrc:"USSM12503074")
    }
    func stream(bits:Int = 16, encrypted:Bool = false, expiry:Date? = nil, url:String = "https://example.invalid/audio") -> AddonStream {
        .init(kind:.url(URL(string:url)!),mimeType:"audio/flac",bitrate:900,qualityTier:"Lossless",
              isEncrypted:encrypted,sampleRateHz:44100,bitDepth:bits,expiresAt:expiry)
    }
    func receipt(_ t:CatalogueAddonResolutionTicket, stream:AddonStream? = nil, ref:AddonPlaybackRef? = nil, id:UUID? = nil) -> CatalogueAddonResolutionReceipt {
        .init(attemptID:id ?? t.attemptID,ref:ref ?? t.ref,stream:stream ?? self.stream())
    }
    func run(track:AddonTrack? = nil, expected:CatalogueAddonResolutionContext? = nil,
             exchange:@MainActor (CatalogueAddonResolutionTicket) async throws -> CatalogueAddonResolutionReceipt) async throws -> CatalogueBoundAddonResolution {
        try await CatalogueAddonResolution.resolve(request:wanted,track:track ?? self.track(),expected:expected ?? context,
            current:{self.context},now:{self.clock},exchange:{ ticket in
                self.calls += 1
                return try await exchange(ticket)
            })
    }
}

@main struct AddonResolutionLab {
    @MainActor static func require(_ ok:Bool) throws {
        guard ok else { throw ResolutionLabFailure.assertion }
    }
    @MainActor static func rejected(_ expected:CatalogueAddonResolutionError,_ body:@MainActor () async throws -> Void) async throws {
        do { try await body(); throw ResolutionLabFailure.assertion }
        catch let e as CatalogueAddonResolutionError { try require(e == expected) }
    }
    @MainActor static func test(_ name:String,_ body:@MainActor () async throws -> Void) async throws {
        try await body()
        print("PASS \(name)")
    }
    @MainActor static func main() async {
        do {
            try await test("one exact correlated CD request without Hi-Res") {
                let r = Rig()
                let out = try await r.run { t in
                    try require(t.ref.k == "a" && t.ref.t == "track" && t.ref.i == "provider:9")
                    try require(t.requestedQuality == .lossless && !t.allowHiRes && !t.allowAtmos && t.requireLossless)
                    return r.receipt(t)
                }
                try require(r.calls == 1 && out.provisional.evidence.catalogueID == r.wanted.catalogueID && out.provisional.qualityRank == 3 && out.request == r.wanted && out.context == r.context)
            }
            try await test("reject wrong metadata and disabled installation before exchange") {
                let r = Rig()
                for t in [r.track(artist:"Wrong"),r.track(key:"disabled")] {
                    try await rejected(.ineligibleTrack) { _ = try await r.run(track:t) { r.receipt($0) } }
                }
                r.change(mode:.off)
                try await rejected(.ineligibleTrack) { _ = try await r.run { r.receipt($0) } }
                try require(r.calls == 0)
            }
            try await test("stale snapshot before exchange") {
                let r = Rig(), old = r.context
                r.change(revision:2)
                try await rejected(.staleContext) { _ = try await r.run(expected:old) { r.receipt($0) } }
                try require(r.calls == 0)
            }
            try await test("reject late answer after selection or configuration changes") {
                for variant in 0..<3 {
                    let r = Rig()
                    try await rejected(.staleContext) {
                        _ = try await r.run { t in
                            await Task.yield()
                            if variant == 0 { r.change(reselect:true) }
                            else if variant == 1 { r.change(revision:2) }
                            else { r.change(keys:[]) }
                            return r.receipt(t)
                        }
                    }
                    try require(r.calls == 1)
                }
            }
            try await test("quality context changes during resolution") {
                let r = Rig()
                try await rejected(.staleContext) {
                    _ = try await r.run { t in
                        r.change(hiRes:true)
                        return r.receipt(t)
                    }
                }
                try require(r.calls == 1)
            }
            try await test("attempt ID and full addon reference must correlate") {
                for variant in 0..<4 {
                    let r = Rig()
                    try await rejected(.mismatchedReceipt) {
                        _ = try await r.run { t in
                            switch variant {
                            case 0: return r.receipt(t,id:UUID())
                            case 1: return r.receipt(t,ref:.init(k:"b",t:t.ref.t,i:t.ref.i))
                            case 2: return r.receipt(t,ref:.init(k:t.ref.k,t:"music",i:t.ref.i))
                            default: return r.receipt(t,ref:.init(k:t.ref.k,t:t.ref.t,i:"other"))
                            }
                        }
                    }
                    try require(r.calls == 1)
                }
            }
            try await test("actual returned quality and encryption remain gated") {
                let r = Rig()
                for stream in [r.stream(bits:24),r.stream(encrypted:true)] {
                    try await rejected(.rejectedStream) { _ = try await r.run { r.receipt($0,stream:stream) } }
                }
                try require(r.calls == 2)
            }
            try await test("expiry measured after await and URL syntax gate") {
                let r = Rig()
                try await rejected(.rejectedStream) {
                    _ = try await r.run { t in
                        let stream = r.stream(expiry:r.date.addingTimeInterval(1))
                        r.clock = r.date.addingTimeInterval(2)
                        return r.receipt(t,stream:stream)
                    }
                }
                for url in ["file:///tmp/audio","https://u:p@example.invalid/a"] {
                    try await rejected(.rejectedStream) { _ = try await r.run { r.receipt($0,stream:r.stream(url:url)) } }
                }
                try require(r.calls == 3)
            }
            try await test("transport error propagates without retry") {
                let r = Rig()
                do { _ = try await r.run { _ in throw ResolutionLabFailure.transport }; throw ResolutionLabFailure.assertion }
                catch ResolutionLabFailure.transport {}
                try require(r.calls == 1)
            }
            try await test("cancelled late answer is discarded") {
                let task = Task { @MainActor in
                    let r = Rig()
                    do {
                        _ = try await r.run { t in
                            withUnsafeCurrentTask { $0?.cancel() }
                            return r.receipt(t)
                        }
                        throw ResolutionLabFailure.assertion
                    } catch is CancellationError { try require(r.calls == 1) }
                }
                try await task.value
            }
            print("D3.3B PASS: 10/10 cases")
        } catch { print("D3.3B FAIL \(error)"); exit(1) }
    }
}
