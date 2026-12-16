import Foundation

// Research-only evidence input, never inferred from expected test labels.
// Each attestation is scoped to one recording code and exact observed forms.
struct PMRecordingAttestation: Decodable {
    let code: String
    let titles: [String]
    let creditForms: [[String]]
    let canonicalTitle: String
    let canonicalArtists: [String]
    let provenance: [String]
}

enum PMContextualPrototype {
    // Decode once, not recursively; no HTML parser/network or fuzzy aliasing.
    static func decode(_ value: String) -> String {
        let entities = ["&amp;":"&", "&quot;":"\"", "&apos;":"'", "&#39;":"'", "&#38;":"&", "&#34;":"\""]
        let regex = try! NSRegularExpression(pattern: "&(?:amp|quot|apos|#39|#38|#34);")
        let ns = value as NSString
        var result = value
        for match in regex.matches(in:value,range:NSRange(location:0,length:ns.length)).reversed() {
            if let replacement = entities[ns.substring(with:match.range)] {
                result = (result as NSString).replacingCharacters(in:match.range,with:replacement)
            }
        }
        return result
    }
    private static func copy(_ track: PMTrack, title: String? = nil, artists: [String]? = nil) -> PMTrack {
        PMTrack(title:title ?? track.title,artists:artists ?? track.artists,
                album:track.album,duration:track.duration,isrc:track.isrc,
                explicit:track.explicit,kind:track.kind)
    }
    private static func code(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let upper = raw.trimmingCharacters(in:.whitespacesAndNewlines).uppercased()
        let compact = upper.replacingOccurrences(of:"-",with:"")
        guard upper == compact || upper.range(of:"^[A-Z]{2}-[A-Z0-9]{3}-[0-9]{2}-[0-9]{5}$",options:.regularExpression) != nil,
              compact.range(of:"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$",options:.regularExpression) != nil else { return nil }
        return compact
    }
    // Preserve punctuation in scoped attestation forms; don't split band names
    // or infer that two institutions/artists are globally interchangeable.
    private static func key(_ s: String) -> String {
        s.folding(options:[.diacriticInsensitive,.caseInsensitive],locale:Locale(identifier:"en_US_POSIX"))
            .replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression)
            .trimmingCharacters(in:.whitespacesAndNewlines)
    }
    private static func credits(_ rows: [String]) -> [String] { rows.map(key).sorted() }
    private static func contextualPlus(_ title: String) -> String {
        // Only standalone plus signs in an unqualified title; C++ and A+B are
        // not aliases. The other title must explicitly spell the conjunction.
        guard title.range(of:#"[\[\]()]"#,options:.regularExpression) == nil else { return title }
        return title.replacingOccurrences(of:#"\s+\+\s+"#,with:" and ",options:.regularExpression)
    }
    static func evaluate(_ source: PMTrack, _ candidate: PMTrack,
                         attestations: [PMRecordingAttestation]) -> PMEvidence {
        func decoded(_ t: PMTrack) -> PMTrack {
            PMTrack(title:decode(t.title),artists:t.artists.map(decode),album:t.album.map(decode),
                    duration:t.duration,isrc:t.isrc,explicit:t.explicit,kind:t.kind)
        }
        var s = decoded(source), c = decoded(candidate)
        let base = PMEvidentialPrototype.evaluate(s,c)
        if base.verdict == .accept { return base }
        // Never override hard evidence of conflicting type or explicit content.
        if c.kind == "video" || base.reason == "explicit" || base.reason == "explicit_conflicting_metadata" { return base }
        guard let sc = code(s.isrc), sc == code(c.isrc),
              let sd = s.duration, let cd = c.duration, sd > 0, cd > 0,
              sd <= 86_400, cd <= 86_400, abs(sd-cd) <= 5 else { return base }
        var applied = ""
        let a = contextualPlus(s.title), b = contextualPlus(c.title)
        if (a != s.title || b != c.title), key(a) == key(b) {
            s = copy(s,title:a); c = copy(c,title:b); applied = "contextual_conjunction"
        }
        // No evidence for missing version, another code, extra artist, or an
        // arbitrary album-wide relationship. Ambiguous evidence fails closed.
        let matches = attestations.filter { grant in
            code(grant.code) == sc && !grant.provenance.isEmpty &&
            !grant.canonicalArtists.isEmpty && !grant.canonicalTitle.isEmpty &&
            grant.titles.map(key).contains(key(s.title)) &&
            grant.titles.map(key).contains(key(c.title)) &&
            grant.creditForms.map(credits).contains(credits(s.artists)) &&
            grant.creditForms.map(credits).contains(credits(c.artists))
        }
        if matches.count == 1, let g = matches.first {
            s = copy(s,title:g.canonicalTitle,artists:g.canonicalArtists)
            c = copy(c,title:g.canonicalTitle,artists:g.canonicalArtists)
            applied = "scoped_recording_evidence"
        } else if matches.count > 1 { return base }
        let result = PMEvidentialPrototype.evaluate(s,c)
        guard !applied.isEmpty, result.verdict == .accept else { return result }
        return PMEvidence(verdict:result.verdict,reason:applied,tier:result.tier,
                          confirmedCode:result.confirmedCode,delta:result.delta)
    }
}
