# D5.2 access readiness — December 14, 2026

## Verified evidence

- #47 (49301023861): 328 offline groups, S5 and second complete iOS build passed. No IPA.
- D0 (49239835352): first public search request returned HTTP 403; the other five public operations were not attempted. The reason is unknown. The user's Safari observation of a JSON track response does not establish production permission or native access.
- Deezer Community Manager, November 30, 2026: new application registrations for API access remain closed: https://en.deezercommunity.com/features-feedback-44/request-for-permission-to-use-the-deezer-api-for-a-commercial-web-application-83619?postid=269448
- Deezer staff describes restrictions and case-specific review of disabled app IDs: https://en.deezercommunity.com/your-account-favorites-and-playlists-70/oauth-exception-81676?sort=mostRecentFirst
- Developer contact/registration: https://developers.deezer.com/myapps ; terms: https://developers.deezer.com/termsofuse (the terms themselves have not been independently verified in this review). The October 2026 community response directs third-party developers to Deezer for Developers: https://en.deezercommunity.com/features-feedback-44/api-access-83418

## Gate before live validation

Obtain provider confirmation for Apollo's intended metadata use, distribution, caching, attribution and any applicable commercial terms; confirm authentication mechanism and permitted endpoint scope. A working public response is not a substitute for permission. Do not reuse browser credentials, evade restrictions, or route denied requests via another network identity. No secrets in commits or logs.

The new native transport is deliberately inaccessible through the live factory. Offline fixtures validate shape and admission only. Provider approval and native endpoint validation are separate; any real validation must be explicitly authorized and narrowly scoped. HTTP 401/403 remains a stop condition. Deezer metadata does not grant rights to stream/download full audio; audio sources must independently authorize the use, and recording matching alone does not prove actual audio identity.

## Independent work while blocked

Finish real GRDB transaction and restoration integration, typed screen composition without activation, complete pagination and secondary navigation coverage; preserve existing library and nonmusic functionality. Avoid accumulating mock-only labs as a substitute for a working app. Consider a documented, authorized catalogue alternative only with the user's agreement; no silent fallback or migration to another provider. Keep the existing Spotify path unchanged until approved replacement and real QA are established.

## User-confirmed scope clarification

Deezer metadata only; Apollo will not request or depend on Deezer audio, including preview playback. Independent audio providers are ApolloTube, JioSaavn and compatible user-installed addons, subject to applicable source permissions. No new priority or quality override was requested. Metadata authorization and independent carrier integration/QA are separate workstreams; absence of Deezer audio access is not a blocker. ApoloEngine remains the intended playback engine. Existing S5 and engine boundaries unchanged.


### Public metadata API strategy — clarification 2026-12-14

User prefers the existing public, unauthenticated metadata endpoints while available, with an official app registration/authentication integration later if Deezer reopens registration. Do not make OAuth or a Deezer audio subscription a technical prerequisite for public read-only metadata. Public availability is distinct from permission: Deezer's published developer terms (https://cdn-content.dzcdn.net/pdf/CGU-developers.pdf, section I.1) describe development access and prior approval before online deployment; the current registration closure was confirmed by staff on November 30, 2026. The older terms PDF is not evidence of a current production exemption. Confirm applicable terms and approved scope before deployment. The reported Safari success is a limited observation, not proof of all endpoints or of permission. D0 HTTP403 remains unresolved. Do not bypass denial; halt a denied operation and report unavailability. Keep the transport replaceable, public route contracts separate from future authentication, and continue offline integration without waiting for registration to reopen. No live gate change or new network calls in this documentation-only update. Audio remains separate via ApolloTube, JioSaavn and compatible user-installed addons, subject to applicable source permissions.

## D5.3C consolidated runtime result and replacement gate (2026-12-15)

Baseline: 71491399c96d0b8aa3a2446020910d5e9cc09660; [run #93](https://github.com/Mosas123/Apollo/actions/runs/49473081308) SUCCESS. Parser job 152298871860 and real GRDB job 152298873934 green; simulator job 152300486985 log confirms compile/link, iPhone Air iOS 26.5, both fresh exact smoke markers including synthetic_sources=3, and no IPA. This is real app/engine execution with synthetic source responses, not live provider evidence.

Rechecked source at baseline (no code changes):
| Boundary | Current evidence | Remaining gate |
| --- | --- | --- |
| Catalogue policy / native transport | DeezerCataloguePolicy.swift:33 returns false for all live capabilities; DeezerNativeTransport.swift:100 requires all capabilities to be allowed. | Confirm actual authorized endpoint scope; avoid enabling all capabilities on evidence for just one route. Verify ordinary native access and stop on denial. |
| Provider composition | DeezerCarrierHandoff.swift:825 accepts injected discovery, resolution and acquisition; actual addon resolve remains behind catalogue gate at :865. | Independent authorized source contracts and typed adapters; no live acquisition currently wired. A provider ID is not permission or proof of recording identity. |
| Queue dispatch | PlaybackManager.swift:2066–2086 selects canonical row before legacy/cache/local paths; only simulator smoke handles it; other canonical requests throw unavailableTrack. | Approved production composition, canonical local download playback and cancellation/ownership review. Do not route a canonical ID into a legacy resolver. |
| Media transport | DeezerCarrierHandoff.swift:1283–1356 supports bounded full HTTPS objects (32 MiB, FLAC, M4A, AAC, CAF); exact authorized host, no redirect, HTTP 200 only. | Authorized streaming interface or separately supported larger/range-based formats. Do not mistake finite-file admission for progressive streaming, WebM/Ogg, HLS, Atmos or Hi-Res coverage. |
| Video | PlaybackManager.swift:3119–3139 has separate video resolution. | Determine supported video behavior before MPV removal; no silent feature loss. |

Next implementation order: establish authorized metadata and source scope; compose actual eligible adapters and queue path; verify real content, quality settings (CD/HiFi independently of Hi-Res), larger files, startup, seek, local downloads and gapless. Existing fixtures and prior engine evidence remain regression baselines. D5.4 removal starts only once replacement is demonstrated. No new mock-only sub-roadmap, no IPA or full build for this documentation-only readiness update. Keep existing provider paths and data unchanged.

## D5 metadata activation — private development versus shipping (2026-12-15)
- #101 / 49488430961 attempt 2 SUCCESS; first D5.4 Home isolation change validated by existing CI. User requests completing metadata activation without rebuilding existing integration.
- Current Deezer community manager statement (November 30, 2026, https://en.deezercommunity.com/features-feedback-44/request-for-permission-to-use-the-deezer-api-for-a-commercial-web-application-83619?postid=269448) still says new API app registrations are closed. Public JSON availability does not establish permission to distribute Apollo. Keep shipping approvedEndpoints empty and audio gates unchanged. Do not use a debug flag to distribute or bypass a refusal.
- Wire existing app-root liveExchange factory to a narrowly scoped private development configuration only when both DEBUG and DEEZER_PUBLIC_METADATA_DEVELOPMENT are explicitly defined, after applicable terms are accepted and private development access is confirmed permitted. 27 existing candidate read-only music route families, same direct HTTPS origin, no auth credentials, user account/audio/preview requests, proxy, alternate identity or fallback. No new catalogue or engine. Session-wide stop on HTTP 401/403/429 or Deezer JSON API codes 4/200/300; pending in-flight requests are not retried and successful responses are not returned after a stop. Existing shipping scope remains empty; ordinary production build does not activate. No request made by this commit. No new IPA or full compile, existing isolated CI pending. The flagged DEBUG build path and native access still need verification; no claim of authorization or actual provider access. Existing D5.4-before-physical-beta rule remains binding. Do not keep adding offline sub-stages while permission is unresolved.
