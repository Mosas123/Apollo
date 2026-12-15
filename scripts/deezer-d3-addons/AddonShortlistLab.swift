import Foundation

@main struct AddonShortlistLab {
    static let now = Date(timeIntervalSince1970: 1000)
    static let wanted = CatalogueRecordingRequest(catalogueID:"deezer:track:9", title:"GANG GANG",
        performers:["JACKBOYS","Sheck Wes"], album:"JACKBOYS", durationSeconds:240,
        isrc:"USSM12503074", explicit:true)
    static func offer(key:String = "a", id:String = "track:9", artist:String? = "JACKBOYS", title:String = "GANG GANG",
                      isrc:String? = "USSM12503074", duration:Int? = 240, tier:String = "Lossless",
                      bits:Int? = 16, hz:Int? = 44100, encrypted:Bool = false,
                      expiry:Date? = nil, revision:UInt64 = 1, youtube:Bool = false) -> CatalogueAddonOffer {
        let track = AddonTrack(installationKey:key, type:"track", id:id, title:title, poster:nil,
                               detail:nil, artist:artist, album:"JACKBOYS", durationSeconds:duration, isrc:isrc)
        let kind: AddonStream.Kind = youtube ? .youtube("AAAAAAAAAAA") : .url(URL(string:"https://example.invalid/audio")!)
        let stream = AddonStream(kind:kind,mimeType:"audio/flac",bitrate:900,qualityTier:tier,
                                 isEncrypted:encrypted,sampleRateHz:hz,bitDepth:bits,expiresAt:expiry)
        return CatalogueAddonOffer(track:track,stream:stream,configurationRevision:revision)
    }
    static func shortlist(_ offers:[CatalogueAddonOffer], mode:MusicQualityMode = .lossless,
                          hiRes:Bool = false, atmos:Bool = false, keys:Set<String> = ["a","b"]) -> [CatalogueProvisionalAddon] {
        CatalogueAddonShortlist.eligible(for:wanted,offers:offers,enabledKeys:keys,
            configurationRevision:1,policy:.init(mode:mode,preferHiRes:hiRes,preferAtmos:atmos),now:now)
    }
    static func test(_ name:String,_ body:()->Bool) {
        guard body() else { print("D3.3A FAIL \(name)"); exit(1) }
        print("PASS \(name)")
    }
    static func main() {
        test("lossless CD works without Hi-Res") {
            let r = shortlist([offer(),offer(id:"hi",bits:24,hz:96000)])
            return r.count == 1 && r[0].offer.track.id == "track:9" && r[0].qualityRank == 3
        }
        test("Hi-Res opt-in preserves both eligible candidates") {
            let r = shortlist([offer(),offer(id:"hi",bits:24,hz:96000)],hiRes:true)
            return r.map(\.qualityRank) == [3,4]
        }
        test("CD mode still enforces CD independently") {
            shortlist([offer(),offer(id:"48",hz:48000),offer(id:"hi",bits:24,hz:96000)],mode:.cd,hiRes:true).count == 1
        }
        test("quality never overrides identity") {
            shortlist([offer(artist:"Other",bits:24,hz:96000),offer(isrc:"USSM12503075"),offer(title:"GANG GANG (Live)"),offer(duration:300)],hiRes:true).isEmpty
        }
        test("installation and configuration snapshot gates") {
            shortlist([offer(key:"disabled"),offer(revision:0),offer()],keys:["a"]).count == 1
        }
        test("encrypted expired and unverified video offers rejected") {
            shortlist([offer(encrypted:true),offer(expiry:now),offer(youtube:true),offer(expiry:now.addingTimeInterval(1))]).count == 1
        }
        test("real opaque addon ID preserves installation and track") {
            let r = shortlist([offer(key:"a",id:"provider:track:9"),offer(key:"b",id:"provider:track:9")])
            return r.count == 2 && r.allSatisfy { item in
                guard let ref = AddonPlaybackID.decode(item.evidence.carrierID.playbackID) else { return false }
                return ref.k == item.offer.track.installationKey && ref.i == item.offer.track.id &&
                       item.evidence.catalogueID == wanted.catalogueID
            }
        }
        test("ties remain provisional and no winner is manufactured") {
            let r = shortlist([offer(id:"one"),offer(id:"two")])
            return r.count == 2 && r.allSatisfy { $0.evidence.exactISRC }
        }
        test("secondary credits need corroboration") {
            shortlist([offer(artist:"Sheck Wes"),offer(artist:"Sheck Wes",duration:246)]).count == 1
        }
        test("automatic off does not shortlist and high is not lossless") {
            shortlist([offer()],mode:.off).isEmpty &&
            shortlist([offer(tier:"High",bits:nil,hz:nil)]).isEmpty &&
            shortlist([offer(tier:"High",bits:nil,hz:nil)],mode:.high).count == 1
        }
        test("CD and HiFi aliases share lossless rank, not Hi-Res") {
            let labels = ["CD","HiFi","Hi-Fi","Hi Fi","CD/HiFi","HiFi Lossless","lossless"]
            let offers = labels.enumerated().map { offer(id:"alias-\($0.offset)",tier:$0.element) }
            let cd = shortlist(offers,mode:.cd)
            let lossless = shortlist(offers,mode:.lossless)
            return cd.count == labels.count && lossless.count == labels.count
                && cd.allSatisfy { $0.qualityRank == 3 }
                && lossless.allSatisfy { $0.qualityRank == 3 }
                && shortlist(offers,mode:.high).isEmpty
                && shortlist([offer(tier:"HiFi",bits:24,hz:96000)],mode:.lossless).isEmpty
                && shortlist([offer(tier:"HiFi",bits:20,hz:44100)],mode:.lossless).isEmpty
                && shortlist([offer(tier:"Hi-Res",bits:24,hz:96000)],hiRes:true).first?.qualityRank == 4
                && AddonStreamQualityPolicy.hasCDHiFiHint("CD · 16/44.1")
                && AddonStreamQualityPolicy.hasCDHiFiHint("Hi-Fi")
                && !AddonStreamQualityPolicy.hasCDHiFiHint("CDN")
        }
        print("D3.3A PASS: 11/11 cases")
    }
}
