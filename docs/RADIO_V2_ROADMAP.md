# Radio v2: roadmap

Branch: `feat/radio-v2` · base: `main` (0.15.1) · replaces `feat/radio-mood-controls`. **Merged to `main` on Nov 30, 2026 (squash d57b904, PR #84).**

## Principle

When someone taps **Start radio** on a song, they are asking:

> "I want to stay in this vibe. Give me more music that feels similar and flows well, and if you can, surprise me with good things I don't know… but without breaking the mood or wearing me out with the same artists."

The radio is **a good DJ who understood the song** and knows how to keep you company without boring you or breaking the mood.

### The 7 expectations and where they are met

| # | Expectation | Phase |
|---|---|---|
| 1 | Faithful to the vibe (mood, energy, feel) | 1 (rings + vibe), 4 (per-song energy and genre), 6 (co-listening) |
| 2 | Continuity, it never stops | 1 (pool + local buffer) |
| 3 | Discovery with judgement | 1 (discovery ring), 6 (co-listening) |
| 4 | Doesn't cycle the same artists | 1 (single artist rule) |
| 5 | Reacts to likes and skips | 2 |
| 6 | Subtle control | 3 |
| 7 | Works well for hours | 5 (leash, artist rest, passive listening) |

## Lessons from `feat/radio-mood-controls`

**What we kept:** `DeezerRadioClient`, `ListenBrainzClient` with artist verification on Spotify, the on-disk `RadioDiscoveryCache`, `MusicBrainzClient.artistMBID` with an on-disk tag cache, the generation/cancellation pattern, and the adjustment notice with **Undo**.

**What we don't repeat:**
- Stacked filters that contradict each other (arc → diversity → sequence → gap).
- A cache whose key changes on every refill and never hits.
- Network requests on every refill (12 to 20 serial requests for every 6 songs).
- 500 lines and 28 radio variables inside `NowPlaying`.
- Two different mood systems.
- Strings mixing Spanish and English.
- Likes counted as skips.

## Architecture

```
NowPlaying ──(5 events)──▶ RadioSession (@MainActor, @Observable)
                              │  state: seed, settings, history, feedback
                              ├─▶ RadioPicker         (pure, no network, tested)
                              ├─▶ RadioFeedbackPolicy (pure, tested)
                              └─▶ RadioPoolBuilder    (actor, all networking)
                                     Spotify · Deezer · ListenBrainz · [YouTube as a signal]
```

- **`RadioSession`**: owns the whole session. `NowPlaying` only reports: `start`, `trackStarted`, `skipped`, `liked` and `queueNeedsMore`.
- **`RadioPoolBuilder`**: builds the pool **once** at start (about 150 songs, sources in parallel). It only goes back to the network to refill in the background.
- **`RadioPicker`**: picks the next songs from the pool **without network**, instantly. The rules live here.

---

## Phase 0: base and CI

- [x] `feat/radio-v2` branch from `main`.
- [x] Draft PR (#84): the *Nightly Build* workflow builds and uploads the IPA on every push.
- [x] `scripts/test-radio-v2.sh` with the pure policies, wired into *Nightly Build* and *Station Policy Checks*.

**Acceptance:** the PR produces a green IPA.

## Old engine cleanup

- [x] Removed the old engine: `StationService`, `StationIntentMix`, `StationDiversityPolicy`, `RadioLearningStore`, `RadioBanditStore`, `RadioTasteStore`, `CatalogEmbeddingStore`, `RadioMetrics`, the old diagnostics, the "Customize Radio" sheet (`RadioOptions`/`RadioStyle`) and the YouTube radio (`fetchRadio`, RDAMVM).
- [x] "Similar to this song", Surprise me and Daily Discover use `RadioSuggestions` (v2 engine).
- [x] "Autoplay similar" at the end of a regular queue starts a v2 radio from the last song.
- [x] Live radio (stations) is untouched: it is a different feature.

## Phase 1: core (session, pool and infinite queue)

**Status:** done.

**Ring pool**, each candidate with `ring`, `vibe` (0–1), `artistKey` and `source`:

| Ring | What it is | Sources |
|---|---|---|
| 0 · Anchor | The seed's artist, their album and hits | Spotify artist overview + album |
| 1 · Near | Related artists, same genre | Spotify related + Deezer `/artist/radio` |
| 2 · Discovery | Neighbours of neighbours, co-listening | ListenBrainz (verified) + Deezer related |

An artist is **near** when any source links it to the seed's artist, and **discovery** otherwise. The discovery round fetches the most-referenced artists of the frontier (artists met in the related lists of artists already fetched), **unlinked ones first** (`RadioFrontierPolicy`). Before that, the seed's own related artists beyond the first six led the frontier with a head start, so every "discovery" pick was linked and landed in near: the discovery ring stayed at 0 (Bad Bunny radio, Nov 30, 2026).

**Vibe:** the ring's base, plus a **consensus** bonus (when the song or artist appears in several sources), plus MusicBrainz tags shared with the seed.

**Mix by Discovery** (ring 0 / 1 / 2):
- Familiar: 50 / 40 / 10
- Balanced: 25 / 50 / 25
- Explore: 10 / 40 / 50

**Single artist rule.** There is no other filter.
- Minimum gap between songs by the same artist: Focused 3, Balanced 5, Varied 8.
- Maximum per 20 songs: 4 / 3 / 2.
- No song repeats within a session.
- **Every credited artist counts**: if the seed artist appears as a guest (feat., "A, B", "A & B", "A x B" or "(feat. B)" in the title), that song counts as theirs for the gap and the cap. The same applies to removing an artist from the session and to long-session rest.

**Infinite queue:**
- There are always **5 or more** songs ahead, picked from the pool instantly.
- Below 40 unused candidates, the pool is refilled in the background, expanding from the songs that worked.
- If nothing is left, the pool is rebuilt from the current song. **Never silence.**

**Acceptance (pure tests):**
- In 300 picks, no violation of the gap or the cap.
- The ring mix holds within ±10 %.
- Zero repeats.
- The picker makes no network calls.

## Phase 2: simple, predictable feedback

**Status:** done (`RadioFeedbackPolicy`, picker focus, notice with Undo in the Queue).

| Event | Effect |
|---|---|
| Like | Artist ×1.3 for the session; the song becomes a secondary seed of the pool |
| Skip before 30 s | Artist ×0.6 |
| 2 early skips of the same artist | Artist removed from the session |
| Skip after 30 s | Weak signal, artist ×0.85 |
| 3 early skips in a row | Re-centre on the last liked or completed song; notice with **Undo** |

- Only what comes next is rebuilt: the current song, the next one (it may be preloaded) and the songs you added yourself are left alone.
- For 8 songs the re-centre prefers the anchor song's artist and their related artists, without breaking the variety rule.

**Acceptance:** pure tests of `RadioFeedbackPolicy` for every row of the table.

## Phase 3: controls in the Queue (compact row)

**Status:** done (header, control row, safe lead-in).

- Header: **Radio · Based on "song"**.
- Compact, always-visible row with 3 menus:
  - **Discovery**: Familiar / Mixed / Explore
  - **Variety**: Focused / Balanced / Varied
  - **Energy**: Calmer / Same energy / More energy (active since phase 4)
- Every change re-picks **only** the upcoming radio songs, instantly and without network (the current song, the next one and the ones you added stay).
- All strings live in `Localizable.strings` (en, es, fr, pt-BR, zh).
- **Safe lead-in** (from the streaming psychology analysis): the first 5 songs of every radio come only from the anchor and near rings, sorted by vibe. Discovery comes after: that is where "this app gets me" is decided.
- Controls belong to the session: every new radio starts at Mixed / Balanced.

**Acceptance:** changing a control updates the queue in under 100 ms with no network requests.

## Phase 4: layered energy, open to providers and add-ons

**Status:** base chain done (`RadioEnergyProvider`): cache → downloads + Music Understanding (iOS 27) → Deezer by ISRC or title/artist → seed tags. Per-artist energy as an estimate, target from the Energy control, penalty outside the tolerance and a soft fluency rule. Pending: add-ons with `metadata` (the protocol needs a real add-on to test against), the optional preview analysis and `FormatEntity` loudness.

There has been no free, complete energy data since Spotify closed `audio-features` (Nov 2024). Energy **does not depend on a single service**: it is a chain of sources (`RadioEnergySource`) queried in order, and each new source (a provider, an add-on) plugs in without touching the radio.

**Rule:** this phase **does not touch the playback engines**. ApoloEngine is in development and will be the only engine; mpv will be retired. Everything below works without either of them.

### Current chain (no engines)

| Order | Source | What it gives | Data it uses |
|---|---|---|---|
| 1 | On-disk cache (per song, 30 days) | What was already measured | None |
| 2 | **The user's add-ons** with the `metadata` capability | `bpm`, `energy` (0–1), `loudness`: optional fields in the metadata response | Up to the add-on |
| 3 | **Downloaded files** + Music Understanding (iOS 27+, on device) | BPM (Rhythm), energy and drive (Pace), loudness | None, the audio is already on the iPhone |
| 4 | Deezer `/track/isrc:{isrc}` (exact ISRC match) | `bpm` + `gain` | One small JSON per song |
| 5 | Stored loudness of played formats (`FormatEntity.loudnessDb`) | Loudness | None |
| 6 | MusicBrainz tags | Rough energy | Already cached |
| Optional | Deezer's 30 s preview + Music Understanding (iOS 27) | Full analysis | ~0.5 MB per song; off by default, behind a "Better energy accuracy (uses more data)" setting |

- Only the seed and the **next ~10** songs are measured.
- BPM may come at half or double: it is normalised against the seed.
- A song's measured energy improves the estimate for the next songs by the same artist.
- "Same energy" = the seed's ±0.15; "Calmer" lowers it by 0.25; "More energy" raises it by 0.25.
- **Fluency:** at most a 0.25 energy jump between two consecutive songs.
- **Seed without data:** if no source knows the seed's energy, the median of its already measured neighbours (anchor and near rings, at least 3) stands in. Meanwhile the Energy control stays tappable and explains its state ("Measuring energy…" or "No energy data for this station yet"). Deezer accepts any of the credited artists and tries a plain search when the strict one finds nothing.
- The add-on `metadata` capability is already reserved in the manifest but has no endpoint: this phase defines its response (optional fields) and documents how an add-on can provide audio features.
- Ruled out for now: ReccoBeats (unreliable according to forums), GetSongBPM (BPM only and requires a backlink), and the paid ones (FreqBlog, Soundcharts, Cyanite). A user add-on can wrap any of them.

### Artists and albums that mix genres

An album can mix salsa with reggaeton (and so can an artist). "Same album" or "same artist" doesn't mean "same sound":

- [x] Songs from the seed's album enter as **near, one hop away**, with the reason "From the album…", no longer as anchor.
- [x] The **lead-in** prefers songs whose **own energy** matches the seed's.
- [x] An artist's average energy only stands in for their other songs when their measurements **agree** (spread ≤ 0.2); if the artist is varied, each song needs its own measurement.
- [x] The seed's artist and album songs are measured first, and with those measurements the opening of the queue is **refined once**.
- [x] **Per-song genre:** the same data the catalogue enrichment already uses (Apple's per-track `primaryGenreName`, via the iTunes search, cached 30 days). Same genre as the seed adds, a different one subtracts, unknown is neutral. A song only "confirms" in the lead-in if no known signal (energy or genre) contradicts it. Budget of 3 Apple lookups per round because that service is rate-limited.
- When the seed's own genre can't be found, the genre its artist's songs share (at least 2, a 60 % majority) becomes the target. A different known genre costs 0.3 (it used to be 0.12, too weak to stop a co-listened pop hit).
- [ ] If Apple gives a whole album the same genre, energy is the only thing that separates songs. Possible extra signals later: YouTube Music as a names-only signal (Phase 6) and Music Understanding's instrument activity (downloads today, live audio with ApoloEngine).

### Genre chain

Apple alone left too many songs (and seeds) without a genre: a Bob Marley station had "Target genre: unknown" and drifted into Jennifer Lopez, Rihanna and the Black Eyed Peas. The genre now comes from a chain of sources, like the energy chain (`RadioGenreProvider`, `RadioGenreFamily.swift`):

- [x] **One vocabulary.** Every source's names become a family of one shared list: Apple's "Hip-Hop/Rap", Deezer's "Rap/Hip Hop" and MusicBrainz's "hip hop" are all `hip-hop`. Families sit in groups ("tropical", "latin-urban" and "regional-mexican" are in `latin`). Names that say nothing about the music ("Music", "Holiday", "jamaican") are ignored. Matching uses whole words, so "reggae" never matches "reggaeton".
- [x] **Sources, cheapest first:**
  1. Disk cache: every source's earlier answer for the song (30 days). Apple genres cached before the chain still count.
  2. **Deezer album genres** (no key). The track match is shared with the energy lookup, and album genres are cached per album (90 days).
  3. **Apple per-track genre**, only when Deezer is missing or only says "Latin Music", within the existing budget of 3 per round.
  4. **MusicBrainz artist genres and tags**, only for seeds that are still unknown (1 request per second). Tags already fetched in this app run are free for any song of that artist.
  Seeds ask Apple and Deezer together.
- [x] **Voting.** Apple counts 1.0, Deezer 0.8, MusicBrainz 0.6 (later tags of one source count less). The heaviest group wins, then its most voted family; an umbrella answer ("Latin Music", "Asian Music") only stands when no source was more precise.
- [x] **Matching.** Same family: match. Different groups: clash (−0.3). Same group: members of `rock`, `urban` (hip-hop and R&B), `reggae` and `electronic` blend (neutral); in `latin` and `asian` each member is its own world (salsa still clashes with reggaeton). An umbrella next to a precise family is neutral.
- [x] **Seed artist's songs.** Their consensus works on groups first, then on one family when the songs agree; it also narrows an umbrella target ("latin" becomes "tropical"). A late, vaguer seed answer never undoes a precise target.
- [x] **Diagnostics** show where the target genre came from and how many songs each source classified.
- [x] **The seed's own recording.** A salsa song by a reggaeton artist (Bad Bunny's "BAILE INoLVIDABLE") got a reggaeton station, because Apple and Deezer had no answer and MusicBrainz only described the artist. Seeds now also ask for the **MusicBrainz recording's** genres and tags (`recordingGenres`, two gated requests, cached for the app run). The recording counts 1.2, more than any other source, because it is the only one that describes the song itself (Apple and Deezer are per album). A seed lookup asks Apple, Deezer and the recording together, then always the artist, so song and artist can be compared.
- [x] **Outlier seeds.** When the recording's family clashes with the artist's (salsa vs reggaeton), the seed "doesn't sound like its artist": the recording's family becomes the target (the artist's many tags can't outvote it), and the seed's own YouTube mix may bring new artists (see Phase 6). An umbrella answer ("latin") never makes an outlier.
- [x] **Diagnostics** list what every source said about the seed: "Seed genre votes: apple no answer · recording tropical · deezer no answer · musicbrainz latin-urban (the song doesn't sound like its artist)".
- [x] **QA result (Nov 30, 2026):** for "BAILE INoLVIDABLE" MusicBrainz had no recording answer, Apple none and Deezer only "latin" (the album). No metadata source knew it was salsa, so the song's sound has to decide.
- [x] **Song style from audio (opt-in, beta).** Seeds are also *heard*: their 30 s Deezer preview (about 0.5 MB) goes through Essentia's **Discogs-EffNet** (400 Discogs styles) on the device. Its confident styles (top style ≥ 0.08, others ≥ 30 % of it, at most 3) become `audio` votes, weight 1.5, the strongest source. Discogs style names were added to the vocabulary (son montuno, guaracha, mambo, boogaloo…); unknown styles fall back to their parent genre ("Latin---Tango" → latin). Results are cached for 90 days, so a seed is heard once. Details, licence and the conversion pipeline: `tools/style-model/README.md`.
  - The model is CC BY-NC-SA 4.0 (non-commercial). It is never in the repo or the IPA: the `Style Model` workflow converts it to Core ML, checks it against ONNX Runtime and publishes it as the `style-model-v1` prerelease; the app downloads it (checking every file's SHA-256) only when the user turns the setting on (Settings → Player → Radio → Song style from audio), with the credits there.
  - The Swift front end (`RadioStyleFrontEnd`) is tested against a NumPy port of Essentia's, which CI checks against Essentia itself.
- [x] **Verdict.** A precise per-song answer (recording or audio) is now the song's genre, whatever its album or artist say. The **outlier** rule stays careful: a song is only an outlier (YouTube may bring new artists) when no precise per-song answer fits its artist, so a reggaeton song the model also hears as dancehall isn't one.
- [x] **QA on device (Nov 30, 2026).** "El Cantante" (Héctor Lavoe) was heard as `Salsa 0.40 · Guaguancó 0.22 · Afro-Cuban 0.19`: the pipeline works on the iPhone. "BAILE INoLVIDABLE" was heard as `Cloud Rap 0.42 · Trap 0.35 · Pop Rap 0.18`: Discogs files Bad Bunny under hip hop, and the 30 s preview may not be the salsa part. The audio verdict then moved the station to hip-hop, worse than before.
- [x] **Neighbouring genres.** Some families of different groups sound alike: latin-urban ↔ hip-hop (Latin trap is trap), latin-urban ↔ dancehall, latin-urban ↔ R&B, latin pop ↔ pop. A per-song answer that only names a neighbour of the artist's genre confirms the artist: no outlier, and the album and artist decide the verdict (BAILE INoLVIDABLE stays `latin-urban` instead of jumping to hip-hop).
- [x] **Report:** `Seed sound details` lists the top 5 styles, the strongest style in each third of the preview and which Deezer track was heard, to tell an intro from a wrong guess. Genre readings moved to a new cache (`genre.v3`), so seeds are heard again and Apple's reasons show.
- [x] **Why a source had no answer** is in the report: `apple 10 results, none matched`, `recording not found`, `deezer no match`, `audio no preview`… Apple now looks at 10 results instead of 5.
- [ ] To investigate with the new report: why Apple doesn't match some seeds (seen with Bad Bunny and Drake seeds).
- Considered and left out: Spotify artist genres (being removed, often empty), Music Understanding (no genre), Discogs (genre and style, but 25–60 requests per minute), Last.fm tags (needs an API key and is non-commercial only; a good fit for a user add-on through the `metadata` capability).
- [x] **Hearing the seed as it plays (beta, needs ApoloEngine Beta for music).** ApoloEngine's branch `feat/pcm-observer` adds a read-only PCM handler (`setPCMHandler`) on both routes. `RadioAudioListener` mixes and resamples what plays to 16 kHz mono into a buffer allocated beforehand (no allocation on the audio thread) and stops when another song starts. The radio starts as usual and is refined twice: after 35 s, and with up to 95 s (or when the song ends, if it had at least 15 s). That hearing replaces the preview's audio votes, the verdict is worked out again, the target genre changes if needed (the upcoming songs are rebuilt) and YouTube may open if the seed turns out to be an outlier. The report says `Hearing the seed as it plays: listening / heard 95 s / off (…)`.
- [x] **QA on device (Dec 1, 2026), build 1036.** "Amor y Control" (Rubén Blades) heard as `Salsa 0.60` in all three thirds after 36 s. "BAILE INoLVIDABLE" heard after 95 s as `Salsa 0.21 · Cumbia 0.18 · Descarga 0.13`, thirds `Cloud Rap / Pop Rock / Salsa`: the salsa starts after the first minute, which is why the preview and the first 36 s never heard it. The target moved to tropical, but the upcoming songs stayed urban: the pool only had Bad Bunny's neighbours. (Earlier builds: a batch of 64 patches failed, and a crash report showed Core ML on the GPU with the phone locked; the model now runs on CPU and Neural Engine only.)
- [x] **Outlier by hearing.** A hearing that clashes with the genre the station assumed (`RadioGenreFamilies.contradicts`: both precise, not related, not neighbours, e.g. latin-urban → tropical) makes the seed an outlier even when MusicBrainz had no artist tags to compare with. A refinement (latin → tropical) or a neighbour (latin-urban → hip-hop) doesn't.
- [x] **Songs of the heard style.** When the seed is an outlier and the pool has fewer than 10 songs of its genre, `RadioPoolBuilder.styleNeighbours` takes the Deezer playlist that best stands for the heard style (editorial first, then one named after it, then the largest; `RadioStylePolicy.bestPlaylist`), resolves up to 12 of its songs on Spotify (two per artist) and adds them as **near**, reason "Same style: Salsa", with the genre already known. YouTube's held-back co-listened songs open too. Report: `Songs of the heard style: 12 Salsa songs from a Deezer playlist`.
- [x] **Energy from danceability and moods.** The style model v2 (`style-model-v2`) also runs Essentia's danceability, aggressive, happy, party, relaxed and sad heads on the same embeddings. `RadioStylePolicy.energy(fromMoods:)` turns them into the radio's 0–1 energy (danceability, party and aggression lift it; relaxed and sad lower it; a first guess to tune). It is the seed's energy when nothing measured it (tags and neighbours were guesses), and averaged with a measured tempo otherwise. Report: `moods: … → energy 0.78` in `Seed sound details`, and the energy origin `audio (danceability and moods)`.
- [x] **MusicBrainz:** a failed artist lookup (rate limit, offline) is no longer remembered as "no genres"; it is asked again next time. A name with accents that finds nothing is searched once more without them.
- [x] **QA on device (Dec 1, 2026), build of e9d99b5.** BAILE INoLVIDABLE: at 95 s the hearing made the seed an outlier, YouTube opened (8 new songs) and 12 salsa songs came from a Deezer playlist; most upcoming songs turned tropical (Víctor Manuelle, Wilser Andres, Romeo Santos & Prince Royce). The two discovery picks stayed reggaeton (they only came from Bad Bunny's second-degree artists). "I Had Some Help" (Post Malone, country): Apple and Deezer said country, but the model heard `Alternative Rock 0.38 · Pop Rock 0.33 · Brit Pop 0.20` (it learned country from older Discogs records), the station became alternative and the queue filled with Arctic Monkeys, Garbage and Smashing Pumpkins.
- [x] **The catalogues overrule a lone hearing.** When the audio model is the only per-song source (no recording tags) and Apple and Deezer each name the same precise genre that clashes with what it heard, they win (`RadioGenreReading.overruledHearing`): a model mistake is likelier than both catalogues filing the album wrong. The hearing still decides when a catalogue is missing or only says "Latin Music" (BAILE INoLVIDABLE). The outlier check uses the verdict, so a misheard typical song never opens new artists. Report: `audio alternative (overruled: apple and deezer agree on country)`. Verdicts are worked out from the stored votes, so cached readings follow the rule at once.
- [x] **Which style to look for.** The heard-style songs use the strongest heard style of the station's genre (`RadioStylePolicy.fillStyle`), or the genre itself when the model heard none of it ("country", not the misheard "Alternative Rock"; "reggaeton" for latin-urban). Never an umbrella.
- [x] **Discovery of the heard style.** After its 12 near songs, the playlist gives up to 6 more by artists no source links to the seed (one each) as **discovery**, so that ring isn't only the artist's second-degree neighbours. Report: `12 Salsa songs from a Deezer playlist (4 as discovery)`.
- [x] **Energy from the part of the heard style.** Hearings keep the moods of each third. When only some thirds sound like the station's genre (BAILE INoLVIDABLE: trap, trap, salsa), the seed's energy comes from those (`RadioStylePolicy.energyMoods`); otherwise from the whole. Energy origin: `audio (danceability and moods of the Salsa part)`.
- [x] **Energy and tempo of the queue, from previews (step 1).** With "Song style from audio" on, the station is on the **sound scale**: every energy comes from hearing the song, never from tempo (a 95 BPM reggaeton reads as calm by tempo, 0.86 by its moods), and the two scales are never mixed. The songs of the queue (the one playing and the next 8) get their 30 s Deezer preview heard even on cellular data (about 0.5 MB each); the rest of the pool's backlog only off cellular. Each preview gives the moods (style model) and **sound measures** computed on the same mel frames, no model needed (`RadioSoundPolicy`): tempo (autocorrelation of the spectral flux, 60–200 BPM nudged towards 120, folded into 70–180), hits per second, the median second's loudness and the share of power above 2 kHz. Energy = 0.7 × moods + 0.3 × measures; the measures' weights are a first guess to calibrate with reference songs. Readings are cached 30 days (`preview` source); the seed's heard energy uses the same blend. Report: `Scale: sound (…)` and each upcoming song with its energy, BPM and source; `Seed sound details` gains `sound: 96 BPM · 4.1 hits/s · -10 dB · bright 0.12 → 0.64`.
- [x] **QA (Dec 1), BAILE INoLVIDABLE on the sound scale.** The heard-style songs filled the queue with salsa (16, 4 as discovery) and the seed's energy came from its salsa part (0.69), but: 6 of 8 upcoming songs stayed "not heard yet" (a measuring round only ran on the next queue event, minutes away during a 6-minute seed); YouTube co-listening was skipped (the seed played from another source, so no YouTube id); and the next song, picked before the hearing, was Latin urban between the salsa seed and the salsa queue. Fixed: a measuring round follows 15 s after each one while anything is left; the YouTube id comes from the Spotify resolver's carrier; when the target changes, the next song is re-picked too if it no longer fits and the current song has more than 30 s left; for an outlier seed, songs of a clashing known genre stay out of every ring while enough others are left.
- [x] **Smooth genre transitions (step 1).** Genres of two songs in a row are 0 (same), 1 (close: blending siblings, a coarse answer, neighbours, or bridges such as tropical ↔ Latin pop ↔ Latin urban, pop ↔ rock, country ↔ folk) or 2 steps apart (salsa ↔ reggaeton, salsa ↔ rock) (`RadioGenreFamilies.step`). Like the energy jump, the next pick stays within one step of the last queued song while something else is left (genre first, then energy). Exploring moves one step at a time.
- [x] **Subgenres by sound (step 2).** Every heard song keeps its 12 strongest Discogs styles (its sound profile). The next pick gets up to ±0.08 for sounding like the previous song (cosine of the two profiles, `RadioSoundMatch`): salsa dura after salsa dura beats bachata after salsa dura, even though both are tropical. Unheard songs are neutral. Report: `Genre jumps between songs in a row: 0 of 7 known pairs · sound profiles: 8/9`.
- [x] **QA (Dec 1, second run), BAILE INoLVIDABLE from a remembered hearing.** The station started right (tropical, energy 0.69 from the whole song heard in the first run), then the hearing of its first 36 s (the trap intro) flipped it to Latin urban: energy 0.40, the seed marked as an outlier, the YouTube mix opened to new artists, and "not needed (18 latin-urban songs already)" instead of salsa songs. The full hearing at 1:38 brought tropical back, but no salsa songs joined (the seed was already an outlier), so the rebuilt queue was Latin urban. Fixed:
  - When the station already heard the seed (preview, or the whole song earlier), the partial ~35 s hearing changes nothing and isn't remembered; the rest of the song decides. Report: `heard 36 s so far, sounds like latin-urban: keeping tropical until more of the song is heard`.
  - An outlier heard as another genre gets that genre's songs too.
  - When MusicBrainz knows nothing about the artist (no outlier verdict possible), the artist's own songs in the pool stand in: up to 6 of them get a genre (Apple's per-track lookups), and when two thirds of those with a precise genre are a jump away from the seed's, the seed doesn't sound like its artist (`RadioGenreFamilies.soundsUnlikeArtist`). Artists who mix genres aren't judged against. Trace: `RADIO_GENRE artist check: seed=tropical theirs=latin-urban,… unlike=yes`.
- [x] **QA (Dec 1), Corazón Sin Cara (Prince Royce, bachata).** The recording's MusicBrainz tag said Latin pop, so the seed started as Latin pop and was marked an outlier for a bachata artist: its YouTube mix opened to new artists and a "latin pop" playlist joined (Maluma, Rauw Alejandro, Yandel, filed as Latin pop by the playlist). Hearing it brought tropical back, but those songs stayed. Fixed: outliers and contradictions need a genre jump (`distance ≥ 2`); a bridge (tropical ↔ Latin pop) or a neighbour is no surprise. The partial-hearing rule above only applies when the model agrees with the station's genre (`RadioGenreReading.hearingAgrees`); here the model heard "African / Soukous" (it has no strong bachata style) while the verdict was Latin pop, so the partial hearing still corrects the genre at 0:40.
- [x] **QA (Dec 1), Dile al Amor (Aventura, bachata).** The model heard "Bolero · Reggaeton · Rhythm & Blues" (Latin pop), the only per-song source, so the station's genre became Latin pop even though Apple and the artist's MusicBrainz tags say tropical. Latin pop is one step from both tropical and Latin urban, so reggaeton passed the genre-step rule, and the seed counted as an outlier (new YouTube artists, 2 songs from a "Bolero" playlist). Several far discovery songs were remixes with no genre and no energy: Deezer writes "Tiroteo (Remix)" where we have "Tiroteo - Remix", so nothing matched and unknown songs never get blocked. Fixed:
  - Apple's genre overrules a hearing that is one step off when the artist's MusicBrainz tags agree with Apple (`RadioGenreReading.overruledHearing`). A jump away from both is still the hearing's call (a salsa song by a reggaeton artist). Report: `audio latin-pop (overruled: apple and musicbrainz agree on tropical)`.
  - The outlier fix above (a bridge is no outlier).
  - Deezer matching: when the exact title isn't found, the same song in another version counts (`DeezerRadioClient.coreTitle`: no brackets, featured acts or " - Remix" ending), and a third search uses the bare title. Remixes get a preview, an energy and a genre.
- [x] **QA (Dec 1), Rechazame (Prince Royce, bachata).** The target was tropical, yet half the songs in a row were genre jumps: reggaeton such as Pepas and Dile came in at the seed's high energy (0.83: the moods model hears bachata as very danceable and happy), while a real bachata, Propuesta Indecente, was re-picked for being 0.2 calmer. Reggaeton slipped through because Deezer files most Latin albums as "Latin Music", one step from everything Latin, and Apple (which says "Urbano latino") was only asked for 3 songs per measuring round. Fixed:
  - The next 5 queue songs always get Apple's genre.
  - Radio picks found to be a genre jump from the station's once measured leave the queue, and the buffer refills at the end (the next song only with more than 30 s left). Songs the listener added stay. Report: `Dropped once measured: N genre jumps · M far in energy`; trace `RADIO_QUEUE dropped once measured: …`.
  - A song of the station's own genre only counts as off for energy beyond twice the tolerance (0.30 instead of 0.15): energy is the noisier signal.
- [x] **Report: why a song got through.** `Genre jumps kept out at the last pick: N of M songs` (Queue: how many songs the artist rule allowed and how many the genre-step rule kept out; 0 when it had to relax), `Pool genres: X precise · Y umbrella only ("Latin Music") · Z unknown` (Genre: an off song with many umbrella or unknown genres in the pool slipped through for lack of data, not because of the rules), and `Artist weights: … ×0.60 · … ×1.30` (Feedback: the four artists likes and skips moved most).
- [x] **Energy tolerance for the station's own genre adapts (QA, Rechazame).** A seed whose energy is extreme for its genre (the moods model hears bachata at 0.83) pushed most bachatas out while reggaeton at 0.8 fit. Per batch of picks, among the station's genre in the pool (measured energies only: an artist's estimate hides the spread), the tolerance widens 0.04 at a time, up to 0.35, while more than 45 % fall outside or fewer than 8 are inside (`RadioEnergyPolicy.genreTolerance`). Other genres keep 0.15, so no other style gains room. It applies to the score, to confirmed opening songs and to re-picks (at least 0.30 there). Report, only when widened: `Tolerance for the station's genre: 0.15 → 0.23 (83% of its measured songs outside 0.15)`.
- [x] **A close call doesn't vote (QA, Dile al Amor).** When the model's strongest style and the strongest one of a family that clashes with it are within 0.08 (Bolero 0.65, Reggaeton 0.63), the hearing gives no genre vote and the catalogues decide (`RadioStylePolicy.closeCall`). One family (salsa and cumbia) or siblings that blend (alternative and pop rock) are no rivals. Report: `audio unsure: Bolero 0.65 vs Reggaeton 0.63`.
- [x] **QA (Dec 1), build 1048.** BAILE INoLVIDABLE: the artist check flagged the seed at 0:02 (Bad Bunny's 6 songs in the pool all Latin urban), 16 salsa songs joined at 0:04, the trap intro was kept out (`kept=tropical partial=true`), 7 urban songs left once measured, 0 genre jumps in a row. Rechazame: `audio unsure: African 0.22 vs Reggae-Pop 0.19`, tolerance widened 0.15 → 0.27, 7 songs left once measured, all bachata. Dile al Amor: `audio unsure: Bolero 0.63 vs Reggaeton 0.61`, tropical, remixes recognised and dropped, all bachata. Fixed after it: a pick that moves up next to a song of its own artist once others leave goes too (gap 1 after the drops in BAILE, gap 3 in Rechazame); only the latest YouTube run applies (a stale one overwrote the report).
- [x] **Calibration check: a calm seed (Hasta Que Me Olvides, Luis Miguel).** Moods sad 0.90 and relaxed 0.81 give 0.04; with the sound measures (0.38) the seed reads **0.14**. Across today's seeds the scale spreads well: ballad 0.14, Dile al Amor 0.53, BAILE's salsa part 0.73, Rechazame 0.82. The moods carry the range (0.00–0.89); the sound measures stay between 0.38 and 0.71 and pull extremes towards the middle, which is fine as a damper. Tempo doubles on slow songs (La Incondicional at 157, Corazón Culpable at 158) but weighs 0.15 of the sound part (under 0.05 of the energy), so it waits. What did go wrong: two songs far above the target stayed in the queue (Es Por Ti 0.51, Eres 0.54, target 0.14), because energy was only checked when they were picked, before their previews were heard. Fixed: a radio pick whose **measured** energy is more than 0.30 from the target (or beyond the widened tolerance for the station's genre) leaves the queue once measured, like a genre jump.
- [x] **QA (Dec 1), build 1049: Tesoro Perdido (Dalvin La Melodía, bachata).** The preview read 0.56, then the first 36 s heard as it played (a soft guitar intro: relaxed 0.89, sad 0.79, no style the model was sure of) set the seed to 0.16, and 16 bachatas left the queue for energy in two rounds, even with the station's tolerance at its 0.35 ceiling and 100 % of its genre outside. Fixed: the partial hearing only sets the energy when nothing heard the seed yet (as for the genre); when even the widest tolerance leaves more than 45 % of the station's genre outside, the target doesn't fit the genre and its songs are never dropped or re-picked for energy; at most 3 songs leave for energy per measuring round.
- [x] **Subgenres inside families (step 3).** Salsa after bachata is the same family but not the same station. `RadioSubgenres` names subgenres inside the families whose members sound apart (tropical: bachata, salsa, son, merengue, cumbia, vallenato; Latin urban: reggaeton, dembow, Latin trap; regional Mexican; Brazilian; hip-hop; reggae; electronic), checked against the family classifier. Genre votes carry the subgenre their name gives, but only from the sources that name one reliably: the recording's tags, the heard style (only when the hearing agrees with the song's family: "African · Soukous · Son" is no son for a bachata) and the artist's MusicBrainz tags; Apple's and Deezer's album genres never ("Salsa y Tropical" on a bachata album). A song's subgenre is what its sources named, else its heard sound (salsa), else its artist's tags when they fit its family (Prince Royce's bachata; never Bad Bunny's reggaeton for his salsa song); the radio reads 3 artists' tags per measuring round, the seed's first. The station's subgenre is the seed's: its songs get +0.10, and once the last 8 songs hold as many songs of another known subgenre as Variety allows (Focused 1, Balanced 3, Varied 5), the next is of the station's subgenre or unknown while one is left. Report: `Target subgenre: bachata (falls back to tropical) · known for N pool songs · M artists' tags read` and `Subgenre match: 6 of 7 upcoming with a known subgenre (1 unknown)`. Latin pop (balada, bolero) and rock are left to the family and the sound profile: their names are too loose across sources.
- [x] **QA (Dec 1), builds 1051–1052 with subgenres.** BAILE INoLVIDABLE: subgenre salsa from 0:00 (its sound), 4 of 5 upcoming salsa; S91 (KAROL G) slipped in with no known genre although her tags said reggaeton, fixed: when a song's genre is unknown or only "Latin Music", the family of its artist's subgenre counts for the station's rules. Tesoro Perdido: subgenre bachata from the artists' tags, but half the bachatas read as son or merengue (the model has no bachata style), fixed: a subgenre the model can't hear (bachata, dembow, Latin trap, corridos, banda, sierreño, Brazilian funk, sertanejo, drill) comes from the artist's tag over the sound; and the seed started from the 36 s intro remembered by the previous radio, fixed: a partial hearing is only remembered when nothing was cached. Dile al Amor (1052): bachata, 3 of 3 known; but the opening held "Here Comes The Sun", "El Taxi" and "Say My Name" until the first measuring round dropped 7 of them, and Juanes's Latin pop passed the floor (unknown subgenre). Fixed: before the first picks, the pool reads what earlier radios cached (genres, MusicBrainz tags; no network); the subgenre floor also counts songs of another known family.
- [x] **QA (Dec 1), build 1052, Obsesión (Aventura).** Bachata from the artist's tags, 5 of 7 upcoming bachata, no jumps in a row; the opening still held "Say My Name" until 0:26 (fixed in the next build: the first picks read the caches). "Amantes de una Noche" (Natti Natasha with Bad Bunny, reggaeton) stayed upcoming as tropical: the report didn't say where its genre came from. The report now gives each upcoming song's genre and subgenre, and the dropped songs', with "(artist)" when the artist's tags decided them.
- [x] **QA (Dec 1), build 1052, Rechazame (Prince Royce).** Bachata, but 16 reggaetons dropped once measured in 1:41 (En La Cama, Borro Cassette, Desesperados, Felices los 4, Virtual Diva, Taboo…) and still upcoming: "Danza Kuduro" (Don Omar, after two of his were dropped), "El Efecto" (Rauw Alejandro, after "Desesperados"), "Adicto" (Tainy with Anuel and Ozuna). 22 songs held back from a recent radio of the same seed left the pool's unknowns mostly urban; every refill picked more of them. Fixed: a song with no precise genre takes the genre most of the pool's other songs by its artists have (guests included, each song once; at least two and two thirds of them), after the artist's MusicBrainz tags. The report marks it "(artist's songs)".
- [x] **QA (Dec 2), build 1055, Rechazame again.** The caches and the artists' songs work: 4 genre jumps dropped instead of 16, 81 of 98 pool songs with a precise genre (55 before), upcoming all bachata or tropical but one. Left: "La Bachata" (Manuel Turizo, a bachata) dropped on his reggaeton tags while its own genre was only "Latin Music", and "Explícale - Remix" (Yandel, reggaeton) upcoming as "latin". Cause: a song measured while far from the queue only read Deezer and never came back for Apple's answer, although "the next songs always get Apple's genre". Fixed: one of the next 5 songs with no precise genre comes back once for Apple (asked even when its artist's tags already gave its reading a genre); a queued song only leaves on its artist's tags or songs once Apple was asked about it (they still keep songs out of the picks); the artist tag lookups start with the queue's songs that have no precise genre.
- [x] **QA (Dec 3), build 1058, Rechazame.** 6 genre jumps left once measured (Donde Estan las Gatas, Cuatro Babys, Tacones Rojos, Mia, Dile, Neblina), 84 of 96 pool songs with a precise genre, tolerance 0.15 → 0.27. "La Bachata" and "Explícale" did not come up in this pool, so that fix still waits for a run where they do. The test's own Next taps halved Aventura's weight (×0.51): real skips by the rules. Fixed after it, with build 1057's Everlong radio as the evidence: a Next on a song that never played (it failed to load, or was still loading) is no skip. No rebuild, no re-centre, no artist penalty, nothing for the brain or the taste profile (`SkipFeedbackPolicy`; a position past 1 s still counts as heard). In 1057, songs that never loaded through the dead loopback proxy counted as skips at 0 s and re-centred the station three times.
- [ ] Step 2: hear every song as it plays (the ApoloEngine tap already used for the seed); a full-song reading replaces the preview's, and previews get a wider tolerance in the picker.
- [ ] Step 3: the next song from the prefetch (`StreamPrebuffer`, needs a read-only "file ready" hook), before it plays.
- [ ] Later: without the model, the sound measures alone, once calibrated.

### When ApoloEngine is the only engine (later)

Two sources are added at the start of the chain, with no extra data:
- **The audio already playing:** both ApoloEngine paths (AVPlayer with `MTAudioProcessingTap` and libavcodec with Float32 PCM) expose buffers to an observer. iOS 27: Music Understanding in stream mode. iOS 26: our own analyser (loudness with `LoudnessAnalyzer` + onset density).
- **Prefetch of the next song:** when Apollo pre-resolves the next song, the engine fetches its first 1 MB window, analyses it and reuses it for playback.

This requires a PR in ApoloEngine and happens **only when Nelson says so**.

**Acceptance:** QA on an iPhone with iOS 27 and with iOS 26; energy coverage and the source used visible in the diagnostics.

**To investigate:** Qobuz's private API reportedly has recommendations from seed songs. It could be a discovery source for users with Qobuz set up.

## Phase 5: long sessions (hours)

**Status:** done (`RadioLongSessionPolicy` + session).

- **Leash:** every 25 songs the radio re-anchors on the most recent song that worked (liked or completed), as long as it is 3 hops or fewer from the seed; otherwise on the seed. Every hop from the seed lowers the vibe of what it brings, and nothing below 0.35 enters the queue.
- **Artist rest:** after 2 hours, an artist rests 30 minutes between plays (on top of the variety rule).
- **Passive listening** (from the psychology analysis): if nobody touches the radio for 20 minutes (no skips, likes or controls), discovery is capped at Mixed, so nothing sounds too strange while nobody is watching. Touching anything restores the settings.
- No song repeats within a session.
- All these rules are **soft**: if one would leave the queue empty, it is ignored rather than going silent.

**Acceptance:** a pure 6-hour simulation (about 100 songs) with no repeats, with the artist rule and rest respected. ✅ in tests.

## Phase 6: YouTube Music as a co-listening signal (names only)

**Status:** done (`RadioYouTubeSignal`). "YouTube Music co-listening" setting in Settings → Player → Radio, **on** so it can be compared in QA.

- When the radio starts, the song's `RDAMVM` radio on YouTube Music is read: one request, cached for 7 days.
- Only **title and artist** are taken, and only from official audio tracks or official videos; covers, lyric videos and user uploads are discarded.
- Each name is looked up on Spotify with an **exact match**. Anything not found is discarded. **Nothing plays from YouTube.**
- Songs already in the pool are only **marked** as "listened together". A new song only enters (as near, with that reason) when its artist is the seed's or one another source already links to the seed: **YouTube only confirms, it never brings new artists**. Its mixes of very famous songs drift into party hits (a Bob Marley radio got Rihanna, J.Lo and Black Eyed Peas, Nov 30, 2026).
- **Exception: outlier seeds.** When the seed doesn't sound like its artist (its recording's genre clashes with the artist's, see "Genre chain"), the artist's neighbours are the wrong company and the seed's own mix is the best guide, so its new artists may enter (as near). The YouTube step waits up to 8 s for the seed's genre lookup to know this. Diagnostics say which rule applied: "N held back: artists no other source links" or "new artists allowed: the seed doesn't sound like its artist".
- "Listened together" gives a small bonus and counts as a **confirming** signal in the lead-in, but it **never overrides** a known energy or genre that contradicts the seed.
- With a Spotify seed, the radio waits up to 12 s for its playable YouTube version to resolve. If there is none (e.g. it plays through an add-on), the radio continues without this signal.
- If YouTube changes or fails, the radio continues with the other sources.

## Phase 8: language coherence

**Status:** done.

- Each song's language comes from its lyrics on LRCLIB (the provider the lyrics screen already uses), recognised on the iPhone with NaturalLanguage. The title is only used if it is long and clear. Cached for 90 days.
- The target is the seed's language (or the one the seeds share). Same language adds a little; a different one subtracts.
- Language **only objects**: a song in another language can't open the radio, but sharing a language confirms nothing on its own.

## Phase 9: memory across sessions

**Status:** done.

- Likes, skips and completed songs are remembered **per artist** across sessions and fade (half-life of one month). In a new radio they are a gentle nudge (×0.55 to ×1.6), never a block.
- Songs a radio already played this week step back: ×0.9 after one play, ×0.8 after two and ×0.7 from three.
- **Rotating opening:** the songs each radio opened with are remembered (per seed song). Starting the same song's radio again holds those songs back (×0.7 for the first 3 days, ×0.85 up to a week) and the opening comes from other equally safe songs. This only applies to the first 5 songs: later in the session those songs are as welcome as any other, so restarting a radio a few times doesn't push its best songs away. The diagnostics show how many were held back.
- Everything lives on the device (Application Support). "Forget radio memory" button in Settings → Player → Radio.

## Phase 10: radio from several songs

**Status:** done.

- "Start Radio" in a playlist's menu: up to 5 seeds spread across the list and across different artists. The first one starts playing.
- The pools of all seeds are merged; artists several seeds agree on rise. The other seeds are never picked as songs and act as anchors.
- The targets are what the seeds share: average energy, and the most common genre and language.
- The header says "Based on "playlist name"".

## Phase 7: diagnostics, QA and merge

**Status:** ✅ done. Diagnostics implemented (`RadioDiagnostics` + `RadioDiagnosticsView`, hidden behind developer mode since Apollo Brain B0), QA on the iPhone and **merged to `main` on Nov 30, 2026 (squash d57b904, PR #84)**.

- [x] Diagnostics in Settings → Player → Radio → **Radio diagnostics**, live while open (refreshes every 2 s, local numbers only):
  - Session: seed, state (active, passive listening, or ended X min ago) and controls.
  - Pool: candidates per ring, unused, background refills and what YouTube did.
  - Queue: picks per ring, real vs target mix, the **smallest observed gap** between songs sharing an artist (guests included) vs the rule, and how many carry guests.
  - Feedback: likes, early and late skips, completed, re-centres, re-anchors and removed artists.
  - Energy: status, reference and **where it came from** (deezer, tags, analysis or neighbours), target, measured songs and coverage of the upcoming ones.
  - Genre, language and artists remembered from earlier radios.
  - The last 40 events with the minute they happened.
- [x] **Copy report** button: plain English text to paste into a bug report.
- [x] When a radio ends, the screen shows the last session.
- [x] On-device QA: start, long sessions, control changes, likes and skips.
- [x] Merge to `main` with QA and a stable build.

### QA Dec 3: build 1062, Rechazame radio

- La Bachata and Explícale stayed out. The anchor ring was picked (4 of 26).
- Latin pop got in (Maluma, Marc Anthony queued; Yatra played): bridges,
  meant only for transitions, also decided station membership. Fixed:
  `stationStep` makes bridges a jump for strict stations (tropical,
  regional Mexican); the queue drop uses it and the picker takes
  on-station songs first.
- Three slower bachatas (0.49–0.52 against 0.82) were dropped for energy.
  Fixed: the station's own subgenre gets the widest genre tolerance (0.35).
- A test burst of quick skips cost the seed's own artist ×0.6. Fixed:
  skips in a song's first 3 s within 10 s of the previous one are browsing
  (×0.85, never remove); the seed's artist never drops below ×0.6.
- Discovery came out at 31 % against 50 %: the subgenre floor and the
  re-centre after the skip burst favour the near ring. Watching it.

## Closing rule for every phase

Small change → pure tests → push → CI IPA → QA on the iPhone → tick the phase.
