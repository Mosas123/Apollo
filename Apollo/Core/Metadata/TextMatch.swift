import Foundation

/// Matching helpers for cross-catalogue metadata. YouTube names differ a lot
/// from Apple/Deezer: auto-generated channels are "Artist - Topic", labels add
/// "VEVO", "Official", "Music", "Records", and tracks carry "(Official Video)",
/// "feat. …", "- Remastered", etc. These helpers strip that noise so the same
/// recording matches across sources — and, just as important, so we *don't*
/// grab a wrong cover ("Drake" must not match "Drake Bell").
enum TextMatch {
    private static let suffixWords: [String] = [
        "official artist channel", "official music video", "official video",
        "official audio", "official", "vevo", "topic", "music", "records",
        "recordings", "channel", "tv"
    ]

    /// Lowercase, diacritic-insensitive, punctuation-light key.
    static func normalize(_ value: String) -> String {
        let folded = value.folding(
            options: [.caseInsensitive, .diacriticInsensitive],
            locale: .current
        )
        // Keep Unicode letters and digits. Dropping everything non-ASCII made
        // CJK/Arabic/Cyrillic titles normalize to "" and match any candidate.
        let allowed = CharacterSet.alphanumerics
        let scalars = folded.unicodeScalars.map { scalar -> Character in
            allowed.contains(scalar) ? Character(scalar) : " "
        }
        return String(scalars)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
            .lowercased()
    }

    /// Song title without bracketed qualifiers or a trailing "feat. …".
    static func normalizeTitle(_ value: String) -> String {
        var text = value
        text = text.replacingOccurrences(
            of: "\\s*[\\[(][^\\])]*[\\])]", with: "", options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: "\\s+(-\\s+)?(feat\\.?|ft\\.?|featuring)\\s+.*$",
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        // Drop trailing " - Remastered 2011", "- Live", "- Radio Edit"
        text = text.replacingOccurrences(
            of: "\\s+-\\s+(remaster(ed)?|live|radio edit|album version|single version).*$",
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        // Album editions: "Deluxe Edition", "Special Edition", …
        text = text.replacingOccurrences(
            of: "\\b(deluxe|special|expanded|anniversary|bonus) (edition|version)\\b.*$",
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        return normalize(text)
    }

    /// Title as it should be sent to a catalogue search: keeps casing, strips
    /// video/lyrics/remaster suffixes and featured acts.
    static func queryTitle(_ value: String) -> String {
        var text = value
        text = text.replacingOccurrences(
            of: "\\s*[\\[(][^\\])]*[\\])]", with: "", options: .regularExpression
        )
        text = text.replacingOccurrences(
            of: "\\s+(-\\s+)?(feat\\.?|ft\\.?|featuring)\\s+.*$",
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        text = text.replacingOccurrences(
            of: "\\s+-\\s+(official\\s+(music\\s+)?(video|audio)|lyrics?|lyric\\s+video|audio|video|visualizer).*$",
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        text = text.replacingOccurrences(
            of: "\\s+-\\s+(remaster(ed)?|live|radio edit|album version|single version).*$",
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Primary artist name, without channel suffixes or featured acts.
    static func normalizeArtist(_ value: String) -> String {
        var text = channelArtistName(value)
        // "Artist - Topic" (YouTube auto-generated channel)
        text = text.replacingOccurrences(
            of: "\\s+-\\s*topic\\s*$", with: "", options: [.regularExpression, .caseInsensitive]
        )
        // Take the first act when several are listed.
        for separator in [" feat. ", " feat ", " ft. ", " ft ", " featuring ", " & ", " x "] {
            if let range = text.range(of: separator, options: .caseInsensitive) {
                text = String(text[..<range.lowerBound])
            }
        }
        if let comma = text.firstIndex(of: ",") {
            text = String(text[..<comma])
        }
        var words = normalize(text).split(separator: " ").map(String.init)
        // Trim leading "the"
        if words.first == "the" { words.removeFirst() }
        // Strip known channel/label words from the end.
        while let last = words.last, suffixWords.contains(last) {
            words.removeLast()
        }
        // "AdeleVEVO" (no space) → "adele"
        if words.count == 1, let only = words.first, only.count > 4, only.hasSuffix("vevo") {
            words[0] = String(only.dropLast(4))
        }
        return words.joined(separator: " ")
    }

    /// Artist name to use in a catalogue query (keeps casing, strips noise).
    static func queryArtist(_ value: String) -> String {
        var text = channelArtistName(value)
        text = text.replacingOccurrences(
            of: "\\s+-\\s*topic\\s*$", with: "", options: [.regularExpression, .caseInsensitive]
        )
        for separator in [" feat. ", " feat ", " ft. ", " ft ", " featuring "] {
            if let range = text.range(of: separator, options: .caseInsensitive) {
                text = String(text[..<range.lowerBound])
            }
        }
        for word in suffixWords {
            text = text.replacingOccurrences(
                of: "\\s+\(word)\\s*$", with: "", options: [.regularExpression, .caseInsensitive]
            )
        }
        // Concatenated "ArtistVEVO" / "ArtistOfficial".
        text = text.replacingOccurrences(
            of: "(?<=[a-z0-9])(vevo|official)$", with: "", options: [.regularExpression, .caseInsensitive]
        )
        return text.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// VEVO channel names often join the artist's words. Expand camel case
    /// only for that explicit suffix, leaving ordinary stage names untouched.
    static func channelArtistName(_ value: String) -> String {
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.count > 4, trimmed.lowercased().hasSuffix("vevo") else { return value }
        return String(trimmed.dropLast(4))
            .replacingOccurrences(of: "(?<=[a-z])(?=[A-Z])", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    /// Recording/edition identity must be evaluated BEFORE normalizeTitle
    /// strips all parenthetical qualifiers. Otherwise "Niagara Falls
    /// (Instrumental)" becomes the same title as the vocal album recording.
    static func versionMarkers(_ value: String) -> Set<String> {
        // Read the unstripped title. Parentheses and suffixes can describe a
        // different recording; normalizing them away before matching is unsafe.
        let text = normalize(value)
        let words = Set(text.split(separator: " ").map(String.init))
        var markers: Set<String> = []
        if words.contains("instrumental") || words.contains("instrumentals") {
            markers.insert("instrumental")
        }
        for marker in [
            "karaoke", "remix", "mix", "live", "acoustic", "demo", "cover",
            "slowed", "nightcore", "clean", "explicit", "extended", "bootleg",
            "mashup", "medley", "rework", "edit", "remaster", "remastered",
            "reverb", "tribute", "rkt", "megamix", "enganchado", "enganchados", "turreo"
        ] where words.contains(marker) {
            markers.insert(marker)
        }
        if words.contains("sped"), words.contains("up") {
            markers.insert("sped-up")
        }
        if words.contains("a"), words.contains("cappella")
            || words.contains("acapella") || words.contains("acappella") {
            markers.insert("acappella")
        }
        if text.contains("radio edit") { markers.insert("radio-edit") }
        if text.contains("radio mix") { markers.insert("radio-mix") }
        if text.contains("album version") { markers.insert("album-version") }
        if text.contains("single version") { markers.insert("single-version") }
        if text.contains("en vivo") { markers.insert("live") }
        if text.contains("original mix") { markers.insert("original-mix") }
        return markers
    }

    static func versionsCompatible(_ lhs: String, _ rhs: String) -> Bool {
        versionMarkers(lhs) == versionMarkers(rhs)
    }

    /// Markers that mean another recording, not just another label. Explicit
    /// and clean are decided by `MusicVersionPolicy`; remasters, edits and
    /// album/single labels are the same performance.
    static let recordingMarkers: Set<String> = [
        "instrumental", "karaoke", "remix", "live", "acoustic", "demo", "cover",
        "slowed", "nightcore", "sped-up", "reverb", "acappella", "mashup",
        "medley", "rework", "bootleg", "extended", "tribute",
        // DJ edits and mixes common in Latin uploads.
        "rkt", "megamix", "enganchado", "enganchados", "turreo"
    ]

    /// Music videos often add intros, skits or longer endings: a video upload
    /// may differ from the track by a few seconds only; an audio upload by up
    /// to 45 s (lead-ins, slightly different masters). Unknown durations pass.
    static func carrierDurationFits(wanted: Int, candidate: Int, isVideo: Bool) -> Bool {
        guard wanted > 0, candidate > 0 else { return true }
        return abs(candidate - wanted) <= (isVideo ? 10 : 45)
    }

    /// A carrier whose title only contains the track's (or the reverse): a
    /// DJ mix, a medley, a long upload name. It must prove itself with a
    /// duration known on both sides that fits; a long mix has none to offer.
    static func partialTitleDurationFits(wanted: Int, candidate: Int, isVideo: Bool) -> Bool {
        guard wanted > 0, candidate > 0 else { return false }
        return carrierDurationFits(wanted: wanted, candidate: candidate, isVideo: isVideo)
    }

    /// A playable carrier must be the same recording: "7 Lágrimas" must not
    /// play "7 Lágrimas (Remix)", and a studio track must not play a live one.
    static func sameRecordingVersion(_ wanted: String, _ candidate: String) -> Bool {
        versionMarkers(wanted).intersection(recordingMarkers)
            == versionMarkers(candidate).intersection(recordingMarkers)
    }

    static func titlesMatch(_ lhs: String, _ rhs: String) -> Bool {
        guard versionsCompatible(lhs, rhs) else { return false }
        let a = normalizeTitle(lhs)
        let b = normalizeTitle(rhs)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        // Containment only for reasonably long strings, to avoid "Intro" hits.
        if a.count >= 4, b.count >= 4 {
            return a.contains(b) || b.contains(a)
        }
        return false
    }

    /// Karaoke/tribute/sped-up uploads that pollute catalogue matches.
    static func isSuspiciousVersion(_ title: String) -> Bool {
        // Inspect the ORIGINAL label: normalizeTitle deliberately discards
        // "(Instrumental)", "(Karaoke)" and other disqualifying variants.
        let text = normalize(title)
        let markers = [
            "karaoke", "tribute", "made famous", "instrumental",
            "8d audio", "sped up", "nightcore", "reverb",
            "in the style of", "cover by", "originally performed"
        ]
        return markers.contains { text.contains($0) }
    }

    static func albumsMatch(_ lhs: String, _ rhs: String) -> Bool {
        guard versionsCompatible(lhs, rhs) else { return false }
        let a = normalizeTitle(lhs)
        let b = normalizeTitle(rhs)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        if a.count >= 4, b.count >= 4 {
            return a.contains(b) || b.contains(a)
        }
        return false
    }

    static func artistsMatch(_ lhs: String, _ rhs: String) -> Bool {
        let a = normalizeArtist(lhs)
        let b = normalizeArtist(rhs)
        guard !a.isEmpty, !b.isEmpty else { return false }
        if a == b { return true }
        let aTokens = a.split(separator: " ")
        let bTokens = b.split(separator: " ")
        // "Drake" vs "Drake Bell" must NOT match: only allow containment when
        // the shorter name has at least two words ("New Order" in "New Order UK").
        if min(aTokens.count, bTokens.count) >= 2 {
            return a.contains(b) || b.contains(a)
        }
        return false
    }
}

extension TextMatch {
    /// At most three distinct queries; candidate verification is independent.
    static func carrierSearchQueries(title: String, artists: [String], album: String?) -> [String] {
        let title = queryTitle(title)
        guard !title.isEmpty else { return [] }
        let acts = performerActs(artists)
        var queries: [String] = []
        func add(_ parts: [String]) {
            let query = parts.filter { !$0.isEmpty }.joined(separator: " ")
            if !query.isEmpty, !queries.contains(query) { queries.append(query) }
        }
        add([title, acts.first ?? ""])
        if acts.count > 1 { add([title, acts[1]]) }
        if let album = album?.trimmingCharacters(in: .whitespacesAndNewlines), !album.isEmpty {
            add([title, acts.first ?? "", album])
        }
        return queries
    }

    struct RecordingQuery {
        let title: String
        let artist: String
    }

    /// Upload titles may identify the performers more accurately than the
    /// uploader field. Interpret that format only with explicit video markers,
    /// missing credits, or a prefix agreeing with the existing performer.
    static func recordingQuery(title: String, artist: String) -> RecordingQuery {
        let promotional = normalize(title)
        let marked = ["official video", "official music video", "video oficial", "official audio",
                      "audio oficial", "lyric video", "video lyric", "visualizer"].contains { promotional.contains($0) }
        for separator in [" - ", " – ", " — "] {
            guard let range = title.range(of: separator) else { continue }
            let prefix = String(title[..<range.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let track = String(title[range.upperBound...]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !prefix.isEmpty, !track.isEmpty,
               marked || artist.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || artistsMatch(prefix, artist) {
                return RecordingQuery(title: recordingTitle(track), artist: queryArtist(prefix))
            }
        }
        return RecordingQuery(title: recordingTitle(title), artist: queryArtist(artist))
    }

    /// Remove upload labels, preserving meaningful recording versions such as
    /// remix, live, acoustic, remaster and radio edit.
    static func recordingTitle(_ title: String) -> String {
        let label = #"(?:official(?:\s+music)?\s+(?:video|audio)|v[ií]deo\s+oficial|audio\s+oficial|lyric\s+video|lyrics?|letra|visuali[sz]er)"#
        var value = title.replacingOccurrences(
            of: #"\s*[\[(]\s*"# + label + #"\s*[\])]"#,
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        value = value.replacingOccurrences(
            of: #"\s+(?:[-–—|]\s*)?"# + label + #"\s*$"#,
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        value = value.replacingOccurrences(
            of: #"\s*[\[(]\s*(?:feat\.?|ft\.?|featuring)\s+[^\])]*[\])]"#,
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        value = value.replacingOccurrences(
            of: #"\s+(?:feat\.?|ft\.?|featuring)\s+.*$"#,
            with: "", options: [.regularExpression, .caseInsensitive]
        )
        return value.trimmingCharacters(in: .whitespacesAndNewlines)
    }

    static func recordingsMatch(_ lhs: String, _ rhs: String) -> Bool {
        guard versionsCompatible(lhs, rhs) else { return false }
        let a = normalize(recordingTitle(lhs))
        let b = normalize(recordingTitle(rhs))
        return !a.isEmpty && a == b
    }

    /// Some catalogues label the same credited collaboration "(with X)"
    /// and others "(feat. X)". Compare both the base and explicit guest
    /// credit; never equate a "with" recording to the uncredited solo track.
    private static func collaborationTitle(_ title: String) -> (base: String, guest: String)? {
        let pattern = #"(?i)\s*[\[(]\s*(?:with|feat\.?|ft\.?|featuring)\s+([^\])]+)\s*[\])]\s*$"#
        guard let expression = try? NSRegularExpression(pattern: pattern),
              let match = expression.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)),
              let full = Range(match.range, in: title), let guestRange = Range(match.range(at: 1), in: title) else { return nil }
        let base = normalize(recordingTitle(String(title[..<full.lowerBound])))
        let guest = normalize(String(title[guestRange]))
        guard !base.isEmpty, !guest.isEmpty else { return nil }
        return (base, guest)
    }

    private static func verifiedRecordingTitle(_ wanted: String, _ candidate: String) -> Bool {
        // Preserve all previously verified exact recording labels first.
        if recordingsMatch(wanted, candidate) { return true }
        guard versionsCompatible(wanted, candidate) else { return false }
        // An explicit "with" credit describes a particular collaboration.
        // Preserve the old matching policy for unrelated catalogue titles.
        let withPattern = #"(?i)\s*[\[(]\s*with\s+"#
        if wanted.range(of: withPattern, options: .regularExpression) != nil ||
            candidate.range(of: withPattern, options: .regularExpression) != nil {
            guard let a = collaborationTitle(wanted), let b = collaborationTitle(candidate) else { return false }
            return a.base == b.base && a.guest == b.guest
        }
        return false
    }

    /// Fail-closed policy for substituting audio from another catalogue.
    /// Unlike a search-result ranking, missing performer and missing timing
    /// without an exact album are NOT evidence of recording identity.
    /// A FLAC/Atmos quality label cannot bypass this verification.
    static func verifiedAudioSource(
        wantedTitle: String,
        wantedArtist: String,
        wantedAlbum: String? = nil,
        wantedDuration: Int? = nil,
        candidateTitle: String,
        candidateArtist: String?,
        candidateAlbum: String? = nil,
        candidateDuration: Int? = nil
    ) -> Bool {
        let performer = normalizeArtist(wantedArtist)
        guard !performer.isEmpty,
              let candidateArtist,
              performer == normalizeArtist(candidateArtist),
              verifiedRecordingTitle(wantedTitle, candidateTitle) else { return false }

        let requestedRelease = normalize(wantedAlbum ?? "")
        let foundRelease = normalize(candidateAlbum ?? "")
        if !requestedRelease.isEmpty, !foundRelease.isEmpty,
           requestedRelease != foundRelease { return false }

        let releaseVerified = !requestedRelease.isEmpty
            && !foundRelease.isEmpty && requestedRelease == foundRelease
        if let wantedDuration, wantedDuration > 0,
           let candidateDuration, candidateDuration > 0 {
            // Allow codec rounding/lead-in but not a materially different mix.
            return abs(candidateDuration - wantedDuration) <= max(8, wantedDuration / 30)
        }
        return releaseVerified
    }

    // Canonical catalogue playback: title and performer evidence are separate.
    // Do not use fuzzy similarity, strip meaningful edition markers, or infer
    // a guest merely because a candidate's title has the same base.
    enum CatalogueMatchRejection: String, Error, Sendable {
        case title, version, performer, release, duration, missingEvidence
    }

    private static func catalogueCreditKey(_ value: String) -> String {
        normalize(channelArtistName(value).replacingOccurrences(
            of: #"\s+[-–—]\s*topic\s*$"#, with: "", options: [.regularExpression, .caseInsensitive]))
    }

    private static func catalogueTitleParts(_ raw: String, allowEmbeddedGuest: Bool = true) -> (base: String, guest: String?) {
        // Remove promotional suffixes without stripping featured credits.
        let label = #"(?:official(?:\s+music)?\s+(?:video|audio)|v[ií]deo\s+oficial|audio\s+oficial|lyric\s+video|lyrics?|letra|visuali[sz]er)"#
        let value = raw.replacingOccurrences(of: #"\s*[\[(]\s*"# + label + #"\s*[\])]"#,
            with: "", options: [.regularExpression, .caseInsensitive])
            .replacingOccurrences(of: #"\s+(?:[-–—|]\s*)?"# + label + #"\s*$"#,
                with: "", options: [.regularExpression, .caseInsensitive])
        let patterns = [
            #"(?i)\s*[\[(]\s*(?:with|feat\.?|ft\.?|featuring)\s+([^\])]+)\s*[\])]\s*$"#,
            #"(?i)\s+(?:feat\.?|ft\.?|featuring)\s+(.+)$"#
        ]
        for pattern in patterns {
            guard let regex = try? NSRegularExpression(pattern: pattern),
                  let match = regex.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
                  let whole = Range(match.range, in: value),
                  let guest = Range(match.range(at: 1), in: value) else { continue }
            let base = String(value[..<whole.lowerBound]).trimmingCharacters(in: .whitespacesAndNewlines)
            let name = String(value[guest]).trimmingCharacters(in: .whitespacesAndNewlines)
            if !normalize(base).isEmpty, !catalogueCreditKey(name).isEmpty { return (base, name) }
        }
        // Preserve a trailing explicit version after an earlier bracketed
        // feature credit: "Title (feat. A & B) (REMIX)" == "Title (REMIX)".
        // The query path explicitly keeps the historical terminal-only rule.
        if allowEmbeddedGuest,
           let regex = try? NSRegularExpression(pattern: #"(?i)\s*(?:\(\s*(?:with|feat\.?|ft\.?|featuring)\s+([^()]+)\)|\[\s*(?:with|feat\.?|ft\.?|featuring)\s+([^\[\]]+)\])"#) {
            let matches = regex.matches(in: value, range: NSRange(value.startIndex..., in: value))
            if matches.count == 1, let match = matches.first,
               let whole = Range(match.range, in: value),
               let guest = Range(match.range(at: 1), in: value) ?? Range(match.range(at: 2), in: value) {
                let prefix = value[..<whole.lowerBound].trimmingCharacters(in: .whitespacesAndNewlines)
                let suffix = value[whole.upperBound...].trimmingCharacters(in: .whitespacesAndNewlines)
                let name = value[guest].trimmingCharacters(in: .whitespacesAndNewlines)
                // Only a separately delimited edition suffix; never erase it.
                if !normalize(prefix).isEmpty, !catalogueCreditKey(name).isEmpty,
                   suffix.range(of: #"^(?:\([^()]+\)|\[[^\[\]]+\])$"#, options: .regularExpression) != nil,
                   !versionMarkers(suffix).isEmpty {
                    return (prefix + " " + suffix, name)
                }
            }
        }
        // An unparsed credit must not disappear through recordingTitle().
        return (value.trimmingCharacters(in: .whitespacesAndNewlines), nil)
    }

    /// Extra query for the exact collaboration; the simplified title alone
    /// can surface the solo release. Preserve existing query order otherwise.
    static func catalogueCollaborationQuery(title: String, artists: [String]) -> String? {
        let parts = catalogueTitleParts(title, allowEmbeddedGuest: false)
        guard let first = artists.first, !first.isEmpty else { return nil }
        if let guest = parts.guest { return [first, parts.base, guest].joined(separator: " ") }
        // Catalogue detail often keeps the title bare and the guests atomic.
        // One bounded alternative, not a permutation of credits.
        let names = Array(artists.prefix(16)).filter { !catalogueCreditKey($0).isEmpty }
        guard names.count > 1, Set(names.map(catalogueCreditKey)).count == names.count else { return nil }
        let base = queryTitle(title)
        guard !base.isEmpty else { return nil }
        let query = ([first, base] + Array(names.dropFirst())).joined(separator: " ")
        return query.utf8.count <= 512 ? query : nil
    }

    /// Resolve joined provider credits ONLY when every fragment is an expected
    /// atomic performer. Never split the expected name "Earth, Wind & Fire".
    private static func catalogueObservedCredits(_ values: [String], expected: Set<String>) -> Set<String>? {
        var result = Set<String>()
        for value in values {
            let key = catalogueCreditKey(value)
            guard !key.isEmpty else { continue }
            if expected.contains(key) { result.insert(key); continue }
            // Keep delimiter positions so a known atomic band may span several
            // fragments. Accept only one complete segmentation; no substring
            // guessing, missing credits, or ambiguous split is permitted.
            guard value.utf16.count <= 512, expected.count <= 32,
                  let regex = try? NSRegularExpression(pattern: #"(?i)\s+(?:featuring|feat\.?|ft\.?|&|and|x)\s+|,"#) else { return nil }
            let ns = value as NSString
            let separators = regex.matches(in: value, range: NSRange(location: 0, length: ns.length))
            guard !separators.isEmpty, separators.count <= 32 else { return nil }
            let starts = [0] + separators.map { NSMaxRange($0.range) }
            let ends = separators.map { $0.range.location } + [ns.length]
            var memo: [Int: [[String]]] = [:]
            func segment(_ index: Int) -> [[String]] {
                if index == starts.count { return [[]] }
                if let cached = memo[index] { return cached }
                var paths: [[String]] = []
                for end in index..<ends.count {
                    let candidate = catalogueCreditKey(ns.substring(with: NSRange(location: starts[index], length: ends[end] - starts[index])))
                    guard expected.contains(candidate) else { continue }
                    for tail in segment(end + 1) {
                        paths.append([candidate] + tail)
                        if paths.count == 2 { memo[index] = paths; return paths }
                    }
                }
                memo[index] = paths
                return paths
            }
            let paths = segment(0)
            guard paths.count == 1, let path = paths.first, path.count > 1 else { return nil }
            result.formUnion(path)
        }
        return result
    }

    // Decode a bounded set of provider entities exactly once for matching.
    static func decodeProviderEntities(_ value: String) -> String {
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

    static func catalogueAudioRejection(
        wantedTitle: String, wantedArtists: [String], wantedAlbum: String?, wantedDuration: Int?,
        candidateTitle: String, candidateArtists: [String], candidateAlbum: String?, candidateDuration: Int?,
        candidateCreditsAreAtomic: Bool = false
    ) -> CatalogueMatchRejection? {
        let wanted = catalogueTitleParts(wantedTitle), candidate = catalogueTitleParts(candidateTitle)
        guard versionsCompatible(wanted.base, candidate.base) else { return .version }
        let base = normalize(wanted.base)
        guard !base.isEmpty, base == normalize(candidate.base) else { return .title }

        guard let first = wantedArtists.first, !catalogueCreditKey(first).isEmpty else { return .missingEvidence }
        let primary = catalogueCreditKey(first)
        var expected = Set(wantedArtists.map(catalogueCreditKey).filter { !$0.isEmpty })
        if let guest = wanted.guest {
            // If the catalogue already supplies separate guests, recognize the
            // joined title credit only against those known atomic names.
            if catalogueObservedCredits([guest], expected: expected) == nil {
                expected.insert(catalogueCreditKey(guest))
            }
        }
        let creditedRows: Set<String>?
        if candidateCreditsAreAtomic {
            let keys = candidateArtists.map(catalogueCreditKey)
            let individuallyCredited = Set(keys).intersection(expected)
            // Jio may repeat a joined summary after the individual credited
            // artists. Discard it ONLY if every component is already present
            // as a separate expected atomic row. A joined row alone never
            // proves separate atomic credits, and band names stay intact.
            let valid = zip(candidateArtists, keys).allSatisfy { value, key in
                guard !key.isEmpty else { return false }
                if expected.contains(key) { return true }
                guard let redundant = catalogueObservedCredits([value], expected: individuallyCredited),
                      redundant.count > 1 else { return false }
                return true
            }
            creditedRows = valid ? individuallyCredited : nil
        } else {
            creditedRows = catalogueObservedCredits(candidateArtists, expected: expected)
        }
        guard let credited = creditedRows, credited.contains(primary) else { return .performer }
        var observed = credited
        if let guest = candidate.guest {
            guard let titleCredits = catalogueObservedCredits([guest], expected: expected) else { return .performer }
            observed.formUnion(titleCredits)
        }
        guard observed == expected else { return .performer }

        let wRelease = normalize(wantedAlbum ?? ""), cRelease = normalize(candidateAlbum ?? "")
        let exactRelease = !wRelease.isEmpty && wRelease == cRelease
        let timingKnown = (wantedDuration ?? 0) > 0 && (candidateDuration ?? 0) > 0
        if let w = wantedDuration, w > 0, let c = candidateDuration, c > 0,
           abs(c - w) > max(8, w / 30) { return .duration }
        if !wRelease.isEmpty, !cRelease.isEmpty, !exactRelease {
            // A self-titled single may repeat the collaboration in the release
            // name on only one catalogue. Allow ONLY that exact base-title
            // alias, with the full collaboration and positive timing proof.
            let w = catalogueTitleParts(wantedAlbum ?? ""), c = catalogueTitleParts(candidateAlbum ?? "")
            guard expected.count > 1, timingKnown,
                  normalize(w.base) == base, normalize(c.base) == base,
                  w.guest != nil || c.guest != nil,
                  [w.guest, c.guest].compactMap({ $0 }).allSatisfy({
                      catalogueObservedCredits([$0], expected: expected) != nil
                  }) else { return .release }
        }
        return timingKnown || exactRelease ? nil : .missingEvidence
    }

    /// Matching code is corroboration, never a substitute for independent title,
    /// performer, version and timing evidence. Used only by canonical addon lookup.
    static func catalogueCorroboratedAudioRejection(
        wantedTitle: String, wantedArtists: [String], wantedAlbum: String?, wantedDuration: Int?,
        candidateTitle: String, candidateArtists: [String], candidateAlbum: String?, candidateDuration: Int?,
        confirmedSameCode: Bool, candidateCreditsAreAtomic: Bool = false
    ) -> CatalogueMatchRejection? {
        let baseline = catalogueAudioRejection(
            wantedTitle:wantedTitle,wantedArtists:wantedArtists,wantedAlbum:wantedAlbum,wantedDuration:wantedDuration,
            candidateTitle:candidateTitle,candidateArtists:candidateArtists,candidateAlbum:candidateAlbum,candidateDuration:candidateDuration,
            candidateCreditsAreAtomic:candidateCreditsAreAtomic)
        guard let baseline, confirmedSameCode,
              let w = wantedDuration, let c = candidateDuration,
              (1...86400).contains(w), (1...86400).contains(c), abs(w-c) <= 5 else { return baseline }

        // Release is not recording identity. For a positively corroborated
        // recording, recheck ALL title, credits, versions and timing with
        // release disagreement neutralized. No guessed code or artist aliases.
        func recheck(_ left:String,_ right:String) -> CatalogueMatchRejection? {
            catalogueAudioRejection(wantedTitle:left,wantedArtists:wantedArtists,wantedAlbum:wantedAlbum,wantedDuration:w,
                candidateTitle:right,candidateArtists:candidateArtists,candidateAlbum:wantedAlbum,candidateDuration:c,
                candidateCreditsAreAtomic:candidateCreditsAreAtomic)
        }
        if baseline == .release { return recheck(wantedTitle,candidateTitle) }

        func key(_ value:String) -> String {
            value.folding(options:[.caseInsensitive,.diacriticInsensitive],locale:Locale(identifier:"en_US_POSIX"))
                .replacingOccurrences(of:#"\s+"#,with:" ",options:.regularExpression)
                .trimmingCharacters(in:.whitespacesAndNewlines)
        }
        func conjunction(_ value:String) -> String? {
            guard value.range(of:#"[\[\]()]"#,options:.regularExpression) == nil,
                  versionMarkers(value).isEmpty else { return nil }
            let replaced = value.replacingOccurrences(of:#"\s+\+\s+"#,with:" and ",options:.regularExpression)
            return replaced == value ? nil : replaced
        }
        // Only a literal standalone + versus an otherwise identical "and".
        // C++, A+B and arbitrary punctuation substitutions remain distinct.
        if baseline == .title {
            if let left = conjunction(wantedTitle), key(left) == key(candidateTitle),
               versionMarkers(candidateTitle).isEmpty, recheck(left,candidateTitle) == nil { return nil }
            if let right = conjunction(candidateTitle), key(right) == key(wantedTitle),
               versionMarkers(wantedTitle).isEmpty, recheck(wantedTitle,right) == nil { return nil }
        }

        // A provider can render the same unqualified title with different
        // word spacing (e.g. a joined word). Score 100 after compacting is
        // useful only with exact recording code, full credits and tight time.
        if baseline == .title, abs(w-c) <= 2,
           wantedTitle.range(of:#"[\[\]()]"#,options:.regularExpression) == nil,
           candidateTitle.range(of:#"[\[\]()]"#,options:.regularExpression) == nil,
           versionMarkers(wantedTitle).isEmpty, versionMarkers(candidateTitle).isEmpty,
           catalogueTitleParts(wantedTitle).guest == nil, catalogueTitleParts(candidateTitle).guest == nil {
            let left = normalize(wantedTitle).replacingOccurrences(of:" ",with:"")
            let right = normalize(candidateTitle).replacingOccurrences(of:" ",with:"")
            if left.count >= 6, left == right, recheck(wantedTitle,wantedTitle) == nil { return nil }
        }

        // A soundtrack attribution can be placed after a feature clause.
        // Only an independently corroborated code allows removing this
        // narrow label; edits, named mixes and other version markers survive.
        func attributionBase(_ value: String) -> String? {
            let pattern = #"(?i)\s*[\[(]\s*from\s+[^\[\]()]{1,100}[\])]\s*$"#
            guard let range = value.range(of: pattern, options:.regularExpression),
                  versionMarkers(String(value[range])).isEmpty else { return nil }
            let base = String(value[..<range.lowerBound])
            return base.isEmpty ? nil : base
        }
        if baseline == .title || baseline == .performer {
            let left = attributionBase(wantedTitle), right = attributionBase(candidateTitle)
            if left != nil || right != nil, recheck(left ?? wantedTitle,right ?? candidateTitle) == nil { return nil }
        }

        // Only the generic explicit "(Original Mix)" label may be omitted,
        // not a named remix, extended/radio edit, live or other version.
        func originalBase(_ value:String) -> String? {
            let suffix = #"(?i)\s+\(original mix\)\s*$"#
            guard let range = value.range(of:suffix,options:.regularExpression) else { return nil }
            let base = String(value[..<range.lowerBound])
            guard !base.isEmpty, versionMarkers(base).isEmpty,
                  base.range(of:#"[\[\]()]"#,options:.regularExpression) == nil else { return nil }
            return base
        }
        if baseline == .version {
            if let left = originalBase(wantedTitle), key(left) == key(candidateTitle),
               versionMarkers(candidateTitle).isEmpty, recheck(left,candidateTitle) == nil { return nil }
            if let right = originalBase(candidateTitle), key(right) == key(wantedTitle),
               versionMarkers(wantedTitle).isEmpty, recheck(wantedTitle,right) == nil { return nil }
        }
        return baseline
    }

    // Canonical playback identity, shared by provider adapters. The provider
    // remains responsible for transport, media kind, explicit and quality gates.
    static func cataloguePlaybackISRC(_ raw: String?) -> String? {
        guard let raw else { return nil }
        let input = raw.trimmingCharacters(in:.whitespacesAndNewlines)
        guard input.utf8.allSatisfy({ $0 < 128 }) else { return nil }
        let upper = input.uppercased()
        guard upper.range(of:#"^(?:[A-Z]{2}[A-Z0-9]{3}[0-9]{7}|[A-Z]{2}-[A-Z0-9]{3}-[0-9]{2}-[0-9]{5})$"#,
                          options:.regularExpression) != nil else { return nil }
        return upper.replacingOccurrences(of:"-",with:"")
    }

    /// Exact code is stronger than absent code; conflicting code remains
    /// the weakest tier even when independent recording evidence admits it.
    static func cataloguePlaybackCodeRank(wanted: String?, candidate: String?) -> Int {
        guard let w = cataloguePlaybackISRC(wanted), let c = cataloguePlaybackISRC(candidate) else { return 0 }
        return w == c ? 1 : -1
    }

    static func cataloguePlaybackRejection(
        wantedTitle: String, wantedArtists: [String], wantedAlbum: String?, wantedDuration: Int?, wantedISRC: String?,
        candidateTitle: String, candidateArtists: [String], candidateAlbum: String?, candidateDuration: Int?, candidateISRC: String?,
        candidateCreditsAreAtomic: Bool = false, requiresTiming: Bool = false
    ) -> String? {
        let wCode = cataloguePlaybackISRC(wantedISRC), cCode = cataloguePlaybackISRC(candidateISRC)
        for duration in [wantedDuration,candidateDuration].compactMap({ $0 }) {
            if duration < 0 || duration > 86400 { return "duration" }
        }
        let timed = (wantedDuration ?? 0) > 0 && (candidateDuration ?? 0) > 0
        let sameCode = wCode != nil && wCode == cCode
        let witnessedAlias = CatalogueRecordingWitness.current?.permitsAlias(
            title:wantedTitle,artists:wantedArtists,duration:wantedDuration,requested:wCode,candidate:cCode,
            candidateDuration:candidateDuration) == true
        // An observed release is a hint, not a mandatory identity attribute.
        // With timing present, compare the recording, not its packaging.
        // Without timing preserve the existing exact-release evidence path
        // except for Jio, which has always required positive timing.
        let reason = catalogueCorroboratedAudioRejection(
            wantedTitle:wantedTitle,wantedArtists:wantedArtists,wantedAlbum:wantedAlbum,wantedDuration:wantedDuration,
            candidateTitle:candidateTitle,candidateArtists:candidateArtists,
            candidateAlbum:timed ? nil : candidateAlbum,candidateDuration:candidateDuration,
            confirmedSameCode:sameCode || witnessedAlias,candidateCreditsAreAtomic:candidateCreditsAreAtomic)
        if requiresTiming && !timed && reason == nil { return "missingEvidence" }
        if let reason {
            guard reason == .performer, sameCode || witnessedAlias,
                  catalogueCorroboratedCreditOmission(wantedTitle:wantedTitle,wantedArtists:wantedArtists,wantedAlbum:wantedAlbum,
                    wantedDuration:wantedDuration,candidateTitle:candidateTitle,candidateArtists:candidateArtists,
                    candidateAlbum:candidateAlbum,candidateDuration:candidateDuration,candidateCreditsAreAtomic:candidateCreditsAreAtomic) else { return reason.rawValue }
            return nil
        }
        // A different allocation series can occur across catalogues or
        // editions. It is not proof of equivalence: allow a fallback only
        // with literal normalized title, tight timing and the full strict
        // recording checks above. Different serials in the same series
        // remain ambiguous (known counterexamples in the holdout corpus).
        if let wCode, let cCode, wCode != cCode {
            if witnessedAlias { return nil }
            guard wCode.prefix(7) != cCode.prefix(7),
                  let w = wantedDuration, let c = candidateDuration,
                  (1...86400).contains(w), (1...86400).contains(c),
                  abs(w-c) <= 2,
                  !normalize(wantedTitle).isEmpty,
                  normalize(wantedTitle) == normalize(candidateTitle) else { return "isrc" }
        }
        return nil
    }

    /// Monochrome-inspired score for ordering metadata candidates, not a
    /// substitute for recording, version, explicit, media or URL checks.
    struct CataloguePlaybackScore: Sendable {
        let title: Int
        let artists: Int
        let album: Int
        var total: Int { title * 50 / 100 + artists * 40 / 100 + album * 10 / 100 }
    }

    private static func catalogueSimilarity(_ left: String, _ right: String) -> Int {
        let a = normalize(left), b = normalize(right)
        guard !a.isEmpty, !b.isEmpty else { return 0 }
        if a == b { return 100 }
        let compactA = a.replacingOccurrences(of:" ",with:"")
        let compactB = b.replacingOccurrences(of:" ",with:"")
        if compactA == compactB { return 100 }
        if compactA.contains(compactB) || compactB.contains(compactA) { return 85 }
        let x = Set(a.split(separator:" ")), y = Set(b.split(separator:" "))
        return x.intersection(y).count * 100 / max(x.count,y.count)
    }

    static func cataloguePlaybackScore(wantedTitle: String, wantedArtists: [String], wantedAlbum: String?,
        candidateTitle: String, candidateArtists: [String], candidateAlbum: String?) -> CataloguePlaybackScore {
        let wanted = catalogueTitleParts(wantedTitle), candidate = catalogueTitleParts(candidateTitle)
        var expected = Set(wantedArtists.map(catalogueCreditKey).filter { !$0.isEmpty })
        if let guest = wanted.guest, catalogueObservedCredits([guest],expected:expected) == nil {
            expected.insert(catalogueCreditKey(guest))
        }
        // Exact credit coverage, not best single-artist similarity: preserves
        // atomic bands and penalizes omissions instead of treating them as full.
        var observed = Set<String>()
        for row in candidateArtists + [candidate.guest].compactMap({$0}) {
            if let keys = catalogueObservedCredits([row],expected:expected) { observed.formUnion(keys) }
            else { observed.insert(catalogueCreditKey(row)) }
        }
        observed.remove("")
        let coverage = expected.isEmpty ? 0 : expected.intersection(observed).count * 100 / max(expected.count,observed.count)
        return .init(title:catalogueSimilarity(wanted.base,candidate.base),artists:coverage,
                     album:catalogueSimilarity(wantedAlbum ?? "",candidateAlbum ?? ""))
    }

    /// A missing credit may be a catalogue omission. Never allow an added
    /// performer, guessed guest/alias, version mismatch, or primary omission.
    /// Callers must first establish a positive recording identifier (exact
    /// raw ISRC, verified alias, or exact official carrier relationship).
    static func catalogueCorroboratedCreditOmission(wantedTitle: String, wantedArtists: [String], wantedAlbum: String?, wantedDuration: Int?,
        candidateTitle: String, candidateArtists: [String], candidateAlbum: String?, candidateDuration: Int?,
        candidateCreditsAreAtomic: Bool = false) -> Bool {
        let wanted = catalogueTitleParts(wantedTitle), candidate = catalogueTitleParts(candidateTitle)
        guard wanted.guest == nil, candidate.guest == nil,
              wanted.base.range(of:#"[\[\]()]"#,options:.regularExpression) == nil,
              candidate.base.range(of:#"[\[\]()]"#,options:.regularExpression) == nil,
              versionMarkers(wanted.base).isEmpty, versionMarkers(candidate.base).isEmpty,
              normalize(wanted.base) == normalize(candidate.base),
              !normalize(wanted.base).isEmpty,
              let w = wantedDuration, let c = candidateDuration,
              (1...86400).contains(w), (1...86400).contains(c), abs(w-c) <= 2,
              let primary = wantedArtists.first.map(catalogueCreditKey), !primary.isEmpty else { return false }
        let expected = Set(wantedArtists.map(catalogueCreditKey))
        let observedCredits: Set<String>?
        if candidateCreditsAreAtomic {
            let keys = Set(candidateArtists.map(catalogueCreditKey))
            observedCredits = !keys.contains("") && keys.isSubset(of:expected) ? keys : nil
        } else {
            observedCredits = catalogueObservedCredits(candidateArtists,expected:expected)
        }
        guard !expected.contains(""), expected.count > 1,
              let observed = observedCredits,
              observed.contains(primary), observed.isStrictSubset(of:expected) else { return false }
        let score = cataloguePlaybackScore(wantedTitle:wantedTitle,wantedArtists:wantedArtists,wantedAlbum:wantedAlbum,
            candidateTitle:candidateTitle,candidateArtists:candidateArtists,candidateAlbum:candidateAlbum)
        return score.title == 100 && score.total >= 55
    }

    /// Preserve exact-title and timing precedence, then recording code and
    /// the weighted similarity score within the same identity tier.
    static func cataloguePlaybackRank(
        wantedTitle: String, wantedAlbum: String?, wantedDuration: Int?, wantedISRC: String?,
        candidateTitle: String, candidateAlbum: String?, candidateDuration: Int?, candidateISRC: String?,
        wantedArtists: [String] = [], candidateArtists: [String] = []
    ) -> Int {
        let score = cataloguePlaybackScore(wantedTitle:wantedTitle,wantedArtists:wantedArtists,wantedAlbum:wantedAlbum,
            candidateTitle:candidateTitle,candidateArtists:candidateArtists,candidateAlbum:candidateAlbum)
        var timing = 0
        if let w = wantedDuration, let c = candidateDuration, (1...86400).contains(w), (1...86400).contains(c) {
            let difference = abs(w-c)
            if difference <= 2 { timing = 3 } else if difference <= 6 { timing = 2 } else if difference <= 20 { timing = 1 }
        }
        let exact = normalize(catalogueTitleParts(wantedTitle).base) == normalize(catalogueTitleParts(candidateTitle).base) && score.title == 100
        let code = cataloguePlaybackCodeRank(wanted:wantedISRC,candidate:candidateISRC)
        return (exact ? 100_000 : 0) + timing * 10_000 + (code + 1) * 1_000 + score.total
    }

    /// A carrier (a YouTube upload, say) may only stand in for a catalogue
    /// track when they share a performer. Every credited act counts on both
    /// sides ("Quevedo, Linton" vs "Quevedo - Topic"); the same title by
    /// someone else ("Ahora y Siempre" by Rolando Laserie) never does, and a
    /// candidate without credits fails closed.
    static func sharePerformer(_ wanted: [String], _ candidate: [String]) -> Bool {
        let wantedActs = performerActs(wanted)
        let candidateActs = performerActs(candidate)
        guard !wantedActs.isEmpty, !candidateActs.isEmpty else { return false }
        for lhs in wantedActs {
            for rhs in candidateActs where lhs == rhs || artistsMatch(lhs, rhs) {
                return true
            }
        }
        return false
    }

    /// Normalised acts of artist fields that may list several performers.
    static func performerActs(_ names: [String]) -> [String] {
        var acts: [String] = []
        for name in names {
            var parts = [name]
            for separator in [" featuring ", " feat. ", " feat ", " ft. ", " ft ", " & ", " x ", ","] {
                parts = parts.flatMap { $0.components(separatedBy: separator) }
            }
            for part in parts {
                let act = normalizeArtist(part)
                if !act.isEmpty, !acts.contains(act) {
                    acts.append(act)
                }
            }
        }
        return acts
    }

    /// Catalogue text searches can return no hits when a video's comma-separated
    /// list of performers is sent verbatim. Validate credits after retrieval.
    static func catalogueArtist(_ artist: String) -> String {
        queryArtist(artist.components(separatedBy: ",").first ?? artist)
    }
}


/// A unique recording-level witness, never a work/title alias. The caller
/// must supply raw codes and relations from the same complete provider row.
struct CatalogueRecordingWitness: Sendable {
    @TaskLocal static var current: CatalogueRecordingWitness?
    let recordingID: UUID
    let requestedCode: String
    let aliases: Set<String>
    let youtubeID: String?
    let duration: Int
    private let selectedTitle: String
    private let selectedArtists: [String]

    init?(recordingID: UUID, selectedTitle: String, selectedArtists: [String], selectedDuration: Int,
          selectedISRC: String, recordingTitle: String, recordingArtists: [String], recordingDurationMS: Int,
          rawISRCs: [String], youtubeIDs: Set<String>, exactDeezerRelation: Bool) {
        guard let code = TextMatch.cataloguePlaybackISRC(selectedISRC),
              (1...86400).contains(selectedDuration), recordingDurationMS > 0,
              abs(Double(recordingDurationMS) - Double(selectedDuration)*1000) <= 3000,
              (1...16).contains(selectedArtists.count), selectedArtists.count == recordingArtists.count,
              let primary = selectedArtists.first, let observedPrimary = recordingArtists.first,
              TextMatch.normalize(primary) == TextMatch.normalize(observedPrimary),
              Set(selectedArtists.map(TextMatch.normalize)) == Set(recordingArtists.map(TextMatch.normalize)),
              Set(recordingArtists.map(TextMatch.normalize)).count == recordingArtists.count,
              !recordingArtists.contains(where: { TextMatch.normalize($0).isEmpty }),
              TextMatch.catalogueAudioRejection(wantedTitle:selectedTitle,wantedArtists:selectedArtists,
                  wantedAlbum:nil,wantedDuration:selectedDuration,candidateTitle:recordingTitle,
                  candidateArtists:recordingArtists,candidateAlbum:nil,candidateDuration:Int((Double(recordingDurationMS)/1000).rounded())) == nil,
              (1...32).contains(rawISRCs.count) else { return nil }
        let codes = Set(rawISRCs.compactMap(TextMatch.cataloguePlaybackISRC))
        guard rawISRCs.allSatisfy({ TextMatch.cataloguePlaybackISRC($0) != nil }), codes.contains(code) else { return nil }
        self.recordingID = recordingID
        requestedCode = code
        aliases = codes
        duration = selectedDuration
        self.selectedTitle = TextMatch.normalize(selectedTitle)
        self.selectedArtists = selectedArtists.map(TextMatch.normalize)
        youtubeID = exactDeezerRelation && youtubeIDs.count == 1 ? youtubeIDs.first : nil
    }

    func matchesSelection(title: String, artists: [String], duration: Int?, code: String?) -> Bool {
        code == requestedCode && duration == self.duration &&
            TextMatch.normalize(title) == selectedTitle && artists.map(TextMatch.normalize) == selectedArtists
    }

    func permitsAlias(title: String, artists: [String], duration: Int?, requested: String?, candidate: String?,
                      candidateDuration: Int?) -> Bool {
        guard requested == requestedCode, let candidate, candidate != requestedCode,
              aliases.contains(candidate), duration == self.duration,
              let candidateDuration, (1...86400).contains(candidateDuration),
              abs(candidateDuration - self.duration) <= 2,
              TextMatch.normalize(title) == selectedTitle,
              artists.map(TextMatch.normalize) == selectedArtists else { return false }
        return true
    }

    /// Strict link shape; never fetch arbitrary MusicBrainz URLs.
    static func youtubeMusicID(_ raw: String) -> String? {
        guard let parts = URLComponents(string:raw), parts.scheme == "https",
              parts.host?.lowercased() == "music.youtube.com",
              parts.user == nil, parts.password == nil, parts.port == nil,
              parts.path == "/watch",
              let items = parts.queryItems, items.count == 1, items[0].name == "v",
              let id = items[0].value,
              id.range(of:#"^[A-Za-z0-9_-]{11}$"#,options:.regularExpression) != nil else { return nil }
        return id
    }
}
