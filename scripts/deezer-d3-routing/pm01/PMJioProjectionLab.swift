import Foundation
import CoreFoundation

// PM-07 isolated projection. Do not infer audio type, explicit flags, or
// featured credits from a flat string/undifferentiated list.
struct PMJioEvidence {
    let title: String
    let atomicCredits: [String]?
    let displayCredit: String?
    let album: String?
    let isrc: String?
    let duration: Int?
    let conflicts: Set<String>

    private static func string(_ value: Any?) -> String? {
        guard let s = value as? String else { return nil }
        let v = s.trimmingCharacters(in: .whitespacesAndNewlines)
        return !v.isEmpty && v.count <= 300 ? v : nil
    }
    private static func code(_ value: Any?) -> String? {
        guard let raw = string(value) else { return nil }
        let upper = raw.uppercased()
        let canonical = upper.range(of:"^[A-Z]{2}-[A-Z0-9]{3}-[0-9]{2}-[0-9]{5}$",options:.regularExpression) != nil
            ? upper.replacingOccurrences(of:"-",with:"") : upper
        return canonical.range(of:"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$",options:.regularExpression) != nil ? canonical : nil
    }
    private static func names(_ value: Any?) -> [String]? {
        guard let rows = value as? [[String:Any]], rows.count <= 16 else { return nil }
        let names = rows.compactMap { string($0["name"]) }
        guard names.count == rows.count else { return nil }
        return names
    }
    private static func seconds(_ value:Any?) -> Int? {
        let number: Int?
        if let text = value as? String { number = Int(text) }
        else if let n = value as? NSNumber, CFGetTypeID(n) != CFBooleanGetTypeID(),
                let integer = Int(n.stringValue) { number = integer }
        else { number = nil }
        guard let number, (1...86400).contains(number) else { return nil }
        return number
    }
    static func project(_ row:[String:Any]) -> PMJioEvidence? {
        guard string(row["id"]) != nil, let title = string(row["title"]) else { return nil }
        let more = row["more_info"] as? [String:Any] ?? [:]
        let map = more["artistMap"] as? [String:Any] ?? [:]
        var conflicts = Set<String>()
        var credits: [String]?
        if let primary = names(map["primary_artists"]), !primary.isEmpty {
            if map["featured_artists"] == nil || names(map["featured_artists"]) != nil {
                let featured = names(map["featured_artists"]) ?? []
                var seen = Set<String>()
                credits = (primary + featured).filter { seen.insert($0).inserted }
            } else { conflicts.insert("credits") }
        } else if map["primary_artists"] != nil { conflicts.insert("credits") }
        let rootAlbum = string(row["album"]), nestedAlbum = string(more["album"])
        let album: String?
        if let a = rootAlbum, let b = nestedAlbum, a != b {
            conflicts.insert("album"); album = nil
        } else { album = rootAlbum ?? nestedAlbum }
        let rawFields = [row["isrc"],more["isrc"]].compactMap { $0 }.filter { !($0 is NSNull) }
        let rawCodes = rawFields.compactMap { string($0) }
        let codes = Set(rawCodes.compactMap { code($0) })
        let isrc: String?
        if rawFields.contains(where:{ !($0 is String) }) || rawCodes.contains(where:{code($0) == nil}) || codes.count > 1 {
            conflicts.insert("isrc"); isrc = nil
        } else { isrc = codes.first }
        return .init(title:title,atomicCredits:credits,displayCredit:string(row["artist"]),
                     album:album,isrc:isrc,duration:seconds(more["duration"]),conflicts:conflicts)
    }
    // M3 decodes raw text once. A missing field stays missing; do not promote
    // search rows into a declared audio media type.
    var track: PMTrack? {
        guard conflicts.isEmpty, let atomicCredits else { return nil }
        return PMTrack(title:title,artists:atomicCredits,album:album,duration:duration,
                       isrc:isrc,explicit:nil,kind:"unknown")
    }
}

@main struct PMJioProjectionLab {
    enum Failure: Error { case invalid }
    static func require(_ ok:Bool) throws { if !ok { throw Failure.invalid } }
    static func rows(_ data:Data) throws -> [[String:Any]] {
        guard data.count <= 2_000_000,
              let root = try JSONSerialization.jsonObject(with:data) as? [String:Any],
              let rows = root["results"] as? [[String:Any]], rows.count <= 10 else { throw Failure.invalid }
        return rows
    }
    static func offline() throws {
        let row:[String:Any] = ["id":"fixture","title":"A &amp; B","artist":"Band, Singer",
           "more_info":["album":"Release","duration":"201","isrc":"US-AAA-26-00001",
           "artistMap":["primary_artists":[["name":"Band, Inc."]],"featured_artists":[["name":"Singer"]],
                        "artists":[["name":"Writer"]]]]]
        guard let a = PMJioEvidence.project(row) else { throw Failure.invalid }
        try require(a.album == "Release")
        try require(a.isrc == "USAAA2600001")
        try require(a.atomicCredits == ["Band, Inc.","Singer"])
        try require(a.title == "A &amp; B" && PMContextualPrototype.decode(a.title) == "A & B")
        try require(a.duration == 201)
        try require(a.track?.kind == "unknown" && a.track?.explicit == nil)
        let wanted = PMTrack(title:"A & B",artists:["Band, Inc.","Singer"],album:"Release",
                             duration:201,isrc:"USAAA2600001",explicit:nil,kind:"unknown")
        guard let track = a.track else { throw Failure.invalid }
        try require(PMContextualPrototype.evaluate(wanted,track,attestations:[]).verdict != .accept)
        var edited = row
        edited["album"] = "Different"
        try require(PMJioEvidence.project(edited)?.conflicts.contains("album") == true)
        try require(PMJioEvidence.project(edited)?.track == nil)
        edited = row; edited["isrc"] = "USAAA2600002"
        try require(PMJioEvidence.project(edited)?.conflicts.contains("isrc") == true)
        try require(PMJioEvidence.project(edited)?.track == nil)
        edited = ["id":"fixture","title":"Title","artist":"A, B","more_info":["duration":true]]
        let flat = PMJioEvidence.project(edited)
        try require(flat?.atomicCredits == nil && flat?.track == nil && flat?.displayCredit == "A, B")
        try require(flat?.duration == nil && flat?.album == nil && flat?.isrc == nil)
        edited = ["id":"fixture","title":"Title","more_info":["artistMap":["primary_artists":[["name":"Band"]],"featured_artists":[["id":"missing"]]]]]
        try require(PMJioEvidence.project(edited)?.conflicts.contains("credits") == true)
        try require(PMJioEvidence.project(edited)?.track == nil)
        print("PM07_JIO_PROJECTION_PASS checks=15 noPlayback=true")
    }
    static func live(_ dir:URL) {
        for label in ["dracula","fania","celia"] {
            guard let bytes = try? Data(contentsOf:dir.appendingPathComponent("jio-\(label).json")) else {
                print("PM07_JIO sample=\(label) unavailable"); continue
            }
            do {
                let r = try rows(bytes)
                let projected = r.compactMap(PMJioEvidence.project)
                let album = projected.filter{$0.album != nil}.count
                let isrc = projected.filter{$0.isrc != nil}.count
                let atomic = projected.filter{$0.atomicCredits != nil}.count
                let duration = projected.filter{$0.duration != nil}.count
                let conflicts = projected.filter{ !$0.conflicts.isEmpty }.count
                let maps = r.compactMap{($0["more_info"] as? [String:Any])?["artistMap"] as? [String:Any]}
                let featured = maps.filter{($0["featured_artists"] as? [[String:Any]])?.isEmpty == false}.count
                let nestedAlbum = r.filter{($0["more_info"] as? [String:Any])?["album"] is String}.count
                let rootISRC = r.filter{$0["isrc"] is String}.count
                print("PM07_JIO sample=\(label) rows=\(r.count) projected=\(projected.count) album=\(album) nestedAlbum=\(nestedAlbum) isrc=\(isrc) rootISRC=\(rootISRC) atomicCredits=\(atomic) featuredRows=\(featured) duration=\(duration) conflicts=\(conflicts) audioType=unknown")
            } catch { print("PM07_JIO sample=\(label) invalid_metadata") }
        }
    }
    static func main() throws {
        try offline()
        if CommandLine.arguments.count == 2 { live(URL(fileURLWithPath:CommandLine.arguments[1],isDirectory:true)) }
    }
}
