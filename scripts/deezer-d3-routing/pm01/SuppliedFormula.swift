// Verbatim Swift section of Mosa's supplied design, retained as an experimental comparator.
// No production integration; do not silently repair comparator behavior.
import Foundation

public enum RecordingTag: String, Hashable, CaseIterable, Sendable {
    case live, acoustic, instrumental, karaoke, demo
    case remix, edit, radioEdit, extended, dub, clubMix
    case slow, spedUp, nightcore, chopped
    case originalMix, mixed
}

public struct CanonicalTrack: Sendable, Hashable {
    public let rawTitle: String
    public let coreTitle: String
    public let primaryArtists: [String]
    public let featuredArtists: [String]
    public let coreAlbum: String?
    public let versionTags: Set<RecordingTag>
    public let remixers: [String]
    public let durationSeconds: Double?
    public let isrc: String?

    public var allArtists: Set<String> {
        Set(primaryArtists + featuredArtists)
    }

    public var canonicalCacheKey: String {
        let artistKey = primaryArtists.sorted().joined(separator: ",")
        let durKey = durationSeconds.map { String(Int($0.rounded())) } ?? "na"
        return "\(artistKey)|\(coreTitle)|\(durKey)"
    }
}

public struct CanonicalMetadataParser {
    private static let editorialNoise: [String] = [
        "deluxe edition", "deluxe", "super deluxe", "expanded edition",
        "remastered", "remaster", "anniversary edition", "explicit",
        "clean", "album version", "single version", "bonus track"
    ]

    private static let featRegex = try! NSRegularExpression(
        pattern: #"(?i)\b(?:feat\.?|ft\.?|featuring|with)\b\s*(.+)$"#
    )

    public static func parse(
        title: String,
        artists: [String],
        album: String? = nil,
        durationSeconds: Double? = nil,
        isrc: String? = nil
    ) -> CanonicalTrack {
        var workingTitle = title
        var extractedFeats: [String] = []
        var tags: Set<RecordingTag> = []
        var remixers: [String] = []

        // 1. Extraer bloques entre paréntesis (...) o corchetes [...]
        let bracketPattern = try! NSRegularExpression(pattern: #"[\(\[]([^\)\]]+)[\)\]]"#)
        let nsTitle = workingTitle as NSString
        let matches = bracketPattern.matches(in: workingTitle, range: NSRange(location: 0, length: nsTitle.length))

        for match in matches.reversed() {
            let inner = nsTitle.substring(with: match.range(at: 1)).trimmingCharacters(in: .whitespacesAndNewlines)
            var didMatch = false
            classifyBracketContent(inner, tags: &tags, feats: &extractedFeats, remixers: &remixers, didMatch: &didMatch)
            workingTitle = (workingTitle as NSString).replacingCharacters(in: match.range, with: "")
        }

        // 2. Extraer sufijos tras guion " - Radio Edit", " - Live", etc.
        if let dashRange = workingTitle.range(of: #"\s+-\s+(.+)$"#, options: .regularExpression) {
            let suffix = String(workingTitle[dashRange]).replacingOccurrences(of: #"^\s+-\s+"#, with: "", options: .regularExpression)
            var matchedTag = false
            classifyBracketContent(suffix, tags: &tags, feats: &extractedFeats, remixers: &remixers, didMatch: &matchedTag)
            if matchedTag {
                workingTitle.removeSubrange(dashRange)
            }
        }

        // 3. Extraer "feat. / with" sueltos en el título
        let nsWorking = workingTitle as NSString
        if let featMatch = featRegex.firstMatch(in: workingTitle, range: NSRange(location: 0, length: nsWorking.length)) {
            let featPart = nsWorking.substring(with: featMatch.range(at: 1))
            extractedFeats.append(contentsOf: splitArtists(featPart))
            workingTitle = nsWorking.replacingCharacters(in: featMatch.range, with: "")
        }

        // 4. Normalizar artistas principales y colaboradores sin duplicados
        let splitPrimary = artists.flatMap { splitArtists($0) }.map(normalizeString).filter { !$0.isEmpty }
        let uniquePrimary = deduplicatePreservingOrder(splitPrimary)
        let normFeats = extractedFeats.map(normalizeString).filter { !$0.isEmpty && !uniquePrimary.contains($0) }
        let uniqueFeats = deduplicatePreservingOrder(normFeats)

        return CanonicalTrack(
            rawTitle: title,
            coreTitle: normalizeString(workingTitle),
            primaryArtists: uniquePrimary,
            featuredArtists: uniqueFeats,
            coreAlbum: album.map(cleanAlbum),
            versionTags: tags,
            remixers: deduplicatePreservingOrder(remixers.map(normalizeString)),
            durationSeconds: durationSeconds,
            isrc: normalizeISRC(isrc)
        )
    }

    private static func classifyBracketContent(
        _ raw: String,
        tags: inout Set<RecordingTag>,
        feats: inout [String],
        remixers: inout [String],
        didMatch: inout Bool
    ) {
        let lower = normalizeString(raw)

        if let range = lower.range(of: #"^(?:feat|ft|featuring|with)\s+"#, options: .regularExpression) {
            let names = String(lower[range.upperBound...])
            feats.append(contentsOf: splitArtists(names))
            didMatch = true
            return
        }

        if lower.hasSuffix(" remix") || lower.hasSuffix(" rework") || lower.hasSuffix(" bootleg") {
            tags.insert(.remix)
            let remixer = lower.replacingOccurrences(of: #"\s+(?:remix|rework|bootleg)$"#, with: "", options: .regularExpression)
            if !remixer.isEmpty && remixer != "club" && remixer != "extended" {
                remixers.append(remixer)
            }
            didMatch = true
            return
        }

        let tagMap: [(String, RecordingTag)] = [
            ("original mix", .originalMix), ("mixed", .mixed),
            ("radio edit", .radioEdit), ("radio cut", .radioEdit),
            ("extended mix", .extended), ("extended", .extended),
            ("instrumental", .instrumental), ("karaoke", .karaoke),
            ("acoustic", .acoustic), ("unplugged", .acoustic),
            ("live", .live), ("en vivo", .live),
            ("demo", .demo), ("dub mix", .dub), ("dub", .dub),
            ("slowed", .slow), ("sped up", .spedUp), ("nightcore", .nightcore)
        ]

        for (needle, tag) in tagMap where lower.contains(needle) {
            tags.insert(tag)
            didMatch = true
        }

        if editorialNoise.contains(where: { lower.contains($0) }) {
            didMatch = true
        }
    }

    public static func splitArtists(_ raw: String) -> [String] {
        let protected = raw
            .replacingOccurrences(of: "AC/DC", with: "AC_DC_TOKEN", options: .caseInsensitive)
            .replacingOccurrences(of: "P!nk", with: "PINK_TOKEN", options: .caseInsensitive)
            .replacingOccurrences(of: "Tyler, The Creator", with: "TYLER_CREATOR_TOKEN", options: .caseInsensitive)

        let parts = protected.components(separatedBy: CharacterSet(charactersIn: ",;&"))
            .flatMap { $0.components(separatedBy: " feat. ") }
            .flatMap { $0.components(separatedBy: " ft. ") }
            .flatMap { $0.components(separatedBy: " with ") }
            .flatMap { $0.components(separatedBy: " vs. ") }
            .flatMap { $0.components(separatedBy: " x ") }

        return parts.map {
            $0.replacingOccurrences(of: "AC_DC_TOKEN", with: "AC/DC")
              .replacingOccurrences(of: "PINK_TOKEN", with: "P!nk")
              .replacingOccurrences(of: "TYLER_CREATOR_TOKEN", with: "Tyler, The Creator")
              .trimmingCharacters(in: .whitespacesAndNewlines)
        }.filter { !$0.isEmpty }
    }

    public static func cleanAlbum(_ album: String) -> String {
        var cleaned = normalizeString(album)
        for noise in editorialNoise {
            cleaned = cleaned.replacingOccurrences(of: noise, with: "")
        }
        return cleaned.components(separatedBy: .whitespacesAndNewlines).filter { !$0.isEmpty }.joined(separator: " ")
    }

    public static func normalizeString(_ input: String) -> String {
        let folded = input.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: .current)
        let allowed = CharacterSet.alphanumerics.union(.whitespaces)
        let stripped = folded.unicodeScalars.map { allowed.contains($0) ? Character($0) : " " }
        return String(stripped)
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    public static func normalizeISRC(_ isrc: String?) -> String? {
        guard let raw = isrc else { return nil }
        let clean = raw.uppercased().filter { $0.isLetter || $0.isNumber }
        return clean.count == 12 ? clean : nil
    }

    private static func deduplicatePreservingOrder(_ items: [String]) -> [String] {
        var seen = Set<String>()
        return items.filter { seen.insert($0).inserted }
    }
}

public enum VetoReason: String, Sendable {
    case recordingModeMismatch
    case remixConflict
    case durationOutOfBounds
    case primaryArtistMissing
}

public struct MatchEvaluation: Sendable {
    public let score: Double
    public let veto: VetoReason?
    public let isrcMatched: Bool
    public let durationDelta: Double?
    public var isAccepted: Bool { veto == nil && score >= 0.82 }
}

public struct BlindadoMatcher {
    private static let strictModeTags: Set<RecordingTag> = [
        .live, .acoustic, .instrumental, .karaoke, .demo, .slow, .spedUp, .nightcore
    ]

    public static func evaluate(source: CanonicalTrack, candidate: CanonicalTrack) -> MatchEvaluation {
        let isrcMatch = (source.isrc != nil && source.isrc == candidate.isrc)
        let deltaT: Double? = {
            guard let d1 = source.durationSeconds, let d2 = candidate.durationSeconds, d1 > 0, d2 > 0 else { return nil }
            return abs(d1 - d2)
        }()

        // FASE 1: VETOS DUROS
        let srcModes = source.versionTags.intersection(strictModeTags)
        let candModes = candidate.versionTags.intersection(strictModeTags)
        if srcModes != candModes {
            return MatchEvaluation(score: 0, veto: .recordingModeMismatch, isrcMatched: isrcMatch, durationDelta: deltaT)
        }

        let srcIsRemix = source.versionTags.contains(.remix)
        let candIsRemix = candidate.versionTags.contains(.remix)
        if srcIsRemix != candIsRemix {
            return MatchEvaluation(score: 0, veto: .remixConflict, isrcMatched: isrcMatch, durationDelta: deltaT)
        }
        if srcIsRemix && candIsRemix && !source.remixers.isEmpty && !candidate.remixers.isEmpty {
            let overlap = Set(source.remixers).intersection(Set(candidate.remixers))
            if overlap.isEmpty {
                return MatchEvaluation(score: 0, veto: .remixConflict, isrcMatched: isrcMatch, durationDelta: deltaT)
            }
        }

        let maxAllowedDelta: Double = isrcMatch
            ? 18.0
            : (source.versionTags.contains(.mixed) || candidate.versionTags.contains(.mixed) ? 20.0 : 12.0)

        if let dt = deltaT, dt > maxAllowedDelta {
            return MatchEvaluation(score: 0, veto: .durationOutOfBounds, isrcMatched: isrcMatch, durationDelta: dt)
        }

        // FASE 2: PUNTUACIÓN PONDERADA
        let titleScore = combinedStringSimilarity(source.coreTitle, candidate.coreTitle)
        let artistScore = evaluateArtists(source: source, candidate: candidate)

        if artistScore < 0.35 && !isrcMatch {
            return MatchEvaluation(score: 0, veto: .primaryArtistMissing, isrcMatched: false, durationDelta: deltaT)
        }

        let durationScore: Double = {
            guard let dt = deltaT else { return 0.75 }
            if dt <= 2.5 { return 1.0 }
            return max(0.0, 1.0 - ((dt - 2.5) / (maxAllowedDelta - 2.5)))
        }()

        let versionScore: Double = {
            let cleanSrc = source.versionTags.subtracting([.originalMix, .mixed])
            let cleanCand = candidate.versionTags.subtracting([.originalMix, .mixed])
            if cleanSrc == cleanCand { return 1.0 }
            if cleanSrc.isSubset(of: cleanCand) || cleanCand.isSubset(of: cleanSrc) { return 0.70 }
            return 0.30
        }()

        let albumScore: Double = {
            guard let a1 = source.coreAlbum, let a2 = candidate.coreAlbum, !a1.isEmpty, !a2.isEmpty else {
                return 0.80
            }
            return combinedStringSimilarity(a1, a2)
        }()

        var total = (0.35 * titleScore)
                  + (0.35 * artistScore)
                  + (0.15 * durationScore)
                  + (0.10 * versionScore)
                  + (0.05 * albumScore)

        if isrcMatch && titleScore >= 0.70 {
            total = min(1.0, total + 0.12)
        }

        return MatchEvaluation(score: total, veto: nil, isrcMatched: isrcMatch, durationDelta: deltaT)
    }

    public static func selectBest<T>(
        for source: CanonicalTrack,
        from candidates: [(item: T, track: CanonicalTrack)]
    ) -> (best: (item: T, evaluation: MatchEvaluation)?, runnerUp: MatchEvaluation?) {
        let evaluated = candidates.map { ($0.item, evaluate(source: source, candidate: $0.track)) }
        let valid = evaluated.filter { $0.1.isAccepted }.sorted { lhs, rhs in
            if abs(lhs.1.score - rhs.1.score) < 0.04 {
                if lhs.1.isrcMatched != rhs.1.isrcMatched { return lhs.1.isrcMatched }
                let d1 = lhs.1.durationDelta ?? .greatestFiniteMagnitude
                let d2 = rhs.1.durationDelta ?? .greatestFiniteMagnitude
                if abs(d1 - d2) > 0.5 { return d1 < d2 }
            }
            return lhs.1.score > rhs.1.score
        }

        if let winner = valid.first {
            let second = valid.dropFirst().first?.1
            return (winner, second)
        }

        let bestRejected = evaluated.max { $0.1.score < $1.1.score }?.1
        return (nil, bestRejected)
    }

    private static func evaluateArtists(source: CanonicalTrack, candidate: CanonicalTrack) -> Double {
        let srcPrim = Set(source.primaryArtists)
        let candPrim = Set(candidate.primaryArtists)
        let srcAll = source.allArtists
        let candAll = candidate.allArtists

        guard !srcAll.isEmpty, !candAll.isEmpty else { return 0.0 }

        let primIntersection = srcPrim.intersection(candPrim)
        let primRatio = Double(primIntersection.count) / Double(max(1, min(srcPrim.count, candPrim.count)))

        let allIntersection = srcAll.intersection(candAll)
        let allJaccard = Double(allIntersection.count) / Double(srcAll.union(candAll).count)

        var bestFuzzy = 0.0
        for a in srcPrim {
            for b in candPrim {
                bestFuzzy = max(bestFuzzy, combinedStringSimilarity(a, b))
            }
        }

        let coreArtistScore = max(primRatio, bestFuzzy * 0.95)
        return (0.75 * coreArtistScore) + (0.25 * allJaccard)
    }

    public static func combinedStringSimilarity(_ a: String, _ b: String) -> Double {
        if a == b { return 1.0 }
        if a.isEmpty || b.isEmpty { return 0.0 }

        let tokensA = Set(a.split(separator: " ").map(String.init))
        let tokensB = Set(b.split(separator: " ").map(String.init))
        let tokenJaccard = Double(tokensA.intersection(tokensB).count) / Double(tokensA.union(tokensB).count)

        let editSim = normalizedLevenshtein(a, b)
        return (0.55 * tokenJaccard) + (0.45 * editSim)
    }

    private static func normalizedLevenshtein(_ s1: String, _ s2: String) -> Double {
        let a = Array(s1), b = Array(s2)
        let m = a.count, n = b.count
        if m == 0 || n == 0 { return 0.0 }

        var prev = Array(0...n)
        var curr = Array(repeating: 0, count: n + 1)

        for i in 1...m {
            curr[0] = i
            for j in 1...n {
                let cost = a[i - 1] == b[j - 1] ? 0 : 1
                curr[j] = min(prev[j] + 1, curr[j - 1] + 1, prev[j - 1] + cost)
            }
            prev = curr
        }
        return 1.0 - (Double(prev[n]) / Double(max(m, n)))
    }
}
