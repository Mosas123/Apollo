import Foundation

// Research only. Not linked into Apollo. No calibrated probability is claimed.
struct PMTrack: Codable, Sendable {
    let title: String
    let artists: [String]
    let album: String?
    let duration: Int?
    let isrc: String?
    let explicit: Bool?
    let kind: String
}

enum PMVerdict: String, Sendable { case accept, reject, inconclusive }
struct PMEvidence: Sendable {
    let verdict: PMVerdict
    let reason: String
    let tier: Int
    let confirmedCode: String?
    let delta: Int?
}

enum PMEvidentialPrototype {
    private struct Parsed {
        var core: String
        var guests: [String] = []
        var tags: Set<String> = []
        var remixers: Set<String> = []
        var explicit: Bool?
        var conflict = false
    }

    private static func normalize(_ text: String) -> String { TextMatch.normalize(text) }
    private static func artistKey(_ text: String) -> String {
        normalize(text.replacingOccurrences(of: #"\s+[-–—]\s*topic\s*$"#,
                    with: "", options: [.regularExpression, .caseInsensitive]))
    }
    private static func code(_ value: String?) -> String? {
        guard let value else { return nil }
        let upper = value.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let compact: String
        if upper.range(of: "^[A-Z]{2}-[A-Z0-9]{3}-[0-9]{2}-[0-9]{5}$", options: .regularExpression) != nil {
            compact = upper.replacingOccurrences(of: "-", with: "")
        } else { compact = upper }
        guard compact.range(of: "^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$", options: .regularExpression) != nil else { return nil }
        return compact
    }

    private static func title(_ raw: String, explicit: Bool? = nil) -> Parsed {
        var out = Parsed(core: raw.trimmingCharacters(in: .whitespacesAndNewlines), explicit: explicit)
        let suffixes = [#"\s*[\[(]([^\])]+)[\])]\s*$"#, #"\s+[-–—]\s+(.+)$"#]
        let guest = #"(?i)^(?:feat\.?|ft\.?|featuring|with)\s+(.+)$"#
        func classify(_ value: String) -> Bool {
            let key = normalize(value)
            if let range = value.range(of: guest, options: .regularExpression),
               range.lowerBound == value.startIndex,
               let prefix = value.range(of: #"(?i)^(?:feat\.?|ft\.?|featuring|with)\s+"#, options: .regularExpression) {
                out.guests.append(String(value[prefix.upperBound...]))
                return true
            }
            let labels: [String:String] = [
                "live":"live", "en vivo":"live", "acoustic":"acoustic", "unplugged":"acoustic",
                "instrumental":"instrumental", "karaoke":"karaoke", "demo":"demo", "cover":"cover",
                "slowed":"slow", "sped up":"fast", "nightcore":"nightcore", "chopped":"chopped",
                "mixed":"mixed", "original mix":"original", "remix":"remix", "rework":"rework",
                "bootleg":"bootleg", "radio edit":"radioedit", "radio cut":"radioedit", "edit":"edit",
                "extended":"extended", "extended mix":"extended", "club mix":"clubmix", "dub":"dub", "dub mix":"dub"
            ]
            if let label = labels[key] { out.tags.insert(label); return true }
            for label in ["remix", "rework", "bootleg"] where key.hasSuffix(" " + label) {
                let name = String(key.dropLast(label.count + 1))
                guard !name.isEmpty else { continue }
                out.tags.insert(label); out.remixers.insert(name); return true
            }
            if key.range(of: #"^(?:\d{4} )?remaster(?:ed)?(?: \d{4})?$"#, options: .regularExpression) != nil {
                let year = key.split(separator: " ").first(where: { $0.count == 4 && $0.allSatisfy(\.isNumber) })
                out.tags.insert("remaster:" + (year.map { String($0) } ?? "?")); return true
            }
            if ["explicit","clean","censored","uncensored"].contains(key) {
                let value = key == "explicit" || key == "uncensored"
                if let previous = out.explicit, previous != value { out.conflict = true }
                out.explicit = value
                return true
            }
            if ["official audio","audio oficial","official video","official music video","lyrics","lyric video","visualizer"].contains(key) { return true }
            return false
        }
        for _ in 0..<8 {
            var removed = false
            for pattern in suffixes {
                guard let re = try? NSRegularExpression(pattern: pattern),
                      let m = re.firstMatch(in: out.core, range: NSRange(out.core.startIndex..., in: out.core)),
                      let all = Range(m.range, in: out.core),
                      let inner = Range(m.range(at: 1), in: out.core) else { continue }
                let value = String(out.core[inner]).trimmingCharacters(in: .whitespacesAndNewlines)
                if classify(value) {
                    out.core.removeSubrange(all); removed = true; break
                }
            }
            if !removed { break }
        }
        // Only an unbracketed feature marker is recognized; plain "with"
        // is deliberately not a title separator.
        if let re = try? NSRegularExpression(pattern: #"(?i)\s+(?:feat\.?|ft\.?|featuring)\s+(.+)$"#),
           let m = re.firstMatch(in: out.core, range: NSRange(out.core.startIndex..., in: out.core)),
           let all = Range(m.range, in: out.core), let value = Range(m.range(at: 1), in: out.core) {
            out.guests.append(String(out.core[value])); out.core.removeSubrange(all)
        }
        out.core = normalize(out.core)
        return out
    }

    // Expected catalogue credits stay atomic. Joined provider text may only
    // be split when all fragments independently match expected atomic credits.
    private static func observed(_ rows: [String], expected: Set<String>) -> Set<String>? {
        var result = Set<String>()
        for row in rows {
            let key = artistKey(row)
            guard !key.isEmpty else { continue }
            if expected.contains(key) { result.insert(key); continue }
            let parts = row.replacingOccurrences(of: #"(?i)\s+(?:feat\.?|ft\.?|featuring|with|&|and|x)\s+|[,;]"#,
                with: "|", options: .regularExpression).components(separatedBy: "|").map(artistKey)
            guard parts.count > 1, parts.allSatisfy({ !$0.isEmpty && expected.contains($0) }) else { return nil }
            result.formUnion(parts)
        }
        return result
    }

    private static func release(_ raw: String?) -> String {
        var value = normalize(raw ?? "")
        for suffix in ["super deluxe edition","deluxe edition","expanded edition","anniversary edition","deluxe","super deluxe"] {
            if value.hasSuffix(" " + suffix) { value = String(value.dropLast(suffix.count + 1)); break }
        }
        return value
    }

    static func evaluate(_ source: PMTrack, _ candidate: PMTrack) -> PMEvidence {
        let a = title(source.title, explicit: source.explicit)
        let b = title(candidate.title, explicit: candidate.explicit)
        let sCode = code(source.isrc), cCode = code(candidate.isrc)
        let exactCode = sCode != nil && sCode == cCode
        let delta: Int? = {
            guard let x = source.duration, let y = candidate.duration, x > 0, y > 0,
                  x <= 86_400, y <= 86_400 else { return nil }
            return abs(x-y)
        }()
        func reject(_ reason: String) -> PMEvidence {
            .init(verdict:.reject,reason:reason,tier:0,confirmedCode:nil,delta:delta)
        }
        func uncertain(_ reason: String) -> PMEvidence {
            .init(verdict:.inconclusive,reason:reason,tier:0,confirmedCode:nil,delta:delta)
        }
        if candidate.kind == "video" { return reject("video") }
        if a.conflict || b.conflict { return reject("explicit_conflicting_metadata") }
        if let ea = a.explicit, let eb = b.explicit, ea != eb { return reject("explicit") }
        if let sCode, let cCode, sCode != cCode { return reject("isrc") }
        guard !a.core.isEmpty, !b.core.isEmpty else { return uncertain("title_missing") }
        guard a.core == b.core else { return reject("core_title") }

        let hardA = a.tags.subtracting(["original"]), hardB = b.tags.subtracting(["original"])
        if hardA != hardB {
            if hardA.contains(where: { $0.hasPrefix("remaster:") }) || hardB.contains(where: { $0.hasPrefix("remaster:") }) {
                return uncertain("master_edition")
            }
            return reject("version")
        }
        if a.remixers != b.remixers {
            if a.remixers.isEmpty || b.remixers.isEmpty { return uncertain("remixer_missing") }
            return reject("remixer")
        }
        if a.tags.contains("original") != b.tags.contains("original"), !exactCode { return uncertain("original_mix") }
        if let delta, delta > 10 { return reject("duration") }
        guard let first = source.artists.first, !artistKey(first).isEmpty else { return uncertain("primary_missing") }
        let primary = artistKey(first)
        var expected = Set(source.artists.map(artistKey).filter { !$0.isEmpty })
        for guest in a.guests {
            if observed([guest], expected:expected) == nil { expected.insert(artistKey(guest)) }
        }
        guard let credited = observed(candidate.artists, expected:expected) else { return reject("unexpected_artist") }
        guard credited.contains(primary) else { return uncertain("primary_not_established") }
        guard let fromTitle = observed(b.guests, expected:expected) else { return reject("unexpected_guest") }
        guard credited.union(fromTitle) == expected else { return uncertain("credits_incomplete") }
        if candidate.kind != "studio" { return uncertain("audio_type") }
        if a.explicit != nil && b.explicit == nil && !exactCode { return uncertain("explicit_unknown") }

        let ar = release(source.album), br = release(candidate.album)
        let exactRelease = !ar.isEmpty && ar == br
        let ap = title(source.album ?? ""), bp = title(candidate.album ?? "")
        let selfTitledAlias = expected.count > 1 && ap.core == a.core && bp.core == a.core &&
            (!ap.guests.isEmpty || !bp.guests.isEmpty) &&
            observed(ap.guests + bp.guests, expected:expected) != nil
        if exactCode {
            guard (delta.map { $0 <= 5 } ?? exactRelease) else { return uncertain("isrc_timing") }
            return .init(verdict:.accept,reason:"corroborated_identifier",tier:3,confirmedCode:sCode,delta:delta)
        }
        guard let delta, delta <= 3 else { return uncertain("timing_not_corroborated") }
        guard exactRelease || selfTitledAlias else { return uncertain("release_not_corroborated") }
        return .init(verdict:.accept,reason:"complete_metadata",tier:2,confirmedCode:nil,delta:delta)
    }

    // Experiment only: rank evidence tiers, abstain on unresolved competing
    // recordings. Equal validated identifier means multiple equivalent carriers.
    static func select(_ rows: [(Int,PMEvidence)]) -> Int? {
        let eligible = rows.filter { $0.1.verdict == .accept }
        guard let tier = eligible.map({ $0.1.tier }).max() else { return nil }
        let best = eligible.filter { $0.1.tier == tier }
        if best.count == 1 { return best[0].0 }
        guard let identifier = best.first?.1.confirmedCode,
              best.allSatisfy({ $0.1.confirmedCode == identifier }) else { return nil }
        return best.sorted { x,y in
            let a = x.1.delta ?? Int.max, b = y.1.delta ?? Int.max
            return a == b ? x.0 < y.0 : a < b
        }.first?.0
    }
}
