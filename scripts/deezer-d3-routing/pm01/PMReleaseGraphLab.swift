import Foundation

// Isolated experiment: public release-track -> recording binding, not playback.
// API response shape: /ws/2/release/{id}?inc=recordings+artist-credits+isrcs&fmt=json
struct MBRelease: Decodable {
    let id, title: String
    let status: String?
    let media: [Medium]?
    struct Credit: Decodable { let name: String }
    struct Medium: Decodable {
        let count: Int
        let tracks: [Track]
        enum CodingKeys: String,CodingKey { case count = "track-count"; case tracks }
    }
    struct Track: Decodable {
        let id, title: String
        let length: Int?
        let credits: [Credit]?
        let recording: Recording
        enum CodingKeys: String,CodingKey {
            case id,title,length,recording
            case credits = "artist-credit"
        }
    }
    struct Recording: Decodable {
        let id: String
        let isrcs: [String]?
        let video: Bool?
    }
}

struct ReleaseGraph {
    let releases: [MBRelease]
    init(_ payloads: [(String,Data)]) throws {
        guard !payloads.isEmpty, payloads.count <= 6 else { throw Failure.invalidGraph }
        var result = [MBRelease]()
        var ids = Set<String>()
        for (expected,data) in payloads {
            guard data.count <= 2_000_000 else { throw Failure.invalidGraph }
            let r = try JSONDecoder().decode(MBRelease.self,from:data)
            guard UUID(uuidString:expected) != nil, r.id.lowercased() == expected.lowercased(),
                  ids.insert(r.id.lowercased()).inserted, r.status?.lowercased() == "official",
                  !r.title.isEmpty, let media = r.media, !media.isEmpty, media.count <= 20,
                  media.allSatisfy({ $0.count == $0.tracks.count && $0.count <= 200 }),
                  media.flatMap(\.tracks).allSatisfy({
                    UUID(uuidString:$0.id) != nil && UUID(uuidString:$0.recording.id) != nil
                  }) else { throw Failure.invalidGraph }
            result.append(r)
        }
        releases = result
    }
    enum Failure: Error { case invalidGraph }
    private func key(_ value: String) -> String {
        PMContextualPrototype.decode(value)
            .replacingOccurrences(of:"’",with:"'")
            .folding(options:[.caseInsensitive,.diacriticInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression)
            .trimmingCharacters(in:.whitespacesAndNewlines)
    }
    private func credits(_ value:[String]) -> [String] { value.map(key).sorted() }
    private func code(_ value:String) -> String? {
        let s = value.trimmingCharacters(in:.whitespacesAndNewlines).uppercased()
        guard s.range(of:"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$",options:.regularExpression) != nil else { return nil }
        return s
    }
    // Identity hypothesis only. A title/artist search score, global ISRC, or
    // release title alone is never an association between two tracks.
    func boundIDs(_ t: PMTrack) -> Set<String> {
        guard t.kind != "video", let album = t.album, !key(album).isEmpty,
              !key(t.title).isEmpty, !t.artists.isEmpty,
              t.artists.allSatisfy({ !key($0).isEmpty }),
              let seconds = t.duration, seconds > 0, seconds <= 86_400 else { return [] }
        if let raw = t.isrc, code(raw) == nil { return [] }
        var ids = Set<String>()
        for r in releases where key(r.title) == key(album) {
            for track in (r.media ?? []).flatMap(\.tracks) {
                guard key(track.title) == key(t.title),
                      let cs = track.credits, credits(cs.map(\.name)) == credits(t.artists),
                      let ms = track.length, ms > 0, ms <= 86_400_000,
                      abs(ms - seconds * 1000) <= 2500,
                      track.recording.video != true else { continue }
                if let raw = t.isrc, let wanted = code(raw),
                   !(track.recording.isrcs ?? []).compactMap(code).contains(wanted) { continue }
                ids.insert(track.recording.id.lowercased())
            }
        }
        return ids
    }
    func compare(_ a: PMTrack, _ b: PMTrack) -> String {
        if a.kind == "video" || b.kind == "video" { return "type_conflict" }
        if let x = a.explicit, let y = b.explicit, x != y { return "explicit_conflict" }
        if let x=a.isrc, let y=b.isrc, code(x) != code(y) { return "code_conflict" }
        let x = boundIDs(a), y = boundIDs(b)
        guard x.count == 1, y.count == 1 else { return "unbound_or_ambiguous" }
        return x == y ? "shared_recording_in_supplied_graph" : "different_recordings_in_supplied_graph"
    }
}

@main struct PMReleaseGraphLab {
    private static let r1 = "10000000-0000-4000-8000-000000000001"
    private static let r2 = "10000000-0000-4000-8000-000000000002"
    private static let i1 = "20000000-0000-4000-8000-000000000001"
    private static let i2 = "20000000-0000-4000-8000-000000000002"
    private static let code = "USAAA2600001"
    private static func track(_ id:String, _ title:String, _ people:[String], _ recording:String,
                              _ length:Int = 200000, _ isrcs:[String] = ["USAAA2600001"], _ video:Bool = false) -> [String:Any] {
        ["id":id,"title":title,"length":length,"artist-credit":people.map{["name":$0]},
         "recording":["id":recording,"isrcs":isrcs,"video":video]]
    }
    private static func release(_ id:String,_ title:String,_ tracks:[[String:Any]], count:Int? = nil) throws -> Data {
        try JSONSerialization.data(withJSONObject:["id":id,"title":title,"status":"Official",
            "media":[["track-count":count ?? tracks.count,"tracks":tracks]]])
    }
    private static func t(_ title:String,_ artist:[String],_ album:String?,_ duration:Int? = 200,
                          _ isrc:String? = nil,_ explicit:Bool? = nil,_ kind:String = "unknown") -> PMTrack {
        PMTrack(title:title,artists:artist,album:album,duration:duration,isrc:isrc,explicit:explicit,kind:kind)
    }

    private static func search(_ hits:[(String,[(String,String)])],count:Int? = nil) throws -> Data {
        try JSONSerialization.data(withJSONObject:[
            "count":count ?? hits.count, "offset":0,
            "recordings":hits.map { id,releases in
                ["id":id,"releases":releases.map{["id":$0.0,"title":$0.1,"status":"Official"]}]
            }
        ])
    }
    private static func discoveryChecks() async throws {
        let x = "30000000-0000-4000-8000-000000000001"
        let y = "30000000-0000-4000-8000-000000000002"
        let z = "30000000-0000-4000-8000-000000000003"
        let s = t("Song (with Guest)",["Band","Guest"],"Original")
        let c = t("Song",["Band"],"Collection")
        let a = try release(r1,"Original",[track(x,"Song (with Guest)",["Band","Guest"],i1)])
        let b = try release(r2,"Collection",[track(y,"Song",["Band"],i1)])
        let qa = try search([(i1,[(r1,"Original")])])
        let qb = try search([(i1,[(r2,"Collection")])])
        let good = ["Original":qa,"Collection":qb,"/ws/2/release/"+r1:a,"/ws/2/release/"+r2:b]
        var count = 0
        func run(_ label:String,_ expected:String,_ fixtures:[String:Data],_ left:PMTrack,_ right:PMTrack,
                 _ requests:Int) async {
            let d = PMEvidenceDiscovery { url in
                guard url.scheme == "https", url.host == "musicbrainz.org" else { throw FakeError.invalid }
                if url.path == "/ws/2/recording" {
                    let items = URLComponents(url:url,resolvingAgainstBaseURL:false)?.queryItems ?? []
                    guard items.first(where:{$0.name == "limit"})?.value == "8",
                          let query = items.first(where:{$0.name == "query"})?.value,
                          query.contains("recording:"), query.contains("artistname:") else { throw FakeError.invalid }
                    for name in ["Original","Collection"] where query.contains("release:\"\(name)\"") {
                        if let value = fixtures[name] { return value }
                    }
                    throw FakeError.invalid
                }
                guard let value = fixtures[url.path] else { throw FakeError.invalid }
                return value
            }
            let got = await d.compare(left,right)
            let calls = await d.requestCount
            precondition(got == expected && calls == requests,"\(label): \(got) requests=\(calls)")
            let reused = await d.compare(left,right)
            precondition(reused == "attempt_already_used","attempt reuse")
            count += 1
        }
        let same = "shared_recording_in_discovered_graph", unknown = "unbound_or_ambiguous"
        await run("two independent search results",same,good,s,c,4)
        await run("same query and release cached",same,good,s,s,2)
        var wrong = good
        wrong["Collection"] = try search([(i2,[(r2,"Collection")])])
        await run("search and release conflict","unavailable_or_invalid",wrong,s,c,4)
        var distinct = wrong
        distinct["/ws/2/release/"+r2] = try release(r2,"Collection",[track(y,"Song",["Band"],i2)])
        await run("different bound IDs","different_recordings_in_discovered_graph",distinct,s,c,4)
        var partial = good
        partial["Original"] = try search([(i1,[(r1,"Original")])],count:9)
        await run("truncated search page","budget_or_partial_results",partial,s,c,1)
        var ambiguous = good
        ambiguous["Collection"] = try search([(i1,[(r2,"Collection")]),(i2,[(r2,"Collection")])])
        ambiguous["/ws/2/release/"+r2] = try release(r2,"Collection",[track(y,"Song",["Band"],i1),track(z,"Song",["Band"],i2)])
        await run("ambiguous recording IDs",unknown,ambiguous,s,c,4)
        var tooMany = good
        tooMany["Original"] = try search([(i1,[(r1,"Original"),(r2,"Original"),("10000000-0000-4000-8000-000000000003","Original")])])
        await run("release fanout bounded","budget_or_partial_results",tooMany,s,c,1)
        var missing = good
        missing["Original"] = try search([])
        await run("no result","not_found",missing,s,c,1)
        var malformed = good
        malformed["Original"] = Data("{}".utf8)
        await run("missing schema","unavailable_or_invalid",malformed,s,c,1)
        var failed = good
        failed.removeValue(forKey:"/ws/2/release/"+r1)
        await run("transport failure","unavailable_or_invalid",failed,s,c,2)
        await run("no album","not_found",good,t("Song",["Band"],nil),c,0)
        await run("no timing","not_found",good,t("Song",["Band"],"Original",nil),c,0)
        await run("video","type_conflict",good,s,t("Song",["Band"],"Collection",200,nil,nil,"video"),0)
        await run("explicit conflict","explicit_conflict",good,t("Song",["Band"],"Original",200,nil,true),t("Song",["Band"],"Collection",200,nil,false),0)
        await run("code conflict","code_conflict",good,t("Song",["Band"],"Original",200,code),t("Song",["Band"],"Collection",200,"USAAA2600002"),0)
        let cancelled = PMEvidenceDiscovery { _ in throw CancellationError() }
        let cancellation = await cancelled.compare(s,c)
        let calls = await cancelled.requestCount
        precondition(cancellation == "cancelled" && calls == 1)
        count += 1
        print("PM05_DISCOVERY_PASS checks=\(count) maxRequests=6 maxReleasesPerSide=2 network=false playback=false")
    }
    private enum FakeError: Error { case invalid }

    static func main() async throws {
        if CommandLine.arguments.count == 3 {
            let a = "3b3a6630-91ef-4be8-9695-3bf8d3348fb8"
            let b = "529fea5d-60c9-4e54-af3a-87355c09f454"
            let g = try ReleaseGraph([(a,Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[1]))),
                                      (b,Data(contentsOf:URL(fileURLWithPath:CommandLine.arguments[2])))])
            let s = t("Hips Don’t Lie",["Shakira","Wyclef Jean"],"Oral Fixation, Vol. 2",220)
            let c = t("Hips Don't Lie",["Shakira","Wyclef Jean"],"Hips Don't Lie",220)
            let other = t("Hips Don't Lie (en español)",["Shakira","Wyclef Jean"],"Oral Fixation, Vol. 2",219)
            print("PM04_LIVE_METADATA positive=\(g.compare(s,c)) negative=\(g.compare(s,other)) sourceBindings=\(g.boundIDs(s).count) positiveBindings=\(g.boundIDs(c).count) negativeBindings=\(g.boundIDs(other).count) preselectedReleaseIDs=true playback=false")
            return
        }
        precondition(CommandLine.arguments.count == 1)
        let x = "30000000-0000-4000-8000-000000000001"
        let y = "30000000-0000-4000-8000-000000000002"
        let z = "30000000-0000-4000-8000-000000000003"
        let a = try release(r1,"Original",[track(x,"Song (with Guest)",["Band","Guest"],i1)])
        let same = track(y,"Song",["Band"],i1)
        let different = track(z,"Song (Spanish version)",["Band","Guest"],i2,200000,["USAAA2600002"])
        let b = try release(r2,"Collection",[same,different])
        let graph = try ReleaseGraph([(r1,a),(r2,b)])
        let s = t("Song (with Guest)",["Band","Guest"],"Original")
        let c = t("Song",["Band"],"Collection")
        let hit = "shared_recording_in_supplied_graph", miss = "unbound_or_ambiguous"
        var n = 0
        func check(_ name:String,_ expected:String,_ got:String) {
            precondition(expected == got,"\(name): \(got)"); n += 1
        }
        check("two independently bound release tracks",hit,graph.compare(s,c))
        check("no release",miss,graph.compare(s,t("Song",["Band"],nil)))
        check("no timing",miss,graph.compare(s,t("Song",["Band"],"Collection",nil)))
        check("wrong timing",miss,graph.compare(s,t("Song",["Band"],"Collection",207)))
        check("wrong title",miss,graph.compare(s,t("Song (Live)",["Band"],"Collection")))
        check("wrong artist",miss,graph.compare(s,t("Song",["Other"],"Collection")))
        check("invented collaborator",miss,graph.compare(s,t("Song",["Band","Other"],"Collection")))
        check("valid code",hit,graph.compare(s,t("Song",["Band"],"Collection",200,code)))
        check("invalid code",miss,graph.compare(s,t("Song",["Band"],"Collection",200,"bad")))
        check("unlisted code",miss,graph.compare(s,t("Song",["Band"],"Collection",200,"USAAA2600008")))
        check("different recording", "different_recordings_in_supplied_graph",graph.compare(s,t("Song (Spanish version)",["Band","Guest"],"Collection")))
        check("explicit disagreement","explicit_conflict",graph.compare(t("Song (with Guest)",["Band","Guest"],"Original",200,nil,true),t("Song",["Band"],"Collection",200,nil,false)))
        check("video","type_conflict",graph.compare(s,t("Song",["Band"],"Collection",200,nil,nil,"video")))
        check("code disagreement","code_conflict",graph.compare(t("Song (with Guest)",["Band","Guest"],"Original",200,code),t("Song",["Band"],"Collection",200,"USAAA2600002")))
        let duplicate = track(z,"Song",["Band"],i2)
        let ambiguous = try ReleaseGraph([(r1,a),(r2,try release(r2,"Collection",[same,duplicate]))])
        check("multiple recording IDs",miss,ambiguous.compare(s,c))
        let video = track(y,"Song",["Band"],i1,200000,[code],true)
        let videoGraph = try ReleaseGraph([(r1,a),(r2,try release(r2,"Collection",[video]))])
        check("catalogue video",miss,videoGraph.compare(s,c))
        do { _ = try ReleaseGraph([(r1,a),(r2,try release(r2,"Collection",[same],count:2))]); fatalError("truncated track list") }
        catch ReleaseGraph.Failure.invalidGraph { n += 1 }
        do { _ = try ReleaseGraph([(r2,a)]); fatalError("wrong response ID") }
        catch ReleaseGraph.Failure.invalidGraph { n += 1 }
        print("PM04_RELEASE_GRAPH_PASS checks=\(n) playback=false noNetwork=true")
        try await discoveryChecks()
    }
}
