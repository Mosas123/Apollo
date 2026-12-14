import Foundation

/// Metadata-only evidence. A same-provider lookup is corroboration of an ID,
/// not independent confirmation of the audio or authorization to play it.
struct CatalogueCorroboratedAddon: Sendable {
    let track: AddonTrack
    let evidence: CatalogueAcceptedCarrier
    let lookupCorroborated: Bool
}
enum CatalogueAddonCorroborationError: Error, Equatable {
    case staleContext, disabled, invalidQuery, tooManyCandidates
}

enum CatalogueAddonCorroboration {
    static let limit = 50

    /// At most one metadata search and one optional ID lookup, for one
    /// installation. Injected functions must enforce their own transport
    /// authorization, timeout, byte limits and cancellation.
    @MainActor
    static func collect(
        request: CatalogueRecordingRequest,
        installationKey: String,
        supportsLookup: Bool,
        expected: CatalogueAddonResolutionContext,
        current: @MainActor () -> CatalogueAddonResolutionContext,
        search: @MainActor (String, Int) async throws -> [AddonTrack],
        lookup: @MainActor (String) async throws -> String?
    ) async throws -> [CatalogueCorroboratedAddon] {
        try Task.checkCancellation()
        guard expected == current(), request.catalogueID == expected.catalogueID else {
            throw CatalogueAddonCorroborationError.staleContext
        }
        guard expected.mode != .off, expected.enabledKeys.contains(installationKey),
              !installationKey.isEmpty else { throw CatalogueAddonCorroborationError.disabled }
        let title = TextMatch.queryTitle(request.title)
        let artist = request.performers.first?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        let query = [artist, title].joined(separator: " ")
        guard !title.isEmpty, !artist.isEmpty, query.utf8.count <= 512,
              !query.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) else {
            throw CatalogueAddonCorroborationError.invalidQuery
        }

        let rows = try await search(query, limit)
        try Task.checkCancellation()
        guard expected == current() else { throw CatalogueAddonCorroborationError.staleContext }
        guard rows.count <= limit else { throw CatalogueAddonCorroborationError.tooManyCandidates }

        // Quarantine conflicting rows BEFORE metadata filtering. Do not let
        // a good-looking row conceal another contradictory row for that ID.
        var unique: [String: AddonTrack] = [:]
        var order: [String] = []
        var conflicts: Set<String> = []
        for row in rows where row.installationKey == installationKey {
            guard !row.id.isEmpty, ["track", "music", "song"].contains(row.type.lowercased()) else { continue }
            let key = row.id
            if let previous = unique[key] {
                if previous != row { conflicts.insert(key) }
            } else {
                unique[key] = row
                order.append(key)
            }
        }
        let candidates: [CatalogueCorroboratedAddon] = order.compactMap { id in
            guard !conflicts.contains(id), let row = unique[id],
                  let evidence = CatalogueAddonShortlist.metadataEvidence(for: request, track: row)
            else { return nil }
            return .init(track: row, evidence: evidence, lookupCorroborated: false)
        }
        guard supportsLookup,
              EclipseRecordingIdentity.shouldLookupRecordingID(wanted: request.isrc,
                  candidateCodes: candidates.map { $0.track.isrc }),
              let code = EclipseRecordingIdentity.normalizedISRC(request.isrc) else { return candidates }

        let id = try await lookup(code)
        try Task.checkCancellation()
        guard expected == current() else { throw CatalogueAddonCorroborationError.staleContext }
        return candidates.map { candidate in
            .init(track: candidate.track, evidence: candidate.evidence,
                  lookupCorroborated: EclipseRecordingIdentity.corroboratesLookupID(
                    id, candidateID: candidate.track.id, verified: true))
        }
    }
}
