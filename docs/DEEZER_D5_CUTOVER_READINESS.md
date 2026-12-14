# D5.0 — Spotify cutover readiness and full-target validation

Baseline: deezer-new-way at 7fc52d6441e0542695806059df991caf62704189; laboratory #43 (49274113678), job 151599663097. All 298 offline groups and existing S5 gates passed. Inventory scanned 317 tracked Swift files, with 76 provider, 134 identity, and 20 source pattern matches (overlapping candidate line counts, not independent dependency counts).

## Remaining runtime dependencies (source anchors rechecked)

| Area | Existing consumers | Required before cutover |
| --- | --- | --- |
| Search | SearchViewModel 343–345 | Authorized provider composition and typed projections; preserve global search and distinct nonmusic handling. |
| Home / Explore | HomeViewModel 194, 263–272; ExploreViewModel 47, 81–85 | Deezer chart/editorial/genre sections, cancellation, pagination, empty/error states; no fallback music catalogue. |
| Detail and sharing | AlbumDetailView, ArtistDetailView, PlaylistDetailView, AlbumContextMenu, PlaylistMoreSheet, YTItem webUrl | Canonical detail dispatch, complete relation pagination, valid share destinations, no Deezer IDs sent to YouTube. |
| Playback | NowPlaying 578–609, 1223, 1790–1803; PlaybackManager 1659–1664, 2827–2833, 3042–3044; DownloadManager 433–434 | Replace music resolver only after independently verified authorized audio composition; retain current D3.4A guards meanwhile. Audit direct NowPlaying and queue paths. |
| Discovery / radio / enrichment | CombinedDiscoveryService 41–54, SurpriseMeService 57–58, ArtistImageResolver 72–108, ArtworkResolver, RadioPoolBuilder, SpotifyStationSource, CatalogEnrichmentWorker, CatalogIdentityStore | Consolidate Deezer radio and metadata clients, implement actual station composition, remove Spotify-specific enrichment and avoid duplicate requests. |
| Persistence / import | LikeStore, ApolloLibraryStore, DownloadManager, PlaylistImportService, PortableLibraryCSVImporter, CatalogIdentityEntity, DatabaseMigrations | D4 pure contracts are not GRDB transactions. Use canonical keys, protect unrelated data, do not invent legacy aliases. CSV as a user-supplied import format can remain independent of a live Spotify catalogue. |
| Nonmusic | HomeViewModel, PodcastDetailView, AlbumDetailView audiobook, PodcastAudioResolver, PodcastYouTubeResolver, SpotifyDetailService | Preserve functionality until a verified replacement exists. Deezer podcast fixtures do not demonstrate audiobook or podcast search coverage. |

## Integration compile

Both Apollo/Radio/DeezerRadioClient.swift and the new catalogue core declare DeezerAlbumDetail. Avoid a potential same-target name collision by renaming only the new model to DeezerCatalogueAlbumDetail and updating the explicit type references in active fixtures. No JSON, behavior or legacy radio changes.

Existing Nightly uses macos-26, latest-stable Xcode, FFmpegKit v9.0.2 and build_ipa.sh. That script already supports APOLLO_COMPILE_ONLY=1 and exits after compile/link, before packaging. Reuse that path in the existing Deezer workflow, after all offline suites, with read-only contents permissions and checkout pinned to the triggering SHA. Restore existing framework cache without saving; cold cache can require building the existing FFmpegKit dependency. Build script may make local generated project changes on the disposable runner; nothing is pushed. ApoloEngine project requirement is already revision 01c432fa0128edae18927163e85bc10588d4c201; Package.resolved lacks an ApoloEngine entry, so the actual dependency resolution and toolchain must be observed in CI. No project pin, engine or FF source changes. No artifact upload, signing, IPA or release. Trigger the full compile via explicit [deezer-full-compile] commit marker or manual workflow dispatch on this branch; standalone labs remain the normal push check.

## Exit criteria and order

1. D5.0: real app compile/link passes; diagnose actual target errors without weakening previous fixtures.
2. D5.1: implement disabled provider-neutral screen/detail composition and test it against actual UI paths.
3. D5.2: authorized native Deezer transport, evidence for endpoint coverage and independent lawful carrier/real audio verification. D0 HTTP403 remains unresolved; do not work around denial. Full build is not authorization or playback success.
4. D5.3: actual transactional canonical library and download handling; real nonmusic replacement and QA; switch music catalogue with no permanent Spotify fallback.
5. D5.4: remove unused Spotify session/GraphQL/provider dependencies only after replacement works; verify source inventory, full compile and device QA. Preserve unrelated data and S5 behavior. No destructive reset or migration table.

This is a readiness report, not an assertion that any D5 runtime replacement is complete. The existing live Spotify path remains unchanged in this commit. Full compilation is pending.

## D5.0 result

#44 / 49275312983: parser and full iOS compile/link SUCCESS, Xcode 26.6, engine pin checked out as required, no IPA. D5.1A fixture screen composition now prepared; runtime view models remain unchanged.
