# D1.9 — Apollo integration audit (2026-12-14)

Branch deezer-new-way, D1.8 PASS 98/98 (run 49245371817). This is an integration inventory, not a full semantic audit or runtime activation.

## Confirmed directly from branch files

| Area | Evidence | Required migration gate |
|---|---|---|
| Search | Apollo/Search/SearchViewModel.swift:343-345 — SpotifyCatalogProvider, SpotifyCatalogMapper | Inject catalogue provider and source-aware UI projection, preserve nonmusic behavior separately. |
| Home | Apollo/Home/HomeViewModel.swift:194,263-272 — SpotifyHomeService and Spotify search for nonmusic | Replace music discovery independently; preserve podcasts/audiobooks. |
| Explore | Apollo/Explore/ExploreViewModel.swift:47,81-85 — Spotify home/search/mapper | Provider-independent sections and genre/mood capabilities. |
| Playback | Apollo/Audio/PlaybackManager.swift:1658-1663,2825-2831,3034-3036 — Spotify prefix branches and resolver | Introduce source-aware catalogue routing before generic video handling; preserve S5 audio rejection and quality policy. |
| Downloads | Apollo/Services/DownloadManager.swift:429-430 — Spotify-only resolution | Same authorized audio routing as playback; existing local files unaffected. |
| Sharing | Apollo/Networking/Models/YTItem.swift:589,614,634,640,645 — Spotify share URL branches | Explicit provider-aware link generation, no false YouTube URL. |
| Imports | Apollo/Core/LibrarySync/PlaylistImportService.swift:133,161-175 — Spotify ID/search/mapper | Preserve old IDs and offline imports, additive aliases only. |
| Detail | Apollo/Detail/AlbumDetailView.swift:35-40; ArtistDetailView.swift:34-37; PlaylistDetailView.swift:51-54 | Dispatch typed IDs to their own detail provider; don't pass Deezer IDs to YouTube/Spotify. |
| Radio | Apollo/Radio/RadioPoolBuilder.swift:344-346,473,492,511-513,596-616 | Audit station discovery, album expansion and matching; preserve explicit fallback/error behavior. |
| Models | Apollo/Catalog/CatalogModels.swift, CatalogProvider.swift | Existing enum lacks Deezer; nonoptional duration/explicit fields cannot represent unknown; D1.8 temporary model copy is not production integration. |
| Identity | Apollo/Catalog/CatalogIdentity.swift | ISRC identity and Spotify/YouTube columns; no destructive migration; do not equate syntactically valid ISRC with verified same recording. |
| UI mapper | Apollo/Catalog/Spotify/SpotifyCatalogMapper.swift | Adds Spotify namespace to inputs; must not map Deezer through this code. |

Default branch search also located CombinedDiscoveryService, SurpriseMeService, CatalogEnrichmentWorker, ArtistImageResolver, NowPlaying, SpotifyStationSource, album/playlist context menus and podcast detail. These are leads, not fully verified branch coverage. The CI audit inventories exact tracked Swift files on the working branch, including source switches, literal prefixes and provider references. Regex hits are candidates for human review, not semantic proof of completeness.

## Integration order

1. Audit exact branch inventory and inspect remaining consumers; define explicit ID parse/format and provider-neutral mapper contract (no production activation).
2. Add disabled catalogue provider composition, route by qualified source, preserve metadata unknowns and verify UI projections; no live fallback or legacy DB mutations.
3. Build app target and test fixture-backed search/details, discovery and playback/download routing; maintain S5 and existing nonmusic/import flows.
4. Authorized endpoint/device evidence and Deezer terms required before activation; verify native behavior, real response shapes and cache policy. No bypass of D0 HTTP 403.
5. Only then replace runtime music discovery, validate migration and remove obsolete Spotify network dependencies. No automatic merge or IPA at this stage.
