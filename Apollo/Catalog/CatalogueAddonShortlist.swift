import Foundation

/// D3.3A: an already-returned addon offer, bound to its configuration snapshot.
/// This is not an authorized transport or proof that the audio is the recording.
struct CatalogueAddonOffer: Sendable {
    let track: AddonTrack
    let stream: AddonStream
    let configurationRevision: UInt64
}

struct CatalogueProvisionalAddon: Sendable {
    let offer: CatalogueAddonOffer
    let evidence: CatalogueAcceptedCarrier
    let qualityRank: Int
}

enum CatalogueAddonShortlist {
    /// Metadata-only admission before a potentially expensive stream request.
    static func metadataEvidence(for request: CatalogueRecordingRequest, track t: AddonTrack) -> CatalogueAcceptedCarrier? {
        guard !t.installationKey.isEmpty, !t.type.isEmpty, !t.id.isEmpty else { return nil }
        let playbackID = AddonPlaybackID.encode(key: t.installationKey, type: t.type, id: t.id)
        guard let ref = AddonPlaybackID.decode(playbackID),
              ref.k == t.installationKey, ref.t == t.type, ref.i == t.id else { return nil }
        let candidate = CatalogueCarrierCandidate(
            playbackID: playbackID, title: t.title,
            performers: t.artist.map { [$0] } ?? [], album: t.album,
            durationSeconds: t.durationSeconds, isrc: t.isrc,
            explicit: nil, kind: .declaredAudio
        )
        guard case .success(let evidence) = CatalogueCarrierMatching.evaluate(request, candidate) else { return nil }
        return evidence
    }

    /// No winner, no URL fetching, no cache writes. Keep competing offers
    /// for subsequent corroboration. In particular, quality cannot establish
    /// recording identity or resolve metadata-indistinguishable recordings.
    static func eligible(
        for request: CatalogueRecordingRequest,
        offers: [CatalogueAddonOffer],
        enabledKeys: Set<String>,
        configurationRevision: UInt64,
        policy: AddonStreamQualityPolicy,
        now: Date
    ) -> [CatalogueProvisionalAddon] {
        guard policy.mode != .off else { return [] }
        return offers.compactMap { offer in
            let t = offer.track
            guard offer.configurationRevision == configurationRevision,
                  enabledKeys.contains(t.installationKey),
                  !t.installationKey.isEmpty, !t.type.isEmpty, !t.id.isEmpty,
                  !offer.stream.isEncrypted, offer.stream.isFresh(at: now),
                  case .url = offer.stream.kind else { return nil }
            guard let evidence = metadataEvidence(for: request, track: t),
                  policy.accepts(offer.stream) else { return nil }
            return CatalogueProvisionalAddon(offer: offer, evidence: evidence,
                                             qualityRank: policy.rank(offer.stream))
        }
    }
}
