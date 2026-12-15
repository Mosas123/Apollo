import Foundation
import AVFoundation
import AudioToolbox

enum HandoffLabError: Error { case assertion }

@MainActor
final class HandoffRig {
    let now = Date(timeIntervalSince1970: 1000)
    let evidence: DeezerRecordingEvidence
    var selected: SongItem
    var context: CatalogueAddonResolutionContext
    init() throws {
        let json = #"{"id":9,"title":"GANG GANG","duration":240,"explicit_lyrics":true,"isrc":"USSM12503074","artist":{"id":2,"name":"JACKBOYS"},"album":{"id":7,"title":"JACKBOYS","cover_xl":"https://example.invalid/cover.jpg"},"contributors":[{"id":3,"name":"Sheck Wes","role":"Featured"}]}"#
        let detail = try DeezerDetailParser.parse(DeezerTrackDetail.self, data:Data(json.utf8),expectedID:9)
        evidence = try DeezerRecordingEvidence(detail:detail,expectedID:9)
        selected = try DeezerCatalogueUIMapper.song(from:evidence.catalogueTrack)
        context = .init(catalogueID:evidence.catalogueID,selectionGeneration:UUID(),
            configurationRevision:1,enabledKeys:["a"],mode:.lossless,preferHiRes:false,preferAtmos:false)
    }
    func resolve(id:String = "provider:track:9", request:CatalogueRecordingRequest? = nil) async throws -> CatalogueBoundAddonResolution {
        let track = AddonTrack(installationKey:"a",type:"track",id:id,title:"GANG GANG",poster:nil,
            detail:nil,artist:"JACKBOYS",album:"JACKBOYS",durationSeconds:242,isrc:"USSM12503074")
        return try await CatalogueAddonResolution.resolve(request:request ?? evidence.carrierRequest,track:track,
            expected:context,current:{self.context},now:{self.now},exchange:{ t in
                let stream = AddonStream(kind:.url(URL(string:"https://example.invalid/audio?temporary=fixture")!),
                    mimeType:"audio/flac",bitrate:900,qualityTier:"Lossless",sampleRateHz:44100,bitDepth:16,
                    expiresAt:self.now.addingTimeInterval(5))
                return .init(attemptID:t.attemptID,ref:t.ref,stream:stream)
            })
    }
    func prepare(_ r:CatalogueBoundAddonResolution, now:Date? = nil) throws -> DeezerPreparedCarrierHandoff {
        try DeezerCarrierHandoff.prepare(selected:selected,evidence:evidence,resolution:r,current:context,now:now ?? self.now)
    }
    func change(revision:UInt64? = nil, generation:Bool = false, mode:MusicQualityMode? = nil) {
        let c = context
        context = .init(catalogueID:c.catalogueID,selectionGeneration:generation ? UUID() : c.selectionGeneration,
            configurationRevision:revision ?? c.configurationRevision,enabledKeys:c.enabledKeys,
            mode:mode ?? c.mode,preferHiRes:c.preferHiRes,preferAtmos:c.preferAtmos)
    }
}

@main struct CarrierHandoffLab {
    @MainActor static func check(_ ok:Bool) throws { guard ok else { throw HandoffLabError.assertion } }
    @MainActor static func rejected(_ expected:DeezerCarrierHandoffError,_ body:() throws -> Void) throws {
        do { try body(); throw HandoffLabError.assertion }
        catch let e as DeezerCarrierHandoffError { try check(e == expected) }
    }
    @MainActor static func test(_ name:String,_ body:@MainActor () async throws -> Void) async throws {
        try await body()
        print("PASS \(name)")
    }
    @MainActor static func main() async {
        do {
            try await test("catalogue identity and opaque carrier remain separate") {
                let r = try HandoffRig(), b = try await r.resolve()
                let p = try r.prepare(b)
                let ref = AddonPlaybackID.decode(p.carrierID.playbackID)
                try check(p.catalogueID == "deezer:track:9" && p.catalogueSong.catalogID == p.catalogueID)
                try check(ref?.k == "a" && ref?.i == "provider:track:9" && p.attemptID == b.attemptID)
                try check(p.qualityRank == 3 && p.context == r.context)
            }
            try await test("canonical detail restores artwork credits duration and flags") {
                let r = try HandoffRig()
                r.selected.title = "Old search title"
                r.selected.thumbnailUrl = "https://example.invalid/stale.jpg"
                r.selected.duration = 100
                r.selected.sourceAttribution = "Old provider"
                let p = try r.prepare(await r.resolve())
                try check(p.catalogueSong.title == "GANG GANG" && p.catalogueSong.duration == 240)
                try check(p.catalogueSong.artists.map(\.name) == ["JACKBOYS","Sheck Wes"] &&
                    p.catalogueSong.albumId == "deezer:album:7" && p.catalogueSong.isExplicit &&
                    p.catalogueSong.isrc == "USSM12503074")
                try check(p.catalogueSong.thumbnailUrl == "https://example.invalid/cover.jpg" && p.catalogueSong.sourceAttribution == nil)
            }
            try await test("selection-local annotations survive without carrier substitution") {
                let r = try HandoffRig()
                r.selected.playlistId = "deezer:playlist:11"
                r.selected.likeStatus = "LIKE"
                r.selected.stationReason = "fixture reason"
                let p = try r.prepare(await r.resolve())
                try check(p.catalogueSong.playlistId == r.selected.playlistId &&
                    p.catalogueSong.likeStatus == r.selected.likeStatus && p.catalogueSong.stationReason == r.selected.stationReason)
            }
            try await test("different carrier attempts preserve one canonical key") {
                let r = try HandoffRig()
                let p = try r.prepare(await r.resolve(id:"one"))
                let q = try r.prepare(await r.resolve(id:"two"))
                try check(p.catalogueSong == q.catalogueSong && p.carrierID != q.carrierID && p.attemptID != q.attemptID)
            }
            try await test("malformed or wrong selection cannot receive a carrier") {
                let r = try HandoffRig(), b = try await r.resolve()
                for id in ["deezer:track:10","deezer:track:09","AAAAAAAAAAA","deezer:album:9"] {
                    r.selected.videoId = id
                    try rejected(.invalidSelection) { _ = try r.prepare(b) }
                }
            }
            try await test("nonmusic video and conflicting catalogue provenance rejected") {
                let r = try HandoffRig(), b = try await r.resolve()
                let original = r.selected
                r.selected.contentKind = .episode
                try rejected(.invalidSelection) { _ = try r.prepare(b) }
                r.selected = original; r.selected.recordingPreference = .musicVideo
                try rejected(.invalidSelection) { _ = try r.prepare(b) }
                r.selected = original; r.selected.catalogID = "deezer:track:10"
                try rejected(.invalidSelection) { _ = try r.prepare(b) }
            }
            try await test("reselected song and changed configuration invalidate bound attempt") {
                for variant in 0..<3 {
                    let r = try HandoffRig(), b = try await r.resolve()
                    if variant == 0 { r.change(generation:true) }
                    else if variant == 1 { r.change(revision:2) }
                    else { r.change(mode:.cd) }
                    try rejected(.staleContext) { _ = try r.prepare(b) }
                }
            }
            try await test("changed recording request cannot reuse bound attempt") {
                let r = try HandoffRig()
                let q = r.evidence.carrierRequest
                let changed = CatalogueRecordingRequest(catalogueID:q.catalogueID,title:q.title,performers:q.performers,
                    album:q.album,durationSeconds:241,isrc:q.isrc,explicit:q.explicit)
                let b = try await r.resolve(request:changed)
                try rejected(.evidenceChanged) { _ = try r.prepare(b) }
            }
            try await test("expiry rechecked at handoff") {
                let r = try HandoffRig(), b = try await r.resolve()
                try rejected(.expiredOrIneligible) { _ = try r.prepare(b,now:r.now.addingTimeInterval(5)) }
            }
            try await test("canonical row encodes without temporary URL and remains blocked") {
                let r = try HandoffRig()
                let p = try r.prepare(await r.resolve())
                let data = try JSONEncoder().encode(p.catalogueSong)
                let roundTrip = try JSONDecoder().decode(SongItem.self,from:data)
                try check(roundTrip == p.catalogueSong && !String(decoding:data,as:UTF8.self).contains("temporary"))
                try check(DeezerPlaybackBoundary.blocksLegacyPlayback(playbackID:roundTrip.videoId,catalogueID:roundTrip.catalogID))
                try check(DeezerPlaybackBoundary.blocksLegacyPlayback(playbackID:p.carrierID.playbackID,catalogueID:roundTrip.catalogID))
            }
            try await test("independent ApolloTube candidate uses canonical metadata") {
                let r = try HandoffRig(), f = PreparationFixture()
                r.change(mode:.auto)
                r.selected.title = "Stale title"
                let p = try await f.preparation.prepare(selected:r.selected,source:.apolloTube,
                    expected:r.context,current:{r.context},search:{ q, limit in
                        try check(q.title == "GANG GANG" && q.isrc == "USSM12503074" && limit == 50)
                        return [candidate()]
                    })
                try check(p.catalogueSong.title == "GANG GANG" && p.catalogueSong.videoId == "deezer:track:9")
                try check(p.carrier.carrierID.playbackID == "AAAAAAAAAAA")
                try check(DeezerPlaybackBoundary.blocksLegacyPlayback(playbackID:p.carrier.carrierID.playbackID,catalogueID:p.catalogueSong.catalogID))
            }
            try await test("JioSaavn candidate must belong to selected source") {
                let r = try HandoffRig(), f = PreparationFixture()
                r.change(mode:.high)
                let p = try await f.preparation.prepare(selected:r.selected,source:.jioSaavn,
                    expected:r.context,current:{r.context},search:{ _, _ in
                        [candidate(),candidate(id:"jiosaavn:track9",kind:.declaredAudio)]
                    })
                try check(p.carrier.carrierID.playbackID == "jiosaavn:track9")
            }
            try await test("lossless and CD never admit unverified lossy carriers") {
                for mode in [MusicQualityMode.lossless,.cd] {
                    let r = try HandoffRig(), f = PreparationFixture()
                    r.change(mode:mode)
                    try await preparationRejected(.ineligibleQuality) {
                        _ = try await f.preparation.prepare(selected:r.selected,source:.apolloTube,
                            expected:r.context,current:{r.context},search:{ _, _ in throw HandoffLabError.assertion })
                    }
                    let calls = await f.calls
                    try check(calls == 0)
                }
            }
            try await test("off permits base ApolloTube but blocks Jio upgrade") {
                let r = try HandoffRig(), f = PreparationFixture()
                r.change(mode:.off)
                try await preparationRejected(.ineligibleQuality) {
                    _ = try await f.preparation.prepare(selected:r.selected,source:.jioSaavn,
                        expected:r.context,current:{r.context},search:{ _, _ in throw HandoffLabError.assertion })
                }
                let p = try await f.preparation.prepare(selected:r.selected,source:.apolloTube,
                    expected:r.context,current:{r.context},search:{ _, _ in [candidate()] })
                try check(p.carrier.carrierID.playbackID == "AAAAAAAAAAA")
            }
            try await test("ambiguity and contradictory duplicate IDs fail closed") {
                let r = try HandoffRig(), f = PreparationFixture()
                r.change(mode:.auto)
                for (rows,error) in [
                    ([candidate(),candidate(id:"BBBBBBBBBBB")],DeezerIndependentPreparationError.ambiguousMatch),
                    ([candidate(),candidate(title:"Wrong song")],.noMatch),
                    ([candidate(title:"Wrong song")],.noMatch)
                ] {
                    try await preparationRejected(error) {
                        _ = try await f.preparation.prepare(selected:r.selected,source:.apolloTube,
                            expected:r.context,current:{r.context},search:{ _, _ in rows })
                    }
                }
            }
            try await test("candidate admission bounded and selection rechecked after await") {
                let r = try HandoffRig(), f = PreparationFixture()
                r.change(mode:.auto)
                try await preparationRejected(.tooManyCandidates) {
                    _ = try await f.preparation.prepare(selected:r.selected,source:.apolloTube,
                        expected:r.context,current:{r.context},search:{ _, _ in Array(repeating:candidate(),count:51) })
                }
                try await preparationRejected(.staleContext) {
                    _ = try await f.preparation.prepare(selected:r.selected,source:.apolloTube,
                        expected:r.context,current:{r.context},search:{ _, _ in
                            r.change(generation:true)
                            return [candidate()]
                        })
                }
            }
            try await test("invalid or cancelled selection never loads metadata") {
                let r = try HandoffRig(), f = PreparationFixture()
                r.change(mode:.auto)
                var wrong = r.selected
                wrong.videoId = "deezer:track:10"
                let invalid = wrong
                try await preparationRejected(.invalidSelection) {
                    _ = try await f.preparation.prepare(selected:invalid,source:.apolloTube,
                        expected:r.context,current:{r.context},search:{ _, _ in throw HandoffLabError.assertion })
                }
                let task = Task { @MainActor in
                    withUnsafeCurrentTask { $0?.cancel() }
                    do {
                        _ = try await f.preparation.prepare(selected:r.selected,source:.apolloTube,
                            expected:r.context,current:{r.context},search:{ _, _ in throw HandoffLabError.assertion })
                        throw HandoffLabError.assertion
                    } catch is CancellationError {}
                }
                try await task.value
                let calls = await f.calls
                try check(calls == 0)
            }
            try await test("canonical metadata denial stops independent source") {
                let r = try HandoffRig(), f = PreparationFixture(deny:true)
                r.change(mode:.auto)
                do {
                    _ = try await f.preparation.prepare(selected:r.selected,source:.apolloTube,
                        expected:r.context,current:{r.context},search:{ _, _ in throw HandoffLabError.assertion })
                    throw HandoffLabError.assertion
                } catch DeezerHTTPError.http(403) {}
            }
            try await test("addon path uses canonical evidence and CD quality without HiRes") {
                let r = try HandoffRig(), f = PreparationFixture()
                r.change(mode:.cd)
                let t = AddonTrack(installationKey:"a",type:"track",id:"provider:track:9",title:"GANG GANG",poster:nil,
                    detail:nil,artist:"JACKBOYS",album:"JACKBOYS",durationSeconds:242,isrc:"USSM12503074")
                let p = try await f.preparation.prepareAddon(selected:r.selected,track:t,expected:r.context,
                    current:{r.context},now:{r.now},exchange:{ ticket in
                        try check(ticket.requireLossless && !ticket.allowHiRes)
                        return .init(attemptID:ticket.attemptID,ref:ticket.ref,
                            stream:AddonStream(kind:.url(URL(string:"https://example.invalid/audio")!),
                                mimeType:"audio/flac",bitrate:900,qualityTier:"Lossless",sampleRateHz:44100,bitDepth:16,
                                expiresAt:r.now.addingTimeInterval(5)))
                    })
                try check(p.catalogueID == "deezer:track:9" && AddonPlaybackID.decode(p.carrierID.playbackID)?.k == "a")
            }
            try await test("disabled addon does not load metadata") {
                let r = try HandoffRig(), f = PreparationFixture()
                r.change(mode:.off)
                let t = AddonTrack(installationKey:"a",type:"track",id:"provider:track:9",title:"GANG GANG",poster:nil,
                    detail:nil,artist:"JACKBOYS",album:"JACKBOYS",durationSeconds:242,isrc:"USSM12503074")
                do {
                    _ = try await f.preparation.prepareAddon(selected:r.selected,track:t,expected:r.context,
                        current:{r.context},now:{r.now},exchange:{ _ in throw HandoffLabError.assertion })
                    throw HandoffLabError.assertion
                } catch CatalogueAddonResolutionError.ineligibleTrack {}
                let calls = await f.calls
                try check(calls == 0)
            }
            try await test("real ApolloTube model bridge preserves canonical ID and accepts duplicate shelves") {
                let r = try HandoffRig(), f = PreparationFixture()
                r.change(mode:.auto)
                var carrier = r.selected
                carrier.videoId = "AAAAAAAAAAA"
                carrier.catalogID = nil
                carrier.musicVideoType = "MUSIC_VIDEO_TYPE_ATV"
                let row = carrier
                let p = try await f.preparation.prepareApolloTube(selected:r.selected,expected:r.context,
                    current:{r.context},search:{ query, limit in
                        try check(query.contains("JACKBOYS") && query.contains("GANG GANG") && limit == 50)
                        return [SearchSection(title:"Top result",items:[.song(row)]),
                                SearchSection(title:"Songs",items:[.song(row)])]
                    })
                try check(p.catalogueSong.videoId == "deezer:track:9" && p.carrier.carrierID.playbackID == "AAAAAAAAAAA")
            }
            try await test("ApolloTube video and unknown typing not promoted") {
                let r = try HandoffRig()
                var row = r.selected
                row.videoId = "AAAAAAAAAAA"
                for type in ["MUSIC_VIDEO_TYPE_OMV","MUSIC_VIDEO_TYPE_UGC",nil] {
                    row.musicVideoType = type
                    let rows = try DeezerIndependentSourceAdapter.apolloTube([.init(title:"Songs",items:[.song(row)])],limit:50)
                    try check(rows.count == 1 && rows[0].kind != .studioAudio && rows[0].explicit == nil)
                }
                row.musicVideoType = "MUSIC_VIDEO_TYPE_ATV"
                row.isVideo = true
                let rows = try DeezerIndependentSourceAdapter.apolloTube([.init(title:"Songs",items:[.song(row)])],limit:50)
                try check(rows[0].kind == .video)
            }
            try await test("ApolloTube bound counts non-song and repeated rows") {
                let r = try HandoffRig()
                do {
                    _ = try DeezerIndependentSourceAdapter.apolloTube([.init(title:"Songs",items:Array(repeating:.song(r.selected),count:51))],limit:50)
                    throw HandoffLabError.assertion
                } catch DeezerIndependentSourceAdapterError.excessiveRows {}
            }
            try await test("real JioSaavn model bridge preserves unknown evidence") {
                let r = try HandoffRig(), f = PreparationFixture()
                r.change(mode:.high)
                let row = MusicCatalogTrack(id:.init(source:.jiosaavn,rawValue:"track9"),title:"GANG GANG",
                    artist:"JACKBOYS",durationSeconds:240,artworkURL:nil,permalinkURL:nil,isStreamable:true)
                let converted = try DeezerIndependentSourceAdapter.jioSaavn([row],limit:50)
                try check(converted.count == 1 && converted[0].album == nil && converted[0].explicit == nil && converted[0].isrc == nil)
                let p = try await f.preparation.prepareJioSaavn(selected:r.selected,expected:r.context,current:{r.context},
                    search:{ _, _ in [row] })
                try check(p.carrier.carrierID.playbackID == "jiosaavn:track9" && p.catalogueSong.catalogID == "deezer:track:9")
            }
            try await test("JioSaavn wrong source and nonstreamable rows rejected") {
                let a = MusicCatalogTrack(id:.init(source:.qobuz,rawValue:"9"),title:"GANG GANG",artist:"JACKBOYS",
                    durationSeconds:240,artworkURL:nil,permalinkURL:nil,isStreamable:true)
                let b = MusicCatalogTrack(id:.init(source:.jiosaavn,rawValue:"9"),title:"GANG GANG",artist:"JACKBOYS",
                    durationSeconds:240,artworkURL:nil,permalinkURL:nil,isStreamable:false)
                let rows = try DeezerIndependentSourceAdapter.jioSaavn([a,b],limit:50)
                try check(rows.isEmpty)
            }
            try await test("missing duration and release are not manufactured") {
                let r = try HandoffRig(), f = PreparationFixture()
                r.change(mode:.high)
                let row = MusicCatalogTrack(id:.init(source:.jiosaavn,rawValue:"9"),title:"GANG GANG",artist:"JACKBOYS",
                    durationSeconds:0,artworkURL:nil,permalinkURL:nil,isStreamable:true)
                try await preparationRejected(.noMatch) {
                    _ = try await f.preparation.prepareJioSaavn(selected:r.selected,expected:r.context,current:{r.context},
                        search:{ _, _ in [row] })
                }
            }
            try await test("effective Atmos flag does not block High or Off") {
                let r = try HandoffRig(), f = PreparationFixture()
                for mode in [MusicQualityMode.high,.off] {
                    let c = r.context
                    r.context = .init(catalogueID:c.catalogueID,selectionGeneration:UUID(),configurationRevision:c.configurationRevision,
                        enabledKeys:c.enabledKeys,mode:mode,preferHiRes:false,preferAtmos:true)
                    let p = try await f.preparation.prepare(selected:r.selected,source:.apolloTube,
                        expected:r.context,current:{r.context},search:{ _, _ in [candidate()] })
                    try check(p.carrier.carrierID.playbackID == "AAAAAAAAAAA")
                }
            }
            try await test("conflicting copies remain quarantined after exact deduplication") {
                let r = try HandoffRig(), f = PreparationFixture()
                r.change(mode:.auto)
                try await preparationRejected(.noMatch) {
                    _ = try await f.preparation.prepare(selected:r.selected,source:.apolloTube,
                        expected:r.context,current:{r.context},search:{ _, _ in [candidate(),candidate(),candidate(title:"Wrong song")] })
                }
            }
            try await test("observed CD admission retains canonical identity and limits lifetime") {
                let r = try HandoffRig()
                r.change(mode:.cd)
                let p = try r.prepare(await r.resolve())
                let admitted = try await DeezerMediaAdmission.inspect(p,current:{r.context},now:{r.now},probe:{
                    receipt($0,observed:audio(),expiry:r.now.addingTimeInterval(60))
                })
                try check(admitted.catalogueSong.videoId == "deezer:track:9" && admitted.ticket.carrierID == p.carrierID)
                try check(admitted.expiresAt == r.now.addingTimeInterval(5))
                try admitted.revalidate(current:r.context,now:r.now)
            }
            try await test("declared lossless cannot admit observed AAC") {
                let r = try HandoffRig(), p = try r.prepare(await r.resolve())
                try await mediaRejected(.qualityMismatch) {
                    _ = try await DeezerMediaAdmission.inspect(p,current:{r.context},now:{r.now},probe:{
                        receipt($0,observed:audio(codec:.aac,bits:nil),expiry:r.now.addingTimeInterval(60))
                    })
                }
            }
            try await test("CD rejects 48 kHz 24-bit and multichannel observations") {
                let r = try HandoffRig()
                r.change(mode:.cd)
                let p = try r.prepare(await r.resolve())
                for a in [audio(rate:48000),audio(bits:24),audio(channels:6)] {
                    try await mediaRejected(.qualityMismatch) {
                        _ = try await DeezerMediaAdmission.inspect(p,current:{r.context},now:{r.now},probe:{
                            receipt($0,observed:a,expiry:r.now.addingTimeInterval(60))
                        })
                    }
                }
            }
            try await test("unknown FLAC bit depth and invalid media facts rejected") {
                let r = try HandoffRig(), p = try r.prepare(await r.resolve())
                for a in [audio(bits:nil),audio(rate:0),audio(channels:0),audio(duration:.nan)] {
                    try await mediaRejected(.invalidFacts) {
                        _ = try await DeezerMediaAdmission.inspect(p,current:{r.context},now:{r.now},probe:{
                            receipt($0,observed:a,expiry:r.now.addingTimeInterval(60))
                        })
                    }
                }
            }
            try await test("media timing must corroborate catalogue recording") {
                let r = try HandoffRig(), p = try r.prepare(await r.resolve())
                try await mediaRejected(.durationMismatch) {
                    _ = try await DeezerMediaAdmission.inspect(p,current:{r.context},now:{r.now},probe:{
                        receipt($0,observed:audio(duration:180),expiry:r.now.addingTimeInterval(60))
                    })
                }
            }
            try await test("probe receipt cannot substitute another attempt or carrier") {
                let r = try HandoffRig(), p = try r.prepare(await r.resolve())
                for variant in 0..<3 {
                    try await mediaRejected(.mismatchedReceipt) {
                        _ = try await DeezerMediaAdmission.inspect(p,current:{r.context},now:{r.now},probe:{ t in
                            .init(probeID:variant == 0 ? UUID() : t.probeID,
                                attemptID:variant == 1 ? UUID() : t.attemptID,
                                carrierID:variant == 2 ? .youtube("AAAAAAAAAAA") : t.carrierID,
                                observed:audio(),expiresAt:r.now.addingTimeInterval(60))
                        })
                    }
                }
            }
            try await test("selection revision change during probe rejects publication") {
                let r = try HandoffRig(), p = try r.prepare(await r.resolve())
                try await mediaRejected(.staleContext) {
                    _ = try await DeezerMediaAdmission.inspect(p,current:{r.context},now:{r.now},probe:{ t in
                        r.change(revision:2)
                        return receipt(t,observed:audio(),expiry:r.now.addingTimeInterval(60))
                    })
                }
            }
            try await test("expired addon never starts probe and late receipt fails") {
                let r = try HandoffRig(), p = try r.prepare(await r.resolve())
                try await mediaRejected(.expired) {
                    _ = try await DeezerMediaAdmission.inspect(p,current:{r.context},now:{r.now.addingTimeInterval(5)},probe:{ _ in
                        throw HandoffLabError.assertion
                    })
                }
                try await mediaRejected(.expired) {
                    _ = try await DeezerMediaAdmission.inspect(p,current:{r.context},now:{r.now},probe:{
                        receipt($0,observed:audio(),expiry:r.now)
                    })
                }
            }
            try await test("ApolloTube observation permits lossy but not false FLAC") {
                let r = try HandoffRig(), f = PreparationFixture()
                r.change(mode:.auto)
                let p = try await f.preparation.prepare(selected:r.selected,source:.apolloTube,
                    expected:r.context,current:{r.context},search:{ _, _ in [candidate()] })
                let admitted = try await DeezerMediaAdmission.inspect(p,current:{r.context},now:{r.now},probe:{
                    receipt($0,observed:audio(codec:.opus,bits:nil),expiry:r.now.addingTimeInterval(60))
                })
                try check(admitted.expiresAt == r.now.addingTimeInterval(15))
                try await mediaRejected(.qualityMismatch) {
                    _ = try await DeezerMediaAdmission.inspect(p,current:{r.context},now:{r.now},probe:{
                        receipt($0,observed:audio(),expiry:r.now.addingTimeInterval(60))
                    })
                }
            }
            try await test("admission invalidated at consumer by expiry or reselection") {
                let r = try HandoffRig(), p = try r.prepare(await r.resolve())
                let a = try await DeezerMediaAdmission.inspect(p,current:{r.context},now:{r.now},probe:{
                    receipt($0,observed:audio(),expiry:r.now.addingTimeInterval(60))
                })
                try await mediaRejected(.expired) { try a.revalidate(current:r.context,now:r.now.addingTimeInterval(5)) }
                r.change(generation:true)
                try await mediaRejected(.staleContext) { try a.revalidate(current:r.context,now:r.now) }
            }
            try await test("native FLAC inspector reads and decodes actual CD fixture") {
                try withFLACFixture(cdFLAC) { url in
                    let a = try DeezerLocalFLACInspector.observe(url)
                    try check(a.codec == .flac && a.sampleRateHz == 44100 && a.bitDepth == 16 &&
                        a.channels == 2 && abs(a.durationSeconds - 0.1) < 0.000001 && !a.hasVerifiedAtmos)
                }
            }
            try await test("native FLAC inspector observes actual 24-bit HiRes source") {
                try withFLACFixture(hiResFLAC) { url in
                    let a = try DeezerLocalFLACInspector.observe(url)
                    try check(a.codec == .flac && a.sampleRateHz == 96000 && a.bitDepth == 24 &&
                        a.channels == 2 && abs(a.durationSeconds - 0.1) < 0.000001)
                }
            }
            try await test("non-FLAC bytes cannot be promoted by file extension") {
                try withFLACFixture(Data(repeating:0,count:128)) { url in
                    do {
                        _ = try DeezerLocalFLACInspector.observe(url)
                        throw HandoffLabError.assertion
                    } catch DeezerLocalMediaInspectionError.invalidFLACHeader {}
                }
            }
            try await test("real FLAC header without frames cannot be admitted") {
                try withFLACFixture(Data(cdFLAC.prefix(86))) { url in
                    var rejected = false
                    do { _ = try DeezerLocalFLACInspector.observe(url) }
                    catch { rejected = true }
                    try check(rejected)
                }
            }
            try await test("remote URL and symbolic link fail local inspection boundary") {
                do {
                    _ = try DeezerLocalFLACInspector.observe(URL(string:"https://example.invalid/audio.flac")!)
                    throw HandoffLabError.assertion
                } catch DeezerLocalMediaInspectionError.notLocalRegularFile {}
                try withFLACFixture(cdFLAC) { url in
                    let link = url.deletingLastPathComponent().appendingPathComponent("link.flac")
                    try FileManager.default.createSymbolicLink(at:link,withDestinationURL:url)
                    do {
                        _ = try DeezerLocalFLACInspector.observe(link)
                        throw HandoffLabError.assertion
                    } catch DeezerLocalMediaInspectionError.notLocalRegularFile {}
                }
            }
            try await test("actual decoded fixture duration cannot substitute full track") {
                let r = try HandoffRig()
                let p = try r.prepare(await r.resolve())
                let observed = try withFLACFixture(cdFLAC) { try DeezerLocalFLACInspector.observe($0) }
                try await mediaRejected(.durationMismatch) {
                    _ = try await DeezerMediaAdmission.inspect(p,current:{r.context},now:{r.now},probe:{
                        receipt($0,observed:observed,expiry:r.now.addingTimeInterval(60))
                    })
                }
            }
            try await test("native AAC inspector decodes real stereo M4A") {
                try check(m4aAAC.count == 943 && adtsAAC.count == 160)
                try withAACFixture(m4aAAC,ext:"m4a") { url in
                    let a = try DeezerLocalAACInspector.observe(url)
                    try check(a.codec == .aac && a.sampleRateHz == 44100 && a.channels == 2 &&
                        a.bitDepth == nil && !a.hasVerifiedAtmos && (0.23...0.30).contains(a.durationSeconds))
                }
            }
            try await test("native AAC inspector distinguishes mono ADTS") {
                try withAACFixture(adtsAAC,ext:"aac") { url in
                    let a = try DeezerLocalAACInspector.observe(url)
                    try check(a.codec == .aac && a.sampleRateHz == 48000 && a.channels == 1 &&
                        a.bitDepth == nil && (0.23...0.32).contains(a.durationSeconds))
                }
            }
            try await test("AAC fixture cannot be passed as native FLAC") {
                try withAACFixture(m4aAAC,ext:"m4a") { url in
                    do {
                        _ = try DeezerLocalFLACInspector.observe(url)
                        throw HandoffLabError.assertion
                    } catch DeezerLocalMediaInspectionError.invalidFLACHeader {}
                }
                try withFLACFixture(cdFLAC) { url in
                    do {
                        _ = try DeezerLocalAACInspector.observe(url)
                        throw HandoffLabError.assertion
                    } catch DeezerLocalMediaInspectionError.unsupportedCodec {}
                }
            }
            try await test("invalid and truncated AAC cannot produce observation") {
                for data in [Data(repeating:0,count:128),Data(m4aAAC.prefix(128))] {
                    try withAACFixture(data,ext:"m4a") { url in
                        var rejected = false
                        do { _ = try DeezerLocalAACInspector.observe(url) }
                        catch { rejected = true }
                        try check(rejected)
                    }
                }
            }
            try await test("AAC inspector refuses remote and symlink inputs") {
                do {
                    _ = try DeezerLocalAACInspector.observe(URL(string:"https://example.invalid/audio.m4a")!)
                    throw HandoffLabError.assertion
                } catch DeezerLocalMediaInspectionError.notLocalRegularFile {}
                try withAACFixture(m4aAAC,ext:"m4a") { url in
                    let link = url.deletingLastPathComponent().appendingPathComponent("link.m4a")
                    try FileManager.default.createSymbolicLink(at:link,withDestinationURL:url)
                    do {
                        _ = try DeezerLocalAACInspector.observe(link)
                        throw HandoffLabError.assertion
                    } catch DeezerLocalMediaInspectionError.notLocalRegularFile {}
                }
            }
            try await test("observed AAC cannot substitute a full-length canonical recording") {
                let r = try HandoffRig(), f = PreparationFixture()
                r.change(mode:.high)
                let p = try await f.preparation.prepare(selected:r.selected,source:.jioSaavn,
                    expected:r.context,current:{r.context},search:{ _, _ in
                        [candidate(id:"jiosaavn:track9",kind:.declaredAudio)]
                    })
                let observed = try withAACFixture(m4aAAC,ext:"m4a") { try DeezerLocalAACInspector.observe($0) }
                try await mediaRejected(.durationMismatch) {
                    _ = try await DeezerMediaAdmission.inspect(p,current:{r.context},now:{r.now},probe:{
                        receipt($0,observed:observed,expiry:r.now.addingTimeInterval(60))
                    })
                }
            }
            try await test("native CAF Opus inspector decodes stereo and mono fixtures") {
                try check(stereoOpusCAF.count == 217 && monoOpusCAF.count == 217 && monoOpusOgg.count == 215)
                for (data,channels) in [(stereoOpusCAF,2),(monoOpusCAF,1)] {
                    try withAACFixture(data,ext:"caf") { url in
                        let a = try DeezerLocalOpusInspector.observe(url)
                        try check(a.codec == .opus && a.sampleRateHz == 48000 && a.channels == channels &&
                            a.bitDepth == nil && !a.hasVerifiedAtmos && (0.23...0.29).contains(a.durationSeconds))
                    }
                }
            }
            try await test("Ogg Opus remains outside native CAF inspector scope") {
                try withAACFixture(monoOpusOgg,ext:"opus") { url in
                    do {
                        _ = try DeezerLocalOpusInspector.observe(url)
                        throw HandoffLabError.assertion
                    } catch DeezerLocalMediaInspectionError.unsupportedContainer {}
                }
            }
            try await test("Opus container selection is based on bytes not extension") {
                try withAACFixture(m4aAAC,ext:"caf") { url in
                    do {
                        _ = try DeezerLocalOpusInspector.observe(url)
                        throw HandoffLabError.assertion
                    } catch DeezerLocalMediaInspectionError.unsupportedContainer {}
                }
            }
            try await test("truncated and empty CAF fail observation") {
                for bytes in [Data(stereoOpusCAF.prefix(40)),Data()] {
                    try withAACFixture(bytes,ext:"caf") { url in
                        var rejected = false
                        do { _ = try DeezerLocalOpusInspector.observe(url) }
                        catch { rejected = true }
                        try check(rejected)
                    }
                }
            }
            try await test("Opus inspector refuses remote and symlink input") {
                do {
                    _ = try DeezerLocalOpusInspector.observe(URL(string:"https://example.invalid/audio.caf")!)
                    throw HandoffLabError.assertion
                } catch DeezerLocalMediaInspectionError.notLocalRegularFile {}
                try withAACFixture(stereoOpusCAF,ext:"caf") { url in
                    let link = url.deletingLastPathComponent().appendingPathComponent("link.caf")
                    try FileManager.default.createSymbolicLink(at:link,withDestinationURL:url)
                    do {
                        _ = try DeezerLocalOpusInspector.observe(link)
                        throw HandoffLabError.assertion
                    } catch DeezerLocalMediaInspectionError.notLocalRegularFile {}
                }
            }
            try await test("actual Opus duration cannot substitute a full recording") {
                let r = try HandoffRig(), f = PreparationFixture()
                r.change(mode:.auto)
                let p = try await f.preparation.prepare(selected:r.selected,source:.apolloTube,
                    expected:r.context,current:{r.context},search:{ _, _ in [candidate()] })
                let observed = try withAACFixture(stereoOpusCAF,ext:"caf") { try DeezerLocalOpusInspector.observe($0) }
                try await mediaRejected(.durationMismatch) {
                    _ = try await DeezerMediaAdmission.inspect(p,current:{r.context},now:{r.now},probe:{
                        receipt($0,observed:observed,expiry:r.now.addingTimeInterval(60))
                    })
                }
            }
            try await test("engine demux contract recognizes WebM and Ogg Opus") {
                for container in ["matroska,webm","ogg"] {
                    let d = try DeezerEngineDemuxPolicy.project(container:container,duration:240,
                        tracks:[demuxTrack()])
                    try check(d.codec == .opus && d.sampleRateHz == 48000 && !d.hasJOCProfile)
                }
            }
            try await test("engine demux contract rejects ambiguous audio tracks") {
                for tracks in [[],[demuxTrack(),demuxTrack()]] {
                    do {
                        _ = try DeezerEngineDemuxPolicy.project(container:"ogg",duration:240,tracks:tracks)
                        throw HandoffLabError.assertion
                    } catch DeezerDemuxEvidenceError.ambiguousAudio {}
                }
            }
            try await test("engine demux contract does not infer codec from container") {
                do {
                    _ = try DeezerEngineDemuxPolicy.project(container:"ogg",duration:240,tracks:[demuxTrack(codec:"vorbis")])
                    throw HandoffLabError.assertion
                } catch DeezerDemuxEvidenceError.unsupportedCodec {}
                do {
                    _ = try DeezerEngineDemuxPolicy.project(container:"hls",duration:240,tracks:[demuxTrack()])
                    throw HandoffLabError.assertion
                } catch DeezerDemuxEvidenceError.unsupportedContainer {}
            }
            try await test("EAC3 and JOC profile remain distinct demux facts") {
                let ordinary = try DeezerEngineDemuxPolicy.project(container:"eac3",duration:240,
                    tracks:[demuxTrack(codec:"eac3",channels:6)])
                let joc = try DeezerEngineDemuxPolicy.project(container:"eac3",duration:240,
                    tracks:[demuxTrack(codec:"eac3",channels:6,joc:true)])
                try check(ordinary.codec == .eac3 && !ordinary.hasJOCProfile && joc.hasJOCProfile)
                do {
                    _ = try DeezerEngineDemuxPolicy.project(container:"ogg",duration:240,tracks:[demuxTrack(joc:true)])
                    throw HandoffLabError.assertion
                } catch DeezerDemuxEvidenceError.invalidFacts {}
            }
            try await test("engine demux rejects unknown duration and inconsistent Opus rate") {
                for duration in [0.0,Double.nan,Double.infinity] {
                    do {
                        _ = try DeezerEngineDemuxPolicy.project(container:"ogg",duration:duration,tracks:[demuxTrack()])
                        throw HandoffLabError.assertion
                    } catch DeezerDemuxEvidenceError.invalidFacts {}
                }
                do {
                    _ = try DeezerEngineDemuxPolicy.project(container:"ogg",duration:240,tracks:[demuxTrack(rate:44100)])
                    throw HandoffLabError.assertion
                } catch DeezerDemuxEvidenceError.invalidFacts {}
            }
            try await test("corroboration preserves independent decoded evidence without upgrading Atmos") {
                let d = try DeezerEngineDemuxPolicy.project(container:"eac3",duration:240,
                    tracks:[demuxTrack(codec:"eac3",channels:6,joc:true)])
                let actual = audio(codec:.eac3,rate:48000,bits:nil,channels:6,atmos:false)
                let verified = try DeezerEngineDemuxPolicy.corroborate(d,observed:actual)
                try check(verified == actual)
                let o = try DeezerEngineDemuxPolicy.project(container:"ogg",duration:240,tracks:[demuxTrack()])
                for a in [audio(codec:.aac,rate:48000,bits:nil),
                          audio(codec:.opus,rate:48000,bits:nil,channels:1),
                          audio(codec:.opus,rate:48000,bits:nil,duration:245)] {
                    do {
                        _ = try DeezerEngineDemuxPolicy.corroborate(o,observed:a)
                        throw HandoffLabError.assertion
                    } catch DeezerDemuxEvidenceError.conflictingObservation {}
                }
            }
            try await test("app selection state binds canonical ID and exact quality snapshot") {
                let r = try HandoffRig(), state = DeezerPlaybackSelectionState()
                try state.begin(r.selected)
                let c = state.snapshot(revision:7,enabledKeys:["a","b"],mode:.lossless,
                    preferHiRes:false,preferAtmos:false)
                try check(c.catalogueID == "deezer:track:9" && c.configurationRevision == 7 &&
                    c.enabledKeys == ["a","b"] && c.mode == .lossless &&
                    !c.policy.allowHiRes && !c.policy.allowAtmos)
            }
            try await test("same-song reselection generates a distinct lifetime") {
                let r = try HandoffRig(), state = DeezerPlaybackSelectionState()
                @MainActor func snapshot() -> CatalogueAddonResolutionContext {
                    state.snapshot(revision:1,enabledKeys:["a"],mode:.auto,preferHiRes:false,preferAtmos:false)
                }
                try state.begin(r.selected)
                let first = snapshot()
                try state.begin(r.selected)
                let second = snapshot()
                try check(first.catalogueID == second.catalogueID && first.selectionGeneration != second.selectionGeneration)
            }
            try await test("explicit invalidation clears canonical selection") {
                let r = try HandoffRig(), state = DeezerPlaybackSelectionState()
                try state.begin(r.selected)
                let first = state.snapshot(revision:1,enabledKeys:["a"],mode:.auto,preferHiRes:false,preferAtmos:false)
                state.invalidate()
                let next = state.snapshot(revision:1,enabledKeys:["a"],mode:.auto,preferHiRes:false,preferAtmos:false)
                try check(next.catalogueID.isEmpty && first.selectionGeneration != next.selectionGeneration)
            }
            try await test("invalid selection clears any earlier admitted intent") {
                let r = try HandoffRig(), state = DeezerPlaybackSelectionState()
                try state.begin(r.selected)
                r.selected.videoId = "AAAAAAAAAAA"
                try await preparationRejected(.invalidSelection) { try state.begin(r.selected) }
                let next = state.snapshot(revision:1,enabledKeys:["a"],mode:.auto,preferHiRes:false,preferAtmos:false)
                try check(next.catalogueID.isEmpty)
            }
            try await test("configuration and quality changes invalidate snapshot equality") {
                let r = try HandoffRig(), state = DeezerPlaybackSelectionState()
                try state.begin(r.selected)
                let first = state.snapshot(revision:1,enabledKeys:["a"],mode:.auto,preferHiRes:false,preferAtmos:false)
                let changes = [
                    state.snapshot(revision:2,enabledKeys:["a"],mode:.auto,preferHiRes:false,preferAtmos:false),
                    state.snapshot(revision:1,enabledKeys:[],mode:.auto,preferHiRes:false,preferAtmos:false),
                    state.snapshot(revision:1,enabledKeys:["a"],mode:.cd,preferHiRes:false,preferAtmos:false),
                    state.snapshot(revision:1,enabledKeys:["a"],mode:.auto,preferHiRes:true,preferAtmos:false),
                    state.snapshot(revision:1,enabledKeys:["a"],mode:.auto,preferHiRes:false,preferAtmos:true)
                ]
                try check(changes.allSatisfy { $0 != first && $0.selectionGeneration == first.selectionGeneration })
            }
            try await test("same resolved addon stream reaches probe and one-time consumer") {
                let r = try HandoffRig(), b = try await r.resolve(), p = try r.prepare(b)
                var observedURL: URL?
                let bound = try await DeezerMediaAdmission.inspectResolvedAddon(p,current:{r.context},now:{r.now},probe:{ t, s in
                    guard case .url(let url) = s.kind else { throw HandoffLabError.assertion }
                    observedURL = url
                    try check(s.qualityTier == "Lossless" && s.expiresAt == p.expiresAt)
                    return receipt(t,observed:audio(),expiry:r.now.addingTimeInterval(60))
                })
                let id = try bound.consume(current:r.context,now:r.now) { song, stream, observed in
                    guard case .url(let url) = stream.kind else { throw HandoffLabError.assertion }
                    try check(url == observedURL && observed.codec == .flac && song.catalogID == "deezer:track:9")
                    return song.videoId
                }
                try check(id == "deezer:track:9" && bound.admission.ticket.attemptID == b.attemptID)
                do {
                    let _: Void = try bound.consume(current:r.context,now:r.now) { _,_,_ in throw HandoffLabError.assertion }
                    throw HandoffLabError.assertion
                } catch DeezerBoundStreamError.alreadyConsumed {}
            }
            try await test("late or changed context cannot consume resolved stream") {
                for changed in [false,true] {
                    let r = try HandoffRig(), p = try r.prepare(await r.resolve())
                    let bound = try await DeezerMediaAdmission.inspectResolvedAddon(p,current:{r.context},now:{r.now},probe:{ t,_ in
                        receipt(t,observed:audio(),expiry:r.now.addingTimeInterval(60))
                    })
                    if changed { r.change(generation:true) }
                    try await mediaRejected(changed ? .staleContext : .expired) {
                        let _: Void = try bound.consume(current:r.context,now:changed ? r.now : r.now.addingTimeInterval(5)) { _,_,_ in
                            throw HandoffLabError.assertion
                        }
                    }
                }
            }
            try await test("failed consumer cannot reuse transient stream") {
                let r = try HandoffRig(), p = try r.prepare(await r.resolve())
                let bound = try await DeezerMediaAdmission.inspectResolvedAddon(p,current:{r.context},now:{r.now},probe:{ t,_ in
                    receipt(t,observed:audio(),expiry:r.now.addingTimeInterval(60))
                })
                do {
                    let _: Void = try bound.consume(current:r.context,now:r.now) { _,_,_ in
                        throw HandoffLabError.assertion
                    }
                } catch HandoffLabError.assertion {}
                do {
                    let _: Void = try bound.consume(current:r.context,now:r.now) { _,_,_ in
                        throw HandoffLabError.assertion
                    }
                    throw HandoffLabError.assertion
                } catch DeezerBoundStreamError.alreadyConsumed {}
            }
            try await test("wrong observed quality never publishes a bound offer") {
                let r = try HandoffRig(), p = try r.prepare(await r.resolve())
                try await mediaRejected(.qualityMismatch) {
                    _ = try await DeezerMediaAdmission.inspectResolvedAddon(p,current:{r.context},now:{r.now},probe:{ t,_ in
                        receipt(t,observed:audio(codec:.aac,bits:nil),expiry:r.now.addingTimeInterval(60))
                    })
                }
            }
            try await test("actual ApolloTube model binds exact ATV result and canonical song") {
                let r = try HandoffRig()
                let p = try await tubePreparation(r)
                let result = tubeResult()
                let offer = try await DeezerMediaAdmission.inspectResolvedApolloTube(p,current:{r.context},now:{r.now},
                    resolve:{ id in try check(id == result.videoId); return result },
                    probe:{ t,stream in
                        try check(stream == result)
                        return receipt(t,observed:audio(codec:.opus,rate:48000,bits:nil),expiry:r.now.addingTimeInterval(60))
                    })
                let actual = try offer.consume(current:r.context,now:r.now) { song,stream,observed in
                    try check(song.catalogID == "deezer:track:9" && observed.codec == .opus)
                    return stream
                }
                try check(actual == result && offer.admission.expiresAt == r.now.addingTimeInterval(15))
                do {
                    let _: Void = try offer.consume(current:r.context,now:r.now) { _,_,_ in throw HandoffLabError.assertion }
                    throw HandoffLabError.assertion
                } catch DeezerBoundStreamError.alreadyConsumed {}
            }
            try await test("ApolloTube resolver cannot substitute a different recording ID") {
                let r = try HandoffRig(), p = try await tubePreparation(r)
                try await tubeRejected(.wrongCarrier) {
                    _ = try await DeezerMediaAdmission.inspectResolvedApolloTube(p,current:{r.context},now:{r.now},
                        resolve:{ _ in tubeResult(id:"BBBBBBBBBBB") },probe:{ _,_ in throw HandoffLabError.assertion })
                }
            }
            try await test("ApolloTube rejects video, invalid URLs, and wrong declared media") {
                let r = try HandoffRig(), p = try await tubePreparation(r)
                for result in [tubeResult(type:"MUSIC_VIDEO_TYPE_OMV"),tubeResult(type:nil),
                               tubeResult(url:"http://example.invalid/audio"),
                               tubeResult(url:"https://user@example.invalid/audio"),
                               tubeResult(mime:"video/webm"),tubeResult(duration:180),tubeResult(lifetime:0)] {
                    try await tubeRejected(.invalidResult) {
                        _ = try await DeezerMediaAdmission.inspectResolvedApolloTube(p,current:{r.context},now:{r.now},
                            resolve:{ _ in result },probe:{ _,_ in throw HandoffLabError.assertion })
                    }
                }
            }
            try await test("ApolloTube observed codec must agree with audio container") {
                let r = try HandoffRig(), p = try await tubePreparation(r)
                try await tubeRejected(.inconsistentCodec) {
                    _ = try await DeezerMediaAdmission.inspectResolvedApolloTube(p,current:{r.context},now:{r.now},
                        resolve:{ _ in tubeResult(mime:"audio/mp4") },probe:{ t,_ in
                            receipt(t,observed:audio(codec:.opus,rate:48000,bits:nil),expiry:r.now.addingTimeInterval(60))
                        })
                }
            }
            try await test("ApolloTube resolution expiry is measured before await") {
                let r = try HandoffRig(), p = try await tubePreparation(r)
                var now = r.now
                try await mediaRejected(.expired) {
                    _ = try await DeezerMediaAdmission.inspectResolvedApolloTube(p,current:{r.context},now:{now},
                        resolve:{ _ in now = now.addingTimeInterval(5); return tubeResult(lifetime:5) },
                        probe:{ _,_ in throw HandoffLabError.assertion })
                }
            }
            try await test("ApolloTube late result cannot reach probe after reselection") {
                let r = try HandoffRig(), p = try await tubePreparation(r)
                try await mediaRejected(.staleContext) {
                    _ = try await DeezerMediaAdmission.inspectResolvedApolloTube(p,current:{r.context},now:{r.now},
                        resolve:{ _ in r.change(generation:true); return tubeResult() },
                        probe:{ _,_ in throw HandoffLabError.assertion })
                }
            }
            try await test("JioSaavn exact authorized result keeps canonical identity and unknown provider expiry") {
                let r = try HandoffRig(), p = try await jioPreparation(r)
                let result = jioResult()
                let bound = try await DeezerMediaAdmission.inspectResolvedJioSaavn(p,current:{r.context},now:{r.now},
                    resolve:{ id in try check(id.storageKey == result.videoId); return result },
                    probe:{ t,s in
                        try check(s == result)
                        return receipt(t,observed:audio(codec:.aac,bits:nil),expiry:r.now.addingTimeInterval(60))
                    })
                let actual = try bound.consume(current:r.context,now:r.now) { song,s,a in
                    try check(song.catalogID == "deezer:track:9" && a.codec == .aac && a.bitDepth == nil)
                    return s
                }
                try check(actual == result && bound.admission.expiresAt == r.now.addingTimeInterval(15))
                do {
                    let _: Void = try bound.consume(current:r.context,now:r.now) { _,_,_ in throw HandoffLabError.assertion }
                    throw HandoffLabError.assertion
                } catch DeezerBoundStreamError.alreadyConsumed {}
            }
            try await test("JioSaavn cannot substitute another provider or track ID") {
                let r = try HandoffRig(), p = try await jioPreparation(r)
                for id in ["jiosaavn:other","AAAAAAAAAAA","qobuz:track9"] {
                    try await jioRejected(.wrongCarrier) {
                        _ = try await DeezerMediaAdmission.inspectResolvedJioSaavn(p,current:{r.context},now:{r.now},
                            resolve:{ _ in jioResult(id:id) },probe:{ _,_ in throw HandoffLabError.assertion })
                    }
                }
            }
            try await test("JioSaavn rejects unsupported media and invalid descriptor") {
                let r = try HandoffRig(), p = try await jioPreparation(r)
                for result in [jioResult(mime:"audio/flac"),
                               jioResult(client:"addon"),jioResult(url:"http://example.invalid/audio"),
                               jioResult(duration:180),jioResult(lifetime:-1),jioResult(video:true)] {
                    try await jioRejected(.invalidResult) {
                        _ = try await DeezerMediaAdmission.inspectResolvedJioSaavn(p,current:{r.context},now:{r.now},
                            resolve:{ _ in result },probe:{ _,_ in throw HandoffLabError.assertion })
                    }
                }
            }
            try await test("JioSaavn MP3 direct streaming preserves exact source and standard quality") {
                let r = try HandoffRig(), p = try await jioPreparation(r)
                let prepared = DeezerPreparedAudioSelection.independent(.jioSaavn,p)
                let scope = DeezerSourceTransportScope(approvedHostsBySource:[.jioSaavn:["example.invalid"]])
                let stream = try await prepared.prepareStreamingCandidate(scope:scope,
                    current:{r.context},now:{r.now},resolveIndependent:{_ in jioResult(mime:"audio/mpeg")})
                try check(stream.expectedCodec == .mp3 && stream.mimeType == "audio/mpeg" &&
                    stream.song.videoId == r.selected.videoId && stream.source == .jioSaavn)
                try stream.claimStandardRenderer(scope:scope,current:r.context,now:r.now)
                try await jioRejected(.invalidResult) {
                    _ = try await prepared.prepareStreamingCandidate(scope:scope,current:{r.context},
                        now:{r.now},resolveIndependent:{_ in jioResult(mime:"audio/flac")})
                }
            }
            try await test("JioSaavn AAC declaration cannot admit non-AAC observation") {
                let r = try HandoffRig(), p = try await jioPreparation(r)
                for a in [audio(codec:.opus,rate:48000,bits:nil),audio()] {
                    try await mediaRejected(.qualityMismatch) {
                        _ = try await DeezerMediaAdmission.inspectResolvedJioSaavn(p,current:{r.context},now:{r.now},
                            resolve:{ _ in jioResult() },probe:{ t,_ in
                                receipt(t,observed:a,expiry:r.now.addingTimeInterval(60))
                            })
                    }
                }
            }
            try await test("JioSaavn positive provider expiry and changed selection reject late response") {
                let r = try HandoffRig(), p = try await jioPreparation(r)
                var clock = r.now
                try await mediaRejected(.expired) {
                    _ = try await DeezerMediaAdmission.inspectResolvedJioSaavn(p,current:{r.context},now:{clock},
                        resolve:{ _ in clock = clock.addingTimeInterval(2); return jioResult(lifetime:2) },
                        probe:{ _,_ in throw HandoffLabError.assertion })
                }
                try await mediaRejected(.staleContext) {
                    _ = try await DeezerMediaAdmission.inspectResolvedJioSaavn(p,current:{r.context},now:{r.now},
                        resolve:{ _ in r.change(generation:true); return jioResult() },
                        probe:{ _,_ in throw HandoffLabError.assertion })
                }
            }
            try await test("all three inspected sources use a common consumer") {
                let a = try HandoffRig(), p = try a.prepare(await a.resolve())
                let addon = try await DeezerMediaAdmission.inspectResolvedAddon(p,current:{a.context},now:{a.now},probe:{t,_ in
                    receipt(t,observed:audio(),expiry:a.now.addingTimeInterval(60))
                })
                try DeezerInspectedSource.addon(addon).consume(current:a.context,now:a.now) {song,source,_ in
                    guard case .addon = source else { throw HandoffLabError.assertion }
                    try check(song.videoId == "deezer:track:9")
                }
                let b = try HandoffRig(), tube = try await tubePreparation(b)
                let independent = try await DeezerMediaAdmission.inspectResolvedApolloTube(tube,current:{b.context},now:{b.now},
                    resolve:{_ in tubeResult()},probe:{t,_ in
                        receipt(t,observed:audio(codec:.opus,rate:48000,bits:nil),expiry:b.now.addingTimeInterval(60))
                    })
                try DeezerInspectedSource.independent(independent).consume(current:b.context,now:b.now) {song,source,_ in
                    guard case .independent(let result) = source else { throw HandoffLabError.assertion }
                    try check(song.videoId == "deezer:track:9" && result.videoId == "AAAAAAAAAAA")
                }
                let c = try HandoffRig(), jio = try await jioPreparation(c)
                let jioOffer = try await DeezerMediaAdmission.inspectResolvedJioSaavn(jio,current:{c.context},now:{c.now},
                    resolve:{_ in jioResult()},probe:{t,_ in
                        receipt(t,observed:audio(codec:.aac,bits:nil),expiry:c.now.addingTimeInterval(60))
                    })
                try DeezerInspectedSource.independent(jioOffer).consume(current:c.context,now:c.now) {song,source,_ in
                    guard case .independent(let result) = source else { throw HandoffLabError.assertion }
                    try check(song.videoId == "deezer:track:9" && result.videoId == "jiosaavn:track9")
                }
            }
            try await test("owned AAC bytes decode and reach consumer as same local file") {
                let r = try HandoffRig(), p = try await jioPreparation(r)
                let bytes = try generatedOwnedAAC()
                let bound = try await DeezerMediaAdmission.inspectOwnedIndependent(p,bytes:bytes,format:.m4a,
                    current:{r.context},now:{r.now})
                let lease = try bound.consume(current:r.context,now:r.now) {song,lease,observed in
                    let actual = try Data(contentsOf:lease.url)
                    let reopened = try DeezerLocalAACInspector.observe(lease.url)
                    try check(actual == bytes && observed == reopened && observed.codec == .aac &&
                        abs(observed.durationSeconds - 240) < 1 && song.videoId == "deezer:track:9")
                    return lease
                }
                try check(FileManager.default.fileExists(atPath:lease.url.path))
                do {
                    let _: Void = try bound.consume(current:r.context,now:r.now) {_,_,_ in throw HandoffLabError.assertion}
                    throw HandoffLabError.assertion
                } catch DeezerOwnedAudioError.alreadyConsumed {}
            }
            try await test("offline persistence preserves admitted bytes and local replay identity") {
                let r = try HandoffRig(), p = try await jioPreparation(r)
                let bytes = try generatedOwnedAAC()
                let bound = try await DeezerMediaAdmission.inspectOwnedIndependent(p,bytes:bytes,format:.m4a,
                    current:{r.context},now:{r.now})
                let destination = FileManager.default.temporaryDirectory
                    .appendingPathComponent(UUID().uuidString).appendingPathExtension("m4a")
                defer { try? FileManager.default.removeItem(at:destination) }
                try check(bound.stagedFileExtension == "m4a")
                try bound.persistOffline(to:destination,current:r.context,now:r.now)
                let persisted = try Data(contentsOf:destination)
                try check(persisted == bytes)
                let asset = try await DeezerOwnedPlaybackAsset.downloaded(song:r.selected,url:destination,
                    current:r.context,now:Date())
                try check(asset.song.videoId == r.selected.videoId && asset.observed.codec == .aac)
                try asset.claimForRenderer(current:r.context,now:Date())
                do {
                    try bound.persistOffline(to:destination,current:r.context,now:r.now)
                    throw HandoffLabError.assertion
                } catch DeezerOwnedAudioError.alreadyConsumed {}
            }
            try await test("owned local path rejects unrelated short decoded media") {
                let r = try HandoffRig(), p = try await jioPreparation(r)
                try await mediaRejected(.durationMismatch) {
                    _ = try await DeezerMediaAdmission.inspectOwnedIndependent(p,bytes:m4aAAC,format:.m4a,
                        current:{r.context},now:{r.now})
                }
            }
            try await test("player asset retains verified local bytes and canonical metadata") {
                let r = try HandoffRig(), p = try await jioPreparation(r)
                let bytes = try generatedOwnedAAC()
                let bound = try await DeezerMediaAdmission.inspectOwnedIndependent(p,bytes:bytes,format:.m4a,
                    current:{r.context},now:{r.now})
                try check(bound.stagedMIMEType == "audio/mp4")
                let asset = try bound.consumePlaybackAsset(current:r.context,now:r.now)
                try check(bound.stagedMIMEType == nil)
                try asset.verifyForLoad(current:r.context,now:r.now)
                try check(asset.song.videoId == "deezer:track:9" && asset.mimeType == "audio/mp4" &&
                    asset.observed.codec == .aac)
                let actual = try Data(contentsOf:asset.url)
                try check(actual == bytes)
                do {
                    _ = try bound.consumePlaybackAsset(current:r.context,now:r.now)
                    throw HandoffLabError.assertion
                } catch DeezerOwnedAudioError.alreadyConsumed {}
                r.change(generation:true)
                do {
                    try asset.verifyForLoad(current:r.context,now:r.now)
                    throw HandoffLabError.assertion
                } catch DeezerMediaAdmissionError.staleContext {}
            }
            try await test("renderer asset can be claimed only once") {
                let r = try HandoffRig(), p = try await jioPreparation(r)
                let bound = try await DeezerMediaAdmission.inspectOwnedIndependent(p,bytes:try generatedOwnedAAC(),format:.m4a,
                    current:{r.context},now:{r.now})
                let asset = try bound.consumePlaybackAsset(current:r.context,now:r.now)
                try asset.claimForRenderer(current:r.context,now:r.now)
                do {
                    try asset.claimForRenderer(current:r.context,now:r.now)
                    throw HandoffLabError.assertion
                } catch DeezerOwnedAudioError.alreadyConsumed {}
            }
            try await test("authorized independent result yields the exact staged bytes for both providers") {
                let bytes = try generatedOwnedAAC()
                for source in [DeezerIndependentSource.apolloTube,.jioSaavn] {
                    let r = try HandoffRig()
                    let p: DeezerIndependentCandidateHandoff
                    let result: PlaybackResult
                    switch source {
                    case .apolloTube:
                        p = try await tubePreparation(r)
                        result = tubeResult(mime:"audio/mp4")
                    case .jioSaavn:
                        p = try await jioPreparation(r)
                        result = jioResult()
                    }
                    var acquisitions = 0
                    let handoff = try await DeezerMediaAdmission.inspectOwnedResolvedIndependent(p,
                        current:{r.context},now:{r.now},
                        resolve:{ id in
                            try check(id == p.carrier.carrierID)
                            return result
                        },acquire:{ descriptor in
                            guard case .independent(let exact) = descriptor else { throw HandoffLabError.assertion }
                            try check(exact.videoId == result.videoId && exact.streamUrl == result.streamUrl)
                            acquisitions += 1
                            return .init(bytes:bytes,format:.m4a)
                        })
                    let asset = try handoff.consumePlaybackAsset(current:r.context,now:r.now)
                    let actual = try Data(contentsOf:asset.url)
                    try check(acquisitions == 1 && actual == bytes && asset.song.videoId == "deezer:track:9")
                }
            }
            try await test("wrong result prevents byte acquisition") {
                let r = try HandoffRig(), p = try await jioPreparation(r)
                var calls = 0
                try await jioRejected(.wrongCarrier) {
                    _ = try await DeezerMediaAdmission.inspectOwnedResolvedIndependent(p,
                        current:{r.context},now:{r.now},resolve:{_ in jioResult(id:"jiosaavn:other")},
                        acquire:{_ in calls += 1; throw HandoffLabError.assertion})
                }
                try check(calls == 0)
            }
            try await test("addon staged AAC cannot satisfy a lossless resolved offer") {
                let r = try HandoffRig(), p = try r.prepare(await r.resolve())
                let bytes = try generatedOwnedAAC()
                try await mediaRejected(.qualityMismatch) {
                    _ = try await DeezerMediaAdmission.inspectOwnedResolvedAddon(p,
                        current:{r.context},now:{r.now},acquire:{ descriptor in
                            guard case .addon = descriptor else { throw HandoffLabError.assertion }
                            return .init(bytes:bytes,format:.m4a)
                        })
                }
            }
            try await test("authorized transport requires an exact approved HTTPS host and supported format") {
                let descriptor = DeezerPlaybackDescriptor.independent(jioResult())
                let media = try DeezerAuthorizedMediaTransport.prepare(descriptor,approvedHosts:["example.invalid"])
                try check(media.request.url?.absoluteString == "https://example.invalid/audio" &&
                    media.request.httpMethod == "GET" && media.format == .m4a &&
                    !media.request.httpShouldHandleCookies)
                for url in ["http://example.invalid/audio","https://other.example.invalid/audio",
                            "https://user@example.invalid/audio","https://example.invalid:444/audio"] {
                    do {
                        _ = try DeezerAuthorizedMediaTransport.prepare(.independent(jioResult(url:url)),approvedHosts:["example.invalid"])
                        throw HandoffLabError.assertion
                    } catch DeezerAuthorizedMediaTransportError.outsideScope {}
                }
                let opus = try DeezerAuthorizedMediaTransport.prepare(.independent(tubeResult()),approvedHosts:["example.invalid"])
                try check(opus.format == .webm)
                do {
                    _ = try DeezerAuthorizedMediaTransport.prepare(.independent(tubeResult(mime:"video/mp4")),approvedHosts:["example.invalid"])
                    throw HandoffLabError.assertion
                } catch DeezerAuthorizedMediaTransportError.unsupportedFormat {}
            }
            try await test("authorized transport rejects partial or redirected responses and enforces complete bounded body") {
                let media = try DeezerAuthorizedMediaTransport.prepare(.independent(jioResult()),approvedHosts:["example.invalid"])
                let url = media.request.url!
                let ok = HTTPURLResponse(url:url,statusCode:200,httpVersion:nil,headerFields:[
                    "Content-Type":"audio/mp4","Content-Length":"64"])!
                let count = try DeezerAuthorizedMediaTransport.validate(ok,for:media)
                try check(count == 64)
                try DeezerAuthorizedMediaTransport.finish(count:64,expected:count)
                for status in [206,302,403] {
                    let response = HTTPURLResponse(url:url,statusCode:status,httpVersion:nil,headerFields:["Content-Type":"audio/mp4"])!
                    do {
                        _ = try DeezerAuthorizedMediaTransport.validate(response,for:media)
                        throw HandoffLabError.assertion
                    } catch DeezerAuthorizedMediaTransportError.invalidResponse {}
                }
                do {
                    try DeezerAuthorizedMediaTransport.finish(count:63,expected:64)
                    throw HandoffLabError.assertion
                } catch DeezerAuthorizedMediaTransportError.incomplete {}
                do {
                    try DeezerAuthorizedMediaTransport.checkAppend(count:DeezerAuthorizedMediaTransport.maximumBytes)
                    throw HandoffLabError.assertion
                } catch DeezerAuthorizedMediaTransportError.oversized {}
            }
            try await test("automatic source order respects off, CD and lossless preferences") {
                let r = try HandoffRig()
                for mode in [MusicQualityMode.cd,.lossless] {
                    r.change(mode:mode)
                    let sources = try DeezerIndependentAudioPreparation.orderedSources(r.context)
                    try check(sources == [.addon("a")])
                }
                r.change(mode:.off)
                let off = try DeezerIndependentAudioPreparation.orderedSources(r.context)
                try check(off == [.apolloTube])
                r.change(mode:.auto)
                let auto = try DeezerIndependentAudioPreparation.orderedSources(r.context)
                try check(auto == [.addon("a"),.jioSaavn,.apolloTube])
            }
            try await test("automatic selection advances only past no match and returns canonical owned audio") {
                let r = try HandoffRig()
                r.change(mode:.auto)
                let fixture = PreparationFixture()
                let bytes = try generatedOwnedAAC()
                var attempted: [DeezerAutomaticSource] = []
                let handoff = try await fixture.preparation.selectOwned(selected:r.selected,
                    expected:r.context,current:{r.context},now:{r.now},
                    searchIndependent:{ source,_,_ in
                        switch source {
                        case .jioSaavn: attempted.append(.jioSaavn); return []
                        case .apolloTube: attempted.append(.apolloTube); return [candidate()]
                        }
                    },searchAddon:{ key,_,_ in attempted.append(.addon(key)); return [] },
                    resolveIndependent:{_ in tubeResult(mime:"audio/mp4")},
                    resolveAddon:{_ in throw HandoffLabError.assertion},
                    acquire:{ source,_ in
                        try check(source == .apolloTube)
                        return .init(bytes:bytes,format:.m4a)
                    })
                let asset = try handoff.consumePlaybackAsset(current:r.context,now:r.now)
                let evidenceRequests = await fixture.calls
                try check(evidenceRequests == 1)
                try check(attempted == [.addon("a"),.jioSaavn,.apolloTube] &&
                    asset.song.videoId == r.selected.videoId)
                attempted.removeAll()
                let scoped = try await fixture.preparation.selectOwned(selected:r.selected,
                    expected:r.context,current:{r.context},now:{r.now},
                    allowedSources:[.apolloTube],
                    searchIndependent:{ source,_,_ in
                        try check(source == .apolloTube)
                        attempted.append(.apolloTube)
                        return [candidate()]
                    },searchAddon:{_,_,_ in throw HandoffLabError.assertion},
                    resolveIndependent:{_ in tubeResult(mime:"audio/mp4")},
                    resolveAddon:{_ in throw HandoffLabError.assertion},
                    acquire:{source,_ in
                        try check(source == .apolloTube)
                        return .init(bytes:bytes,format:.m4a)
                    })
                let scopedAsset = try scoped.consumePlaybackAsset(current:r.context,now:r.now)
                try check(attempted == [.apolloTube] && scopedAsset.song.videoId == r.selected.videoId)
                do {
                    _ = try await fixture.preparation.selectOwned(selected:r.selected,
                        expected:r.context,current:{r.context},now:{r.now},
                        allowedSources:[],
                        searchIndependent:{_,_,_ in throw HandoffLabError.assertion},
                        searchAddon:{_,_,_ in throw HandoffLabError.assertion},
                        resolveIndependent:{_ in throw HandoffLabError.assertion},
                        resolveAddon:{_ in throw HandoffLabError.assertion},
                        acquire:{_,_ in throw HandoffLabError.assertion})
                    throw HandoffLabError.assertion
                } catch DeezerAutomaticSourceError.noEligibleSource {}
            }
            try await test("streaming preparation selects canonical source without media acquisition") {
                let r = try HandoffRig()
                r.change(mode:.auto)
                let fixture = PreparationFixture()
                var attempted: [DeezerAutomaticSource] = []
                let prepared = try await fixture.preparation.selectPrepared(selected:r.selected,
                    expected:r.context,current:{r.context},now:{r.now},
                    allowedSources:[.apolloTube],
                    searchIndependent:{ source,_,_ in
                        try check(source == .apolloTube)
                        attempted.append(.apolloTube)
                        return [candidate()]
                    },searchAddon:{_,_,_ in throw HandoffLabError.assertion},
                    resolveAddon:{_ in throw HandoffLabError.assertion})
                guard case .independent(let source,let match) = prepared else {
                    throw HandoffLabError.assertion
                }
                let evidenceRequests = await fixture.calls
                try check(source == .apolloTube && attempted == [.apolloTube] &&
                    match.catalogueSong.videoId == r.selected.videoId &&
                    match.carrier.carrierID.playbackID == "AAAAAAAAAAA" &&
                    match.context == r.context && evidenceRequests == 1)
            }
            try await test("streaming candidate accepts scoped WebM without byte acquisition") {
                let r = try HandoffRig(), p = try await tubePreparation(r)
                let prepared = DeezerPreparedAudioSelection.independent(.apolloTube,p)
                let scope = DeezerSourceTransportScope(approvedHostsBySource:[.apolloTube:["example.invalid"]])
                let stream = try await prepared.prepareStreamingCandidate(scope:scope,
                    current:{r.context},now:{r.now},resolveIndependent:{ id in
                        try check(id == p.carrier.carrierID)
                        return tubeResult()
                    })
                try check(stream.song.videoId == r.selected.videoId &&
                    stream.carrierID == p.carrier.carrierID && stream.attemptID == p.attemptID &&
                    stream.expectedCodec == .opus && stream.mimeType.hasPrefix("audio/webm") &&
                    stream.declaredRank == nil && stream.expiresAt == r.now.addingTimeInterval(15))
                try stream.revalidate(current:r.context,now:r.now)
                try await mediaRejected(.expired) {
                    try stream.revalidate(current:r.context,now:r.now.addingTimeInterval(15))
                }
                r.change(generation:true)
                try await mediaRejected(.staleContext) {
                    try stream.revalidate(current:r.context,now:r.now)
                }
            }
            try await test("standard renderer claim requires separate direct scope and is single use") {
                let r = try HandoffRig()
                r.change(mode:.high)
                let fixture = PreparationFixture()
                let p = try await fixture.preparation.prepare(selected:r.selected,source:.apolloTube,
                    expected:r.context,current:{r.context},search:{_,_ in [candidate()]})
                let prepared = DeezerPreparedAudioSelection.independent(.apolloTube,p)
                let finite = DeezerSourceTransportScope(approvedHostsBySource:[.apolloTube:["example.invalid"]])
                let direct = finite.intersecting(.init(approvedHostsBySource:[.apolloTube:["example.invalid","other.example.invalid"]]))
                try check(direct.approvedHostsBySource == [.apolloTube:["example.invalid"]])
                let streamCandidate = try await prepared.prepareStreamingCandidate(scope:finite,
                    current:{r.context},now:{r.now},resolveIndependent:{_ in tubeResult()})
                try check(r.context.mode == .high || r.context.mode == .off)
                try streamCandidate.claimStandardRenderer(scope:direct,current:r.context,now:r.now)
                do {
                    try streamCandidate.claimStandardRenderer(scope:direct,current:r.context,now:r.now)
                    throw HandoffLabError.assertion
                } catch DeezerOwnedAudioError.alreadyConsumed {}
                let denied = try await prepared.prepareStreamingCandidate(scope:finite,
                    current:{r.context},now:{r.now},resolveIndependent:{_ in tubeResult()})
                do {
                    try denied.claimStandardRenderer(scope:finite.intersecting(.init(approvedHostsBySource:[:])),
                        current:r.context,now:r.now)
                    throw HandoffLabError.assertion
                } catch DeezerAuthorizedMediaTransportError.outsideScope {}
            }
            try await test("Auto standard selection streams without weakening strict quality") {
                let r = try HandoffRig(), p = try await tubePreparation(r)
                let prepared = DeezerPreparedAudioSelection.independent(.apolloTube,p)
                let scope = DeezerSourceTransportScope(approvedHostsBySource:[.apolloTube:["example.invalid"]])
                try check(r.context.mode == .auto && prepared.usesStandardStreaming &&
                    prepared.selectedSource == .apolloTube)
                let stream = try await prepared.prepareStreamingCandidate(scope:scope,
                    current:{r.context},now:{r.now},resolveIndependent:{_ in tubeResult()})
                try stream.claimStandardRenderer(scope:scope,current:r.context,now:r.now)
                for rank in [1,2] {
                    try check(DeezerScopedStreamCandidate.permitsStandard(mode:.auto,rank:rank))
                }
                for rank in [-1,0,3,4,5] {
                    try check(!DeezerScopedStreamCandidate.permitsStandard(mode:.auto,rank:rank))
                }
                for mode in [MusicQualityMode.cd,.lossless] {
                    try check(!DeezerScopedStreamCandidate.permitsStandard(mode:mode,rank:1))
                    try check(!DeezerScopedStreamCandidate.permitsStandard(mode:mode,rank:nil))
                }
                r.change(mode:.cd)
                let addon = try r.prepare(await r.resolve())
                try check(!DeezerPreparedAudioSelection.addon(.addon("a"),addon).usesStandardStreaming)
            }
            try await test("streaming candidate keeps provider and initial host guards") {
                let r = try HandoffRig(), p = try await tubePreparation(r)
                let prepared = DeezerPreparedAudioSelection.independent(.apolloTube,p)
                let scope = DeezerSourceTransportScope(approvedHostsBySource:[.apolloTube:["example.invalid"]])
                do {
                    _ = try await prepared.prepareStreamingCandidate(scope:.init(approvedHostsBySource:[:]),
                        current:{r.context},now:{r.now},resolveIndependent:{_ in throw HandoffLabError.assertion})
                    throw HandoffLabError.assertion
                } catch DeezerAuthorizedMediaTransportError.outsideScope {}
                for url in ["https://other.example.invalid/audio","https://example.invalid:444/audio"] {
                    do {
                        _ = try await prepared.prepareStreamingCandidate(scope:scope,current:{r.context},
                            now:{r.now},resolveIndependent:{_ in tubeResult(url:url)})
                        throw HandoffLabError.assertion
                    } catch DeezerAuthorizedMediaTransportError.outsideScope {}
                }
                try await tubeRejected(.wrongCarrier) {
                    _ = try await prepared.prepareStreamingCandidate(scope:scope,current:{r.context},
                        now:{r.now},resolveIndependent:{_ in tubeResult(id:"BBBBBBBBBBB")})
                }
            }
            try await test("streaming addon CD rank stays provisional and bound to installation") {
                let r = try HandoffRig()
                r.change(mode:.cd)
                let p = try r.prepare(await r.resolve())
                let scope = DeezerSourceTransportScope(approvedHostsBySource:[.addon("a"):["example.invalid"]])
                let prepared = DeezerPreparedAudioSelection.addon(.addon("a"),p)
                let stream = try await prepared.prepareStreamingCandidate(scope:scope,current:{r.context},
                    now:{r.now},resolveIndependent:{_ in throw HandoffLabError.assertion})
                try check(stream.declaredRank == 3 && stream.expectedCodec == nil &&
                    stream.mimeType == "audio/flac" && stream.expiresAt == r.now.addingTimeInterval(5))
                do {
                    _ = try await DeezerPreparedAudioSelection.addon(.addon("b"),p)
                        .prepareStreamingCandidate(scope:scope,current:{r.context},now:{r.now},
                            resolveIndependent:{_ in throw HandoffLabError.assertion})
                    throw HandoffLabError.assertion
                } catch DeezerBoundStreamError.invalidStream {}
            }
            try await test("automatic selection stops on provider failure and stale selection") {
                let r = try HandoffRig()
                r.change(mode:.auto)
                let fixture = PreparationFixture()
                var calls = 0
                for stale in [false,true] {
                    do {
                        _ = try await fixture.preparation.selectOwned(selected:r.selected,
                            expected:r.context,current:{r.context},now:{r.now},
                            searchIndependent:{_,_,_ in calls += 1; throw HandoffLabError.assertion },
                            searchAddon:{_,_,_ in
                                if stale { r.change(generation:true); return [] }
                                throw DeezerAuthorizedMediaTransportError.invalidResponse
                            },resolveIndependent:{_ in throw HandoffLabError.assertion},
                            resolveAddon:{_ in throw HandoffLabError.assertion},
                            acquire:{_,_ in throw HandoffLabError.assertion})
                        throw HandoffLabError.assertion
                    } catch DeezerAuthorizedMediaTransportError.invalidResponse {
                        try check(!stale)
                    } catch DeezerIndependentPreparationError.staleContext {
                        try check(stale)
                    }
                }
                try check(calls == 0)
            }
            try await test("typed provider search feeds automatic selector without fabricated metadata") {
                let r = try HandoffRig()
                r.change(mode:.auto)
                let fixture = PreparationFixture()
                let bytes = try generatedOwnedAAC()
                var attempted: [DeezerAutomaticSource] = []
                var carrier = r.selected
                carrier.videoId = "AAAAAAAAAAA"
                carrier.catalogID = nil
                carrier.musicVideoType = "MUSIC_VIDEO_TYPE_ATV"
                let row = carrier
                let handoff = try await fixture.preparation.selectOwnedFromProviders(selected:r.selected,
                    expected:r.context,current:{r.context},now:{r.now},
                    searchApolloTube:{ query,limit in
                        try check(query.contains("JACKBOYS") && query.contains("GANG GANG") && limit == 50)
                        attempted.append(.apolloTube)
                        return [.init(title:"Songs",items:[.song(row)])]
                    },searchJioSaavn:{ query,limit in
                        try check(query.contains("JACKBOYS") && limit == 50)
                        attempted.append(.jioSaavn)
                        return []
                    },searchAddon:{ key,query,limit in
                        try check(query.contains("GANG GANG") && limit == 50)
                        attempted.append(.addon(key))
                        return []
                    },resolveIndependent:{ carrierID in
                        try check(carrierID.playbackID == "AAAAAAAAAAA")
                        return tubeResult(mime:"audio/mp4")
                    },resolveAddon:{_ in throw HandoffLabError.assertion},
                    acquire:{ source,_ in
                        try check(source == .apolloTube)
                        return .init(bytes:bytes,format:.m4a)
                    })
                let asset = try handoff.consumePlaybackAsset(current:r.context,now:r.now)
                try check(attempted == [.addon("a"),.jioSaavn,.apolloTube] && asset.song.videoId == r.selected.videoId)
            }
            try await test("typed streaming selection reuses provider matching without owned acquisition") {
                let r = try HandoffRig()
                r.change(mode:.auto)
                let fixture = PreparationFixture()
                var row = r.selected
                row.videoId = "AAAAAAAAAAA"
                row.catalogID = nil
                row.musicVideoType = "MUSIC_VIDEO_TYPE_ATV"
                let carrier = row
                let scope = DeezerSourceTransportScope(approvedHostsBySource:[.apolloTube:["example.invalid"]])
                let stream = try await fixture.preparation.selectStreamingFromProviders(selected:r.selected,
                    expected:r.context,current:{r.context},now:{r.now},scope:scope,
                    searchApolloTube:{ query,limit in
                        try check(query.contains("JACKBOYS") && limit == 50)
                        return [.init(title:"Songs",items:[.song(carrier)])]
                    },searchJioSaavn:{_,_ in throw HandoffLabError.assertion},
                    searchAddon:{_,_,_ in throw HandoffLabError.assertion},
                    resolveIndependent:{ id in
                        try check(id.playbackID == "AAAAAAAAAAA")
                        return tubeResult()
                    },resolveAddon:{_ in throw HandoffLabError.assertion})
                let evidenceRequests = await fixture.calls
                try check(stream.song.videoId == r.selected.videoId &&
                    stream.source == .apolloTube && stream.expectedCodec == .opus && evidenceRequests == 1)
                do {
                    _ = try await fixture.preparation.selectStreamingFromProviders(selected:r.selected,
                        expected:r.context,current:{r.context},now:{r.now},
                        scope:.init(approvedHostsBySource:[:]),
                        searchApolloTube:{_,_ in throw HandoffLabError.assertion},
                        searchJioSaavn:{_,_ in throw HandoffLabError.assertion},
                        searchAddon:{_,_,_ in throw HandoffLabError.assertion},
                        resolveIndependent:{_ in throw HandoffLabError.assertion},
                        resolveAddon:{_ in throw HandoffLabError.assertion})
                    throw HandoffLabError.assertion
                } catch DeezerAutomaticSourceError.noEligibleSource {}
                let finalRequests = await fixture.calls
                try check(finalRequests == 1)
            }
            try await test("typed provider boundary rejects oversized rows without fallback or media retrieval") {
                let r = try HandoffRig()
                r.change(mode:.off)
                let fixture = PreparationFixture()
                do {
                    _ = try await fixture.preparation.selectOwnedFromProviders(selected:r.selected,
                        expected:r.context,current:{r.context},now:{r.now},
                        searchApolloTube:{ _,_ in [.init(title:"Songs",items:Array(repeating:.song(r.selected),count:51))] },
                        searchJioSaavn:{ _,_ in throw HandoffLabError.assertion },
                        searchAddon:{ _,_,_ in throw HandoffLabError.assertion },
                        resolveIndependent:{_ in throw HandoffLabError.assertion},
                        resolveAddon:{_ in throw HandoffLabError.assertion},
                        acquire:{_,_ in throw HandoffLabError.assertion})
                    throw HandoffLabError.assertion
                } catch DeezerIndependentSourceAdapterError.excessiveRows {}
            }
            try await test("finite transport scope is bound to exact source and installation") {
                let scope = DeezerSourceTransportScope(approvedHostsBySource:[
                    .apolloTube:["example.invalid"], .addon("a"):["addon.example.invalid"]])
                let tube = DeezerPlaybackDescriptor.independent(tubeResult(mime:"audio/mp4"))
                _ = try scope.prepare(source:.apolloTube,descriptor:tube)
                let addon = DeezerPlaybackDescriptor.addon(AddonStream(
                    kind:.url(URL(string:"https://addon.example.invalid/audio")!),mimeType:"audio/flac",
                    bitrate:900,qualityTier:"Lossless"))
                _ = try scope.prepare(source:.addon("a"),descriptor:addon)
                for (source,descriptor) in [(DeezerAutomaticSource.jioSaavn,tube),
                    (.apolloTube,.independent(jioResult())),(.addon("b"),addon),
                    (.addon("a"),tube),(.apolloTube,addon)] {
                    do {
                        _ = try scope.prepare(source:source,descriptor:descriptor)
                        throw HandoffLabError.assertion
                    } catch DeezerAuthorizedMediaTransportError.outsideScope {}
                }
                let wrongHost = DeezerPlaybackDescriptor.addon(AddonStream(
                    kind:.url(URL(string:"https://example.invalid/audio")!),mimeType:"audio/flac",
                    bitrate:900,qualityTier:"Lossless"))
                do {
                    _ = try scope.prepare(source:.addon("a"),descriptor:wrongHost)
                    throw HandoffLabError.assertion
                } catch DeezerAuthorizedMediaTransportError.outsideScope {}
            }
            try await test("empty shipping source scope denies before any network acquisition") {
                let scope = DeezerSourceTransportScope.production
                try check(scope.approvedHostsBySource.isEmpty)
                let key = "fixture-installation"
                let fingerprint = DeezerSourceTransportScope.addonFingerprint(key)
                let entries = ["apolloTube":["media.example.com"],"addon:" + fingerprint:["music.example.org"]]
                let configured = DeezerSourceTransportScope.configured(entries,enabledKeys:[key])
                try check(configured.approvedHostsBySource == [.apolloTube:["media.example.com"],.addon(key):["music.example.org"]])
                let other = DeezerSourceTransportScope.configured(entries,enabledKeys:["other-installation"])
                try check(other.approvedHostsBySource == [.apolloTube:["media.example.com"]])
                for invalid in ["*.example.com","https://example.com","127.0.0.1","music.local","media.example.com:443","MEDIA.example.com","example.com.","user@music.example.com"] {
                    try check(DeezerSourceTransportScope.configured(["apolloTube":[invalid]],enabledKeys:[]).approvedHostsBySource.isEmpty)
                }
                try check(DeezerSourceTransportScope.configured(["unknown":["media.example.com"]],enabledKeys:[]).approvedHostsBySource.isEmpty)
                try check(DeezerSourceTransportScope.configured(["jioSaavn":["media.example.com","media.example.com"]],enabledKeys:[]).approvedHostsBySource.isEmpty)
                do {
                    _ = try await scope.acquire(source:.apolloTube,descriptor:.independent(tubeResult(mime:"audio/mp4")))
                    throw HandoffLabError.assertion
                } catch DeezerAuthorizedMediaTransportError.outsideScope {}
            }
            try await test("disk writer retains exact bytes and rejects repeated finish") {
                let bytes = m4aAAC
                let writer = try DeezerFiniteAudioWriter(format:.m4a)
                try writer.append(Data(bytes.prefix(40)))
                try writer.append(Data(bytes.dropFirst(40)))
                let lease = try writer.finish(expected:Int64(bytes.count))
                try check(try Data(contentsOf:lease.url) == bytes)
                do {
                    _ = try writer.finish(expected:Int64(bytes.count))
                    throw HandoffLabError.assertion
                } catch DeezerOwnedAudioError.alreadyConsumed {}
                do {
                    try writer.append(Data([1]))
                    throw HandoffLabError.assertion
                } catch DeezerOwnedAudioError.alreadyConsumed {}
            }
            try await test("finite FLAC length cap expands without widening AAC or accepting incomplete files") {
                let flac = 128 * 1024 * 1024
                let aac = 32 * 1024 * 1024
                try check(DeezerAuthorizedMediaTransport.maximumBytes(for:.flac) == flac &&
                          DeezerAuthorizedMediaTransport.maximumBytes(for:.m4a) == aac)
                try DeezerAuthorizedMediaTransport.finish(count:flac,expected:Int64(flac),format:.flac)
                for (format,count) in [(DeezerOwnedAudioFormat.flac,flac+1),(.m4a,aac+1)] {
                    do {
                        try DeezerAuthorizedMediaTransport.finish(count:count,expected:Int64(count),format:format)
                        throw HandoffLabError.assertion
                    } catch DeezerAuthorizedMediaTransportError.oversized {}
                }
                let writer = try DeezerFiniteAudioWriter(format:.flac)
                try writer.append(Data(repeating:0,count:64))
                do {
                    _ = try writer.finish(expected:65)
                    throw HandoffLabError.assertion
                } catch DeezerAuthorizedMediaTransportError.incomplete {}
            }
            try await test("AAC staged MIME requires matching native container, not just codec") {
                for (bytes,ext,correct,wrong) in [
                    (m4aAAC,"m4a",DeezerOwnedAudioFormat.m4a,DeezerOwnedAudioFormat.aac),
                    (adtsAAC,"aac",DeezerOwnedAudioFormat.aac,DeezerOwnedAudioFormat.m4a)
                ] {
                    try withAACFixture(bytes,ext:ext) { url in
                        let observed = try DeezerLocalAACInspector.observe(url,expectedFormat:correct)
                        try check(observed.codec == .aac)
                        do {
                            _ = try DeezerLocalAACInspector.observe(url,expectedFormat:wrong)
                            throw HandoffLabError.assertion
                        } catch DeezerLocalMediaInspectionError.unsupportedContainer {}
                    }
                }
            }
            try await test("verified quality badges and MIME preserve observed source format") {
                try check(audio().verifiedLosslessLabel == "FLAC · CD / HiFi")
                try check(audio(rate:48000).verifiedLosslessLabel == "FLAC")
                try check(audio(rate:96000,bits:24).verifiedLosslessLabel == "FLAC · Hi-Res")
                try check(audio(rate:44100,bits:24).verifiedLosslessLabel == "FLAC · Hi-Res")
                try check(audio(channels:1).verifiedLosslessLabel == "FLAC")
                try check(audio(bits:nil).verifiedLosslessLabel == nil)
                try check(audio(codec:.aac,bits:nil).verifiedQualityLabel == "Standard")
                try check(audio(codec:.opus,rate:48000,bits:nil).verifiedLosslessLabel == nil)
                try check(audio(codec:.eac3,rate:48000,bits:nil,atmos:true).verifiedQualityLabel == "Dolby Atmos")
                try check(audio(codec:.eac3,rate:48000,bits:nil).verifiedQualityLabel == "Standard")
                try check(DeezerOwnedAudioFormat.flac.mimeType == "audio/flac")
                try check(DeezerOwnedAudioFormat.m4a.mimeType == "audio/mp4")
                try check(DeezerOwnedAudioFormat.aac.mimeType == "audio/aac")
                try check(DeezerOwnedAudioFormat.caf.mimeType == "audio/x-caf")
            }
            try await test("large download consent is distinct from transport size validation") {
                let limit: Int64 = 60 * 1024 * 1024
                try DeezerAuthorizedMediaTransport.requireConsent(bytes:limit,unconfirmedLimit:limit)
                try DeezerAuthorizedMediaTransport.requireConsent(bytes:-1,unconfirmedLimit:limit)
                do {
                    try DeezerAuthorizedMediaTransport.requireConsent(bytes:limit+1,unconfirmedLimit:limit)
                    throw HandoffLabError.assertion
                } catch DeezerOwnedAudioError.confirmationRequired(let bytes) {
                    try check(bytes == limit+1)
                }
                try DeezerAuthorizedMediaTransport.requireConsent(bytes:limit+1,unconfirmedLimit:nil)
            }
            try await test("JioSaavn MP3 finite route matches declared codec and canonical identity") {
                let r = try HandoffRig(), p = try await jioPreparation(r)
                let result = try await DeezerMediaAdmission.inspectResolvedJioSaavn(p,current:{r.context},now:{r.now},
                    resolve:{ _ in jioResult(mime:"audio/mpeg") },probe:{ t,_ in
                        receipt(t,observed:audio(codec:.mp3,rate:44100,bits:nil),expiry:r.now.addingTimeInterval(60))
                    })
                try check(result.admission.observed.codec == .mp3)
                let media = try DeezerAuthorizedMediaTransport.prepare(.independent(jioResult(mime:"audio/mpeg")),
                    approvedHosts:["example.invalid"])
                try check(media.format == .mp3)
            }
            try await test("owned Opus containers require bounded actual PCM prefix evidence") {
                let tracks = [DeezerDemuxTrackFacts(index:0,codec:"opus",sampleRateHz:48000,channels:2,isJOCProfile:false)]
                for (container,mime,format) in [("matroska,webm","audio/webm",DeezerOwnedAudioFormat.webm),
                                                ("ogg","application/ogg",DeezerOwnedAudioFormat.ogg)] {
                    let evidence = try DeezerEngineDemuxPolicy.project(container:container,duration:120,tracks:tracks)
                    let observed = try DeezerEngineDemuxPolicy.observedOpus(evidence,decodedPCMBytes:4800 * 8)
                    try check(observed.codec == .opus && observed.bitDepth == nil && observed.durationSeconds == 120)
                    let actualFormat = try DeezerAuthorizedMediaTransport.format(for:mime)
                    try check(actualFormat == format)
                    for invalid in [0,1,8,1_048_577] {
                        do {
                            _ = try DeezerEngineDemuxPolicy.observedOpus(evidence,decodedPCMBytes:invalid)
                            throw HandoffLabError.assertion
                        } catch DeezerLocalMediaInspectionError.noDecodedAudio {}
                    }
                }
            }
            print("D3.4B + owned provider composition PASS: 115/115 cases")
        } catch { print("D3.4B FAIL \(error)"); exit(1) }
    }
}


private actor PreparationFixture {
    private(set) var calls = 0
    let deny: Bool
    init(deny: Bool = false) { self.deny = deny }

    @MainActor var preparation: DeezerIndependentAudioPreparation {
        .init(loader: .init(catalogue: DeezerUnifiedCatalogue { try await self.exchange($0) }))
    }

    func exchange(_ request: URLRequest) throws -> DeezerHTTPPayload {
        calls += 1
        guard request.url?.path == "/track/9" else { throw HandoffLabError.assertion }
        if deny { return .init(status:403,mimeType:"application/json",body:Data("{}".utf8)) }
        let json = #"{"id":9,"title":"GANG GANG","duration":240,"explicit_lyrics":true,"isrc":"USSM12503074","artist":{"id":2,"name":"JACKBOYS"},"album":{"id":7,"title":"JACKBOYS"},"contributors":[{"id":3,"name":"Sheck Wes","role":"Featured"}]}"#
        return .init(status:200,mimeType:"application/json",body:Data(json.utf8))
    }
}

private extension CarrierHandoffLab {
    @MainActor static func candidate(id: String = "AAAAAAAAAAA", title: String = "GANG GANG",
                                     kind: CatalogueCarrierKind = .studioAudio) -> CatalogueCarrierCandidate {
        .init(playbackID:id,title:title,performers:["JACKBOYS"],album:"JACKBOYS",
              durationSeconds:240,isrc:"USSM12503074",explicit:true,kind:kind)
    }

    @MainActor static func preparationRejected(_ expected: DeezerIndependentPreparationError,
                                                _ body: @MainActor () async throws -> Void) async throws {
        do { try await body(); throw HandoffLabError.assertion }
        catch let error as DeezerIndependentPreparationError { try check(error == expected) }
    }
}


private extension CarrierHandoffLab {
    @MainActor static func audio(codec: DeezerObservedCodec = .flac, rate: Int = 44100,
                                 bits: Int? = 16, channels: Int = 2, duration: Double = 240,
                                 atmos: Bool = false) -> DeezerObservedAudio {
        .init(codec:codec,sampleRateHz:rate,bitDepth:bits,channels:channels,
              durationSeconds:duration,hasVerifiedAtmos:atmos)
    }
    @MainActor static func receipt(_ t: DeezerMediaProbeTicket, observed: DeezerObservedAudio,
                                   expiry: Date) -> DeezerMediaProbeReceipt {
        .init(probeID:t.probeID,attemptID:t.attemptID,carrierID:t.carrierID,observed:observed,expiresAt:expiry)
    }
    @MainActor static func mediaRejected(_ expected: DeezerMediaAdmissionError,
                                         _ body: @MainActor () async throws -> Void) async throws {
        do { try await body(); throw HandoffLabError.assertion }
        catch let e as DeezerMediaAdmissionError { try check(e == expected) }
    }
}


private extension CarrierHandoffLab {
    // Original generated 100 ms stereo silence, FLAC 16/44.1 and 24/96.
    // No external copyrighted track, network, encoder or fixture dependency.
    @MainActor static var cdFLAC: Data {
        Data(base64Encoded:"ZkxhQwAAACISABIAAAAQAAAQCsRC8AAAETqILHAppQl3abhb0Xb1dSaEhAAALAwAAABMYXZmNjEuNy4xMDMBAAAAFAAAAGVuY29kZXI9TGF2ZjYxLjcuMTAz//h5GAAROesAAAAAAACUJQ==")!
    }
    @MainActor static var hiResFLAC: Data {
        Data(base64Encoded:"ZkxhQwAAACIgACAAAAAQAAASF3ADcAAAJYAlCqL8ueR/AQTb3PzgqIb8hAAALAwAAABMYXZmNjEuNy4xMDMBAAAAFAAAAGVuY29kZXI9TGF2ZjYxLjcuMTAz//jbHADiAAAAAAAAAAAMaf/4exwBBX/KAAAAAAAAAABK5g==")!
    }
    @MainActor static func withFLACFixture<T>(_ data: Data, _ body: (URL) throws -> T) throws -> T {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:directory) }
        let url = directory.appendingPathComponent("fixture.flac")
        try data.write(to:url)
        return try body(url)
    }
}


private extension CarrierHandoffLab {
    // Original FFmpeg-generated quarter-second silence; independently
    // inspected with ffprobe. M4A AAC-LC stereo 44.1 kHz and mono ADTS 48 kHz.
    @MainActor static var m4aAAC: Data {
        Data(base64Encoded:"AAAAHGZ0eXBNNEEgAAACAE00QSBpc29taXNvMgAAAyptb292AAAAbG12aGQAAAAAAAAAAAAAAAAAAAPoAAAA+gABAAABAAAAAAAAAAAAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAACAAACVXRyYWsAAABcdGtoZAAAAAMAAAAAAAAAAAAAAAEAAAAAAAAA+gAAAAAAAAAAAAAAAQEAAAAAAQAAAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAEAAAAAAAAAAAAAAAAAAACRlZHRzAAAAHGVsc3QAAAAAAAAAAQAAAPoAAAQAAAEAAAAAAc1tZGlhAAAAIG1kaGQAAAAAAAAAAAAAAAAAAKxEAAAvEVXEAAAAAAAtaGRscgAAAAAAAAAAc291bgAAAAAAAAAAAAAAAFNvdW5kSGFuZGxlcgAAAAF4bWluZgAAABBzbWhkAAAAAAAAAAAAAAAkZGluZgAAABxkcmVmAAAAAAAAAAEAAAAMdXJsIAAAAAEAAAE8c3RibAAAAGpzdHNkAAAAAAAAAAEAAABabXA0YQAAAAAAAAABAAAAAAAAAAAAAgAQAAAAAKxEAAAAAAA2ZXNkcwAAAAADgICAJQABAASAgIAXQBUAAAAAAfQAAAAKLQWAgIAFEhBW5QAGgICAAQIAAAAgc3R0cwAAAAAAAAACAAAACwAABAAAAAABAAADEQAAABxzdHNjAAAAAAAAAAEAAAABAAAADAAAAAEAAABEc3RzegAAAAAAAAAAAAAADAAAABcAAAAGAAAABgAAAAYAAAAGAAAABgAAAAYAAAAGAAAABgAAAAYAAAAGAAAABgAAABRzdGNvAAAAAAAAAAEAAANWAAAAGnNncGQBAAAAcm9sbAAAAAIAAAAB//8AAAAcc2JncAAAAAByb2xsAAAAAQAAAAwAAAABAAAAYXVkdGEAAABZbWV0YQAAAAAAAAAhaGRscgAAAAAAAAAAbWRpcmFwcGwAAAAAAAAAAAAAAAAsaWxzdAAAACSpdG9vAAAAHGRhdGEAAAABAAAAAExhdmY2MS43LjEwMwAAAAhmcmVlAAAAYW1kYXTeAgBMYXZjNjEuMTkuMTAxAEIgCMEYOCEQBGCMHCEQBGCMHCEQBGCMHCEQBGCMHCEQBGCMHCEQBGCMHCEQBGCMHCEQBGCMHCEQBGCMHCEQBGCMHCEQBGCMHA==")!
    }
    @MainActor static var adtsAAC: Data {
        Data(base64Encoded:"//FMQAOf/N4CAExhdmM2MS4xOS4xMDEAAjBADv/xTEABf/wBGCAH//FMQAF//AEYIAf/8UxAAX/8ARggB//xTEABf/wBGCAH//FMQAF//AEYIAf/8UxAAX/8ARggB//xTEABf/wBGCAH//FMQAF//AEYIAf/8UxAAX/8ARggB//xTEABf/wBGCAH//FMQAF//AEYIAf/8UxAAX/8ARggBw==")!
    }
    @MainActor static func withAACFixture<T>(_ data: Data, ext: String, _ body: (URL) throws -> T) throws -> T {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:directory) }
        let url = directory.appendingPathComponent("fixture").appendingPathExtension(ext)
        try data.write(to:url)
        return try body(url)
    }
}


private extension CarrierHandoffLab {
    // Original 250 ms silence generated with FFmpeg/libopus and independently
    // checked with ffprobe. Native Apple CAF decode must still pass this lab.
    @MainActor static var stereoOpusCAF: Data {
        Data(base64Encoded:"Y2FmZgABAABkZXNjAAAAAAAAACBA53AAAAAAAG9wdXMAAAAAAAAAAAAAA8AAAAACAAAAAGNoYW4AAAAAAAAADABlAAIAAAAAAAAAAGluZm8AAAAAAAAAGQAAAAFlbmNvZGVyAExhdmY2MS43LjEwMwBkYXRhAAAAAAAAACsAAAAA/P/+/P/+/P/+/P/+/P/+/P/+/P/+/P/+/P/+/P/+/P/+/P/+/P/+cGFrdAAAAAAAAAAlAAAAAAAAAA0AAAAAAAAwwAAAAAAAAAAAAwMDAwMDAwMDAwMDAw==")!
    }
    @MainActor static var monoOpusCAF: Data {
        Data(base64Encoded:"Y2FmZgABAABkZXNjAAAAAAAAACBA53AAAAAAAG9wdXMAAAAAAAAAAAAAA8AAAAABAAAAAGNoYW4AAAAAAAAADABkAAEAAAAAAAAAAGluZm8AAAAAAAAAGQAAAAFlbmNvZGVyAExhdmY2MS43LjEwMwBkYXRhAAAAAAAAACsAAAAA+P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/++P/+cGFrdAAAAAAAAAAlAAAAAAAAAA0AAAAAAAAwwAAAAAAAAAAAAwMDAwMDAwMDAwMDAw==")!
    }
    @MainActor static var monoOpusOgg: Data {
        Data(base64Encoded:"T2dnUwACAAAAAAAAAAAOzgQPAAAAACC59/ABE09wdXNIZWFkAQE4AYC7AAAAAABPZ2dTAAAAAAAAAAAAAA7OBA8BAAAAwYBTigE9T3B1c1RhZ3MMAAAATGF2ZjYxLjcuMTAzAQAAAB0AAABlbmNvZGVyPUxhdmM2MS4xOS4xMDEgbGlib3B1c09nZ1MABBgwAAAAAAAADs4EDwIAAAA13j8aDQMDAwMDAwMDAwMDAwP4//74//74//74//74//74//74//74//74//74//74//74//74//4=")!
    }
}


private extension CarrierHandoffLab {
    @MainActor static func demuxTrack(codec: String = "opus", rate: Int = 48000,
                                      channels: Int = 2, joc: Bool = false) -> DeezerDemuxTrackFacts {
        .init(index:0,codec:codec,sampleRateHz:rate,channels:channels,isJOCProfile:joc)
    }
}


private extension CarrierHandoffLab {
    @MainActor static func tubePreparation(_ r: HandoffRig) async throws -> DeezerIndependentCandidateHandoff {
        let fixture = PreparationFixture()
        r.change(mode:.auto)
        return try await fixture.preparation.prepare(selected:r.selected,source:.apolloTube,
            expected:r.context,current:{r.context},search:{ _,_ in [candidate()] })
    }

    @MainActor static func tubeResult(id: String = "AAAAAAAAAAA", type: String? = "MUSIC_VIDEO_TYPE_ATV",
                                      url: String = "https://example.invalid/audio", mime: String = "audio/webm; codecs=opus",
                                      duration: Int = 240, lifetime: Int = 60) -> PlaybackResult {
        .init(streamUrl:url,itag:251,mimeType:mime,bitrate:128000,audioQuality:"AUDIO_QUALITY_MEDIUM",
              videoId:id,title:nil,author:nil,duration:duration,expiresInSeconds:lifetime,clientName:"fixture",
              musicVideoType:type,hasVideoContent:false,muxedStreamUrl:nil,loudnessDb:nil)
    }

    @MainActor static func tubeRejected(_ expected: DeezerApolloTubeOfferError,
                                       _ body: @MainActor () async throws -> Void) async throws {
        do { try await body(); throw HandoffLabError.assertion }
        catch let e as DeezerApolloTubeOfferError { try check(e == expected) }
    }
}


private extension CarrierHandoffLab {
    @MainActor static func jioPreparation(_ r: HandoffRig) async throws -> DeezerIndependentCandidateHandoff {
        let fixture = PreparationFixture()
        r.change(mode:.high)
        return try await fixture.preparation.prepare(selected:r.selected,source:.jioSaavn,
            expected:r.context,current:{r.context},search:{ _,_ in
                [candidate(id:"jiosaavn:track9",kind:.declaredAudio)]
            })
    }

    @MainActor static func jioResult(id: String = "jiosaavn:track9",
                                    mime: String = "audio/mp4", client: String = "jiosaavn",
                                    url: String = "https://example.invalid/audio",
                                    duration: Int = 240, lifetime: Int = 0, video: Bool = false) -> PlaybackResult {
        .init(streamUrl:url,itag:0,mimeType:mime,bitrate:320000,audioQuality:"jiosaavn-320",
              videoId:id,title:nil,author:nil,duration:duration,expiresInSeconds:lifetime,clientName:client,
              musicVideoType:nil,hasVideoContent:video,muxedStreamUrl:nil,loudnessDb:nil)
    }

    @MainActor static func jioRejected(_ expected: DeezerJioSaavnOfferError,
                                      _ body: @MainActor () async throws -> Void) async throws {
        do { try await body(); throw HandoffLabError.assertion }
        catch let e as DeezerJioSaavnOfferError { try check(e == expected) }
    }
}


private extension CarrierHandoffLab {
    /// Generate owned 240-second mono AAC silence using Apple's encoder.
    @MainActor static func generatedOwnedAAC() throws -> Data {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString,isDirectory:true)
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:dir) }
        let url = dir.appendingPathComponent("generated.m4a")
        do {
            let file = try AVAudioFile(forWriting:url,settings:[
                AVFormatIDKey:kAudioFormatMPEG4AAC, AVSampleRateKey:44100,
                AVNumberOfChannelsKey:1, AVEncoderBitRateKey:64000
            ],commonFormat:.pcmFormatFloat32,interleaved:false)
            guard let buffer = AVAudioPCMBuffer(pcmFormat:file.processingFormat,frameCapacity:4096),
                  let channel = buffer.floatChannelData?[0] else { throw HandoffLabError.assertion }
            for i in 0..<4096 { channel[i] = 0 }
            var remaining = 44100 * 240
            while remaining > 0 {
                let n = min(remaining,4096)
                buffer.frameLength = AVAudioFrameCount(n)
                try file.write(from:buffer)
                remaining -= n
            }
        }
        return try Data(contentsOf:url)
    }
}
