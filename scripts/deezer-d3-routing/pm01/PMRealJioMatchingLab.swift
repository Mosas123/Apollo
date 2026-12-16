import Foundation

// No audio, no provider installation data. Compare pinned prior handoff and
// current handoff on the same provider response and enriched catalogue row.
@main struct PMRealJioMatchingLab {
    enum Failure: Error { case invalid }
    struct RowResult: Encodable {
        let sample: String
        let index: Int
        let before: String
        let after: String
        let title: String
        let artists: [String]
        let album: String?
        let duration: Int?
        let codePresent: Bool
    }
    static func safeString(_ text:String) -> String {
        String(text.filter { character in character.unicodeScalars.allSatisfy { !CharacterSet.controlCharacters.contains($0) } }.prefix(180))
    }
    static func sanitized(_ bytes: Data) throws -> Data {
        guard bytes.count <= 2_000_000,
              let root = try JSONSerialization.jsonObject(with:bytes) as? [String:Any],
              let rows = root["results"] as? [[String:Any]], rows.count <= 10 else { throw Failure.invalid }
        let clean = rows.map { row -> [String:Any] in
            var out = row.filter { ["id","title","artist","album","isrc"].contains($0.key) }
            let source = row["more_info"] as? [String:Any] ?? [:]
            var more = source.filter { ["album","duration","isrc"].contains($0.key) }
            if let map = source["artistMap"] as? [String:Any] {
                var credits = [String:Any]()
                for key in ["primary_artists","featured_artists"] {
                    if let list = map[key] as? [[String:Any]] {
                        credits[key] = list.map { $0.filter { $0.key == "name" } }
                    } else if let raw = map[key] {
                        // Preserve invalid shape without retaining unneeded data.
                        if raw is NSNull { credits[key] = NSNull() } else { credits[key] = "invalid_shape" }
                    }
                }
                more["artistMap"] = credits
            }
            out["more_info"] = more
            return out
        }
        return try JSONSerialization.data(withJSONObject:["results":clean])
    }
    static func carriers(_ bytes: Data) async throws -> [MusicCatalogTrack] {
        let safe = try sanitized(bytes)
        return try await JioSaavnClient(transport:{request in
            guard let url = request.url else { throw Failure.invalid }
            return (safe,URLResponse(url:url,mimeType:"application/json",expectedContentLength:safe.count,textEncodingName:nil))
        }).search(query:"metadata validation",limit:10)
    }
    static func compare(_ selected: SongItem,_ candidate: MusicCatalogTrack) -> (String,String) {
        var legacy = candidate
        legacy.isrc = nil; legacy.jioMetadata = nil // same original Jio projection.
        return (PMBaselineCarrierHandoff.jioRejection(selected,legacy) ?? "eligible",
                DeezerCarrierHandoff.jioRejection(selected,candidate) ?? "eligible")
    }
    static func offline() async throws {
        let selected = SongItem(videoId:"deezer:track:1",title:"Example",artists:[YTArtist(name:"Band",id:nil)],
            album:"Release",duration:201,isExplicit:true,musicVideoType:nil,catalogID:"deezer:track:1",isrc:"USAAA2600001")
        let data = Data("""
        {"results":[
            {"id":"a","title":"Example","artist":"Band","more_info":{"album":"Release","duration":"201","artistMap":{"primary_artists":[{"name":"Band"}]}}},
            {"id":"b","title":"Example","artist":"Band","more_info":{"album":"Compilation","duration":"201","artistMap":{"primary_artists":[{"name":"Band"}]}}},
            {"id":"c","title":"Example","artist":"Band","more_info":{"album":"Compilation","duration":"201","isrc":"USAAA2600001","artistMap":{"primary_artists":[{"name":"Band"}]}}}
        ]}
        """.utf8)
        let c = try await carriers(data)
        guard c.count == 3 else { throw Failure.invalid }
        guard compare(selected,c[0]) == ("eligible","eligible"),
              compare(selected,c[1]) == ("eligible","release"),
              compare(selected,c[2]) == ("eligible","release") else { throw Failure.invalid }
        print("PM09_AB_CONTROL_PASS checks=3 sameCodeDifferentReleaseRemainsRejected=true")
    }
    static func live(_ dir:URL) async {
        let encoder = JSONEncoder()
        let samples: [(String,Int64)] = [("dracula",3818963601),("fania",42192641),("celia",4762499)]
        for (sample,id) in samples {
            guard let d = try? Data(contentsOf:dir.appendingPathComponent("deezer-\(id).json")),
                  let j = try? Data(contentsOf:dir.appendingPathComponent("jio-\(sample).json")) else {
                print("PM09_SAMPLE sample=\(sample) unavailable"); continue
            }
            do {
                let detail = try DeezerDetailParser.parse(DeezerTrackDetail.self,data:d,expectedID:id)
                let evidence = try DeezerRecordingEvidence(detail:detail,expectedID:id)
                guard let duration = evidence.durationSeconds, let explicit = evidence.explicit,
                      let album = evidence.album?.title else { throw Failure.invalid }
                let selected = SongItem(videoId:evidence.catalogueID,title:evidence.matchingTitle,
                    artists:evidence.performers.map{YTArtist(name:$0.name,id:nil)},album:album,
                    duration:duration,isExplicit:explicit,musicVideoType:nil,catalogID:evidence.catalogueID,isrc:evidence.isrc)
                let wanted = RowResult(sample:sample,index:-1,before:"canonical",after:"canonical",title:safeString(selected.title),artists:selected.artists.map{safeString($0.name)},album:safeString(album),duration:duration,codePresent:selected.isrc != nil)
                if let encoded = try? encoder.encode(wanted), let string = String(data:encoded,encoding:.utf8) { print("PM09_WANTED \(string)") }
                let c = try await carriers(j)
                var counts = [String:Int]()
                var beforeEligible = 0, afterEligible = 0, changed = 0
                for (i,candidate) in c.enumerated() {
                    let (before,after) = compare(selected,candidate)
                    if before == "eligible" { beforeEligible += 1 }
                    if after == "eligible" { afterEligible += 1 }
                    if before != after { changed += 1 }
                    counts[before + "->" + after, default:0] += 1
                    if before == "eligible" || after == "eligible" || before != after {
                        let row = RowResult(sample:sample,index:i,before:before,after:after,
                            title:safeString(candidate.title),
                            artists:(candidate.jioMetadata?.atomicCredits ?? [candidate.artist]).map(safeString),
                            album:candidate.jioMetadata?.album.map(safeString),
                            duration:candidate.jioMetadata?.duration,codePresent:candidate.isrc != nil)
                        if let data = try? encoder.encode(row), let message = String(data:data,encoding:.utf8) {
                            print("PM09_ROW \(message)")
                        }
                    }
                }
                let summary = counts.keys.sorted().map{"\($0):\(counts[$0,default:0])"}.joined(separator:",")
                print("PM09_SAMPLE sample=\(sample) rows=\(c.count) beforeEligible=\(beforeEligible) afterEligible=\(afterEligible) changed=\(changed) transitions=\(summary) playback=false")
            } catch {
                print("PM09_SAMPLE sample=\(sample) unavailable_or_invalid")
            }
        }
    }
    // Retrieval experiment using independent terms; no active query changes.
    static func queryStudy(_ dir:URL) async {
        let samples: [(String,Int64,[String])] = [
            ("dracula",3818963601,["base","guest"]),
            ("fania",42192641,["title","vocalist"]),
            ("celia",4762499,["title","reordered"])
        ]
        let encoder = JSONEncoder()
        for (sample,id,variants) in samples {
            guard let bytes = try? Data(contentsOf:dir.appendingPathComponent("deezer-\(id).json")),
                  let detail = try? DeezerDetailParser.parse(DeezerTrackDetail.self,data:bytes,expectedID:id),
                  let e = try? DeezerRecordingEvidence(detail:detail,expectedID:id),
                  let duration = e.durationSeconds, let explicit = e.explicit,
                  let album = e.album?.title else {
                print("PM10_QUERY sample=\(sample) catalogue_unavailable"); continue
            }
            let selected = SongItem(videoId:e.catalogueID,title:e.matchingTitle,
                artists:e.performers.map{YTArtist(name:$0.name,id:nil)},album:album,
                duration:duration,isExplicit:explicit,musicVideoType:nil,catalogID:e.catalogueID,isrc:e.isrc)
            if let data = try? encoder.encode(Array(DeezerCarrierHandoff.searchQueries(for:selected).prefix(2))),
               let message = String(data:data,encoding:.utf8) {
                print("PM10_ACTIVE_PLAN sample=\(sample) terms=\(message)")
            }
            for variant in variants {
                let label = sample + "-" + variant
                guard let data = try? Data(contentsOf:dir.appendingPathComponent("jio-\(label).json")) else {
                    print("PM10_QUERY sample=\(label) unavailable"); continue
                }
                do {
                    let candidates = try await carriers(data)
                    var beforeCount = 0, afterCount = 0
                    var reasons = [String:Int]()
                    for (index,candidate) in candidates.enumerated() {
                        let (before,after) = compare(selected,candidate)
                        if before == "eligible" { beforeCount += 1 }
                        if after == "eligible" { afterCount += 1 }
                        reasons[after, default:0] += 1
                        // Public bounded metadata only; no carrier IDs, URLs, or bodies.
                        let row = RowResult(sample:label,index:index,before:before,after:after,
                            title:safeString(candidate.title),
                            artists:(candidate.jioMetadata?.atomicCredits ?? [candidate.artist]).map(safeString),
                            album:candidate.jioMetadata?.album.map(safeString),
                            duration:candidate.jioMetadata?.duration,codePresent:candidate.isrc != nil)
                        if let encoded = try? encoder.encode(row), let message = String(data:encoded,encoding:.utf8) {
                            print("PM10_ROW \(message)")
                        }
                    }
                    let summary = reasons.keys.sorted().map{"\($0):\(reasons[$0,default:0])"}.joined(separator:",")
                    print("PM10_QUERY sample=\(label) rows=\(candidates.count) beforeEligible=\(beforeCount) afterEligible=\(afterCount) reasons=\(summary) playback=false")
                } catch {
                    print("PM10_QUERY sample=\(label) invalid_metadata")
                }
            }
        }
    }
    static func main() async throws {
        try await offline()
        if CommandLine.arguments.count == 3 && CommandLine.arguments[1] == "--query-study" {
            await queryStudy(URL(fileURLWithPath:CommandLine.arguments[2],isDirectory:true))
        } else if CommandLine.arguments.count == 2 {
            await live(URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true))
        }
    }
}
