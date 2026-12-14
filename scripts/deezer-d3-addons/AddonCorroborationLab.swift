import Foundation

enum LabError: Error { case assertion, transport }

@MainActor final class CorroborationRig {
    let wanted = CatalogueRecordingRequest(catalogueID:"deezer:track:9",title:"GANG GANG",
        performers:["JACKBOYS","Sheck Wes"],album:"JACKBOYS",durationSeconds:240,isrc:"USSM12503074",explicit:true)
    var context = CatalogueAddonResolutionContext(catalogueID:"deezer:track:9",selectionGeneration:UUID(),
        configurationRevision:1,enabledKeys:["a"],mode:.lossless,preferHiRes:false,preferAtmos:false)
    var searches = 0
    var lookups = 0
    var rows: [AddonTrack] = []
    var lookupID: String? = nil
    var mutateSearch = false
    var mutateLookup = false
    var failLookup = false
    func change() {
        context = .init(catalogueID:context.catalogueID,selectionGeneration:UUID(),
            configurationRevision:context.configurationRevision,enabledKeys:context.enabledKeys,
            mode:context.mode,preferHiRes:context.preferHiRes,preferAtmos:context.preferAtmos)
    }
    func track(_ id:String, artist:String = "JACKBOYS", isrc:String? = nil, key:String = "a", type:String = "track") -> AddonTrack {
        .init(installationKey:key,type:type,id:id,title:"GANG GANG",poster:nil,detail:nil,
              artist:artist,album:"JACKBOYS",durationSeconds:240,isrc:isrc)
    }
    func run(supports:Bool = true, key:String = "a") async throws -> [CatalogueCorroboratedAddon] {
        try await CatalogueAddonCorroboration.collect(request:wanted,installationKey:key,supportsLookup:supports,
            expected:context,current:{self.context},search:{ query, limit in
                self.searches += 1
                guard query == "JACKBOYS GANG GANG", limit == 50 else { throw LabError.assertion }
                if self.mutateSearch { self.change() }
                return self.rows
            },lookup:{ code in
                self.lookups += 1
                guard code == "USSM12503074" else { throw LabError.assertion }
                if self.mutateLookup { self.change() }
                if self.failLookup { throw LabError.transport }
                return self.lookupID
            })
    }
}
@main struct AddonCorroborationLab {
    @MainActor static func check(_ ok:Bool) throws { guard ok else { throw LabError.assertion } }
    @MainActor static func test(_ name:String,_ body:@MainActor () async throws -> Void) async throws {
        try await body(); print("PASS \(name)")
    }
    @MainActor static func main() async {
        do {
            try await test("one bounded search and one optional lookup; no winner") {
                let r = CorroborationRig(); r.rows = [r.track("one"),r.track("two")]; r.lookupID = "two"
                let out = try await r.run()
                try check(out.map { $0.track.id } == ["one","two"] && out.map(\.lookupCorroborated) == [false,true])
                try check(r.searches == 1 && r.lookups == 1)
            }
            try await test("lookup cannot create or rehabilitate a candidate") {
                let r = CorroborationRig(); r.rows = [r.track("one"),r.track("two"),r.track("wrong",artist:"Other")]; r.lookupID = "wrong"
                let out = try await r.run()
                try check(out.count == 2 && out.allSatisfy { !$0.lookupCorroborated })
            }
            try await test("positive ISRC skips optional lookup") {
                let r = CorroborationRig(); r.rows = [r.track("one"),r.track("two",isrc:"USSM12503074")]
                let out = try await r.run()
                try check(out.count == 2 && out[1].evidence.exactISRC && r.lookups == 0)
            }
            try await test("unsupported lookup and single candidate need no lookup") {
                let r = CorroborationRig(); r.rows = [r.track("one"),r.track("two")]
                let out = try await r.run(supports:false)
                try check(out.count == 2 && r.lookups == 0)
                r.rows = [r.track("one")]
                let single = try await r.run()
                try check(single.count == 1 && r.lookups == 0)
            }
            try await test("duplicate identical rows coalesce; conflicting IDs quarantine") {
                let r = CorroborationRig(); let good = r.track("one")
                r.rows = [good,good,r.track("two"),r.track("two",artist:"Other")]
                let out = try await r.run()
                try check(out.count == 1 && out[0].track.id == "one" && r.lookups == 0)
            }
            try await test("installation and type are isolated") {
                let r = CorroborationRig(); r.rows = [r.track("one",key:"b"),r.track("two",type:"episode"),r.track("three")]
                let out = try await r.run()
                try check(out.map { $0.track.id } == ["three"])
                do { _ = try await r.run(key:"b"); throw LabError.assertion }
                catch CatalogueAddonCorroborationError.disabled {}
                try check(r.searches == 1)
            }
            try await test("oversized candidate response fails closed") {
                let r = CorroborationRig(); r.rows = (0..<51).map { r.track(String($0)) }
                do { _ = try await r.run(); throw LabError.assertion }
                catch CatalogueAddonCorroborationError.tooManyCandidates {}
                try check(r.lookups == 0)
            }
            try await test("late search result discarded") {
                let r = CorroborationRig(); r.mutateSearch = true; r.rows = [r.track("one"),r.track("two")]
                do { _ = try await r.run(); throw LabError.assertion }
                catch CatalogueAddonCorroborationError.staleContext {}
                try check(r.lookups == 0)
            }
            try await test("late lookup result discarded") {
                let r = CorroborationRig(); r.mutateLookup = true; r.rows = [r.track("one"),r.track("two")]
                do { _ = try await r.run(); throw LabError.assertion }
                catch CatalogueAddonCorroborationError.staleContext {}
                try check(r.lookups == 1)
            }
            try await test("lookup transport failure propagates without retry") {
                let r = CorroborationRig(); r.failLookup = true; r.rows = [r.track("one"),r.track("two")]
                do { _ = try await r.run(); throw LabError.assertion }
                catch LabError.transport {}
                try check(r.searches == 1 && r.lookups == 1)
            }
            print("D3.3C PASS: 10/10 cases")
        } catch { print("D3.3C FAIL \(error)"); exit(1) }
    }
}
