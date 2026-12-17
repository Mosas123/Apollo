import Foundation

@main struct PMAddonCorroborationLab {
    struct Track: Decodable {
        let title: String, artists: [String]
        let album: String?, duration: Int?, isrc: String?, explicit: Bool?
    }
    struct Pair: Decodable {
        let id, provider, truth, observedB0: String
        let source, candidate: Track
    }
    enum Failure: Error { case invalid }
    static func criteria(_ t:Track) -> AddonSourceResolver.Criteria {
        .init(title:t.title,artist:t.artists.first ?? "",album:t.album,duration:t.duration,
              isExplicit:t.explicit ?? false,isrc:EclipseRecordingIdentity.normalizedISRC(t.isrc),
              queries:[],canonicalArtists:t.artists,canonicalID:"deezer:track:fixture")
    }
    static func carrier(_ t:Track, id:String = "fixture") -> AddonTrack {
        AddonTrack(installationKey:"fixture",type:"music",id:id,title:t.title,poster:nil,detail:nil,
                   artist:t.artists.joined(separator:", "),album:t.album,durationSeconds:t.duration,isrc:t.isrc)
    }
    static func check(_ condition: Bool,_ name:String) throws {
        if !condition { print("PM11_FAIL \(name)"); throw Failure.invalid }
    }
    static func verdict(_ w:Track,_ c:Track) -> String? {
        AddonSourceResolver.canonicalRejection(carrier(c),for:criteria(w))
    }
    static func fixture(_ title:String,_ album:String = "Release",_ code:String? = "USAAA2600001",
                        _ duration:Int? = 200,_ artists:[String] = ["Band"],_ explicit:Bool? = false) -> Track {
        .init(title:title,artists:artists,album:album,duration:duration,isrc:code,explicit:explicit)
    }
    static func controls() throws {
        let base = fixture("Track")
        try check(verdict(base,fixture("Track","Compilation")) == nil,"same code cross-release")
        try check(verdict(base,fixture("Track","Compilation",nil)) == nil,"timing and identity without code")
        try check(verdict(base,fixture("Track","Compilation","invalid")) == nil,"malformed code is not identity; timing and credits required")
        try check(verdict(base,fixture("Track","Compilation","USAAA2600002")) == "isrc","different code")
        try check(verdict(base,fixture("Track","Compilation","USAAA2600001",210)) != nil,"timing exceeds rescue")
        try check(verdict(base,fixture("Track","Compilation","USAAA2600001",nil)) != nil,"unknown timing")
        try check(verdict(base,fixture("Track","Compilation","USAAA2600001",200,["Other"])) == "performer","different performer")
        try check(verdict(base,fixture("Track (Live)","Compilation")) != nil,"live")
        try check(verdict(base,fixture("Track (Instrumental)","Compilation")) != nil,"instrumental")
        try check(verdict(base,fixture("Track (Remix)","Compilation")) != nil,"remix")
        try check(verdict(fixture("A and B"),fixture("A + B","Compilation")) == nil,"standalone plus")
        try check(verdict(fixture("A and B"),fixture("A+B","Compilation")) != nil,"embedded plus")
        try check(verdict(fixture("A and B"),fixture("A + B","Compilation",nil)) != nil,"plus no code")
        try check(verdict(fixture("Track (Original Mix)"),fixture("Track")) == nil,"original omitted")
        try check(verdict(fixture("Track (Original Mix)"),fixture("Track (Other Remix)")) != nil,"original vs remix")
        try check(verdict(fixture("Track (Extended Mix)"),fixture("Track")) != nil,"extended not generic original")
        try check(verdict(fixture("Track (Original Mix)"),fixture("Track","Release",nil)) != nil,"original no code")
        try check(verdict(fixture("Track","Release","USAAA2600001",200,["Band"],true),fixture("Track (Clean)","Compilation")) != nil,"explicit conflict")
        try check(verdict(base,fixture("Track","Compilation","GBBBB2600002",202)) == nil,"different allocation series strict fallback")
        try check(verdict(base,fixture("Track","Compilation","USAAA2500002",200)) == nil,"different allocation year strict fallback")
        try check(verdict(base,fixture("Track","Compilation","GBBBB2600002",203)) != nil,"conflict timing too wide")
        try check(verdict(base,fixture("Track","Release","GBBBB2600002",nil)) != nil,"conflict timing absent")
        try check(verdict(base,fixture("Track","Compilation","GBBBB2600002",200,["Other"])) != nil,"conflict wrong artist")
        try check(verdict(base,fixture("Track (Instrumental)","Compilation","GBBBB2600002")) != nil,"conflict wrong version")
        let primary = carrier(base,id:"primary")
        let alternate = carrier(fixture("Track","Compilation",nil),id:"alternate")
        let other = carrier(fixture("Track","Compilation","GBBBB2600002"),id:"other")
        let rows = [alternate,primary,primary,other]
        try check(AddonSourceResolver.dedupe(rows,preferAtmos:false,preferHiRes:false,wantedISRC:base.isrc,preserveProviderAlternates:true).map(\.id) == ["primary","alternate","other"],"distinct verified carriers retained")
        try check(AddonSourceResolver.dedupe(rows,preferAtmos:false,preferHiRes:false,wantedISRC:base.isrc).map(\.id) == ["primary"],"legacy dedup unchanged")
        print("PM11_ADDON_GUARDS_PASS checks=26")
    }
    static func main() throws {
        try controls()
        let bytes = try Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))
        let rows = try JSONDecoder().decode([Pair].self,from:bytes).filter{$0.provider == "addon"}
        var counts = [String:[Int]]()
        var rescued = Set<String>()
        for row in rows {
            let w = criteria(row.source), c = carrier(row.candidate)
            let before = AddonSourceResolver.baselineRejection(c,for:w)
            let after = AddonSourceResolver.canonicalRejection(c,for:w)
            var stat = counts[row.truth,default:[0,0,0]]
            stat[0] += 1
            if before == nil { stat[1] += 1 }
            if after == nil { stat[2] += 1 }
            counts[row.truth] = stat
            if before == nil { try check(after == nil,"baseline regression \(row.id)") }
            if before != nil && after == nil {
                try check(row.truth != "different","new known wrong acceptance \(row.id)")
                rescued.insert(row.id)
                print("PM11_RESCUE id=\(row.id) old=\(before ?? "eligible") truth=\(row.truth)")
            }
        }
        try check(Set(["R01","R02","R12","R31","R32"]).isSubset(of:rescued),"real incident regression")
        for key in counts.keys.sorted() {
            let v = counts[key,default:[0,0,0]]
            print("PM11_REPLAY label=\(key) total=\(v[0]) beforeEligible=\(v[1]) afterEligible=\(v[2])")
        }
        print("PM11_REPLAY_PASS addonRows=\(rows.count) newlyEligible=\(rescued.count) audioVerified=false")
    }
}
