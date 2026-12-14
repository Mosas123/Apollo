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
