# Apollo Brain: roadmap

Branch: `feat/apollo-brain` · base: `main` (with Radio v2, #84) · draft PR #85.
Idea and research: `research/apollo-brain-algorithm.md` and `research/psychology-of-music-streaming.md` (Project).

## Principle

One brain for the whole app: **one listener model, one candidate engine and one objective per screen**. It learns how each person listens, draws conclusions over time and uses them everywhere, so the app "gets me" in the radio, on Home and in autoplay.

### Rules

1. **Everything on the iPhone.** Nothing leaves the device. "Forget memory" resets it all.
2. **Learns slowly and within limits.** It needs several sessions before changing anything, never goes past the extremes that already exist (Familiar ↔ Explore), and its conclusions fade if the listener changes.
3. **Negative is law; positive is a hint.** A block blocks everywhere; a like nudges, with a cap.
4. **Numbers are hidden, conclusions are not.** The technical diagnostics live behind a secret developer mode. Conclusions will be visible and correctable in plain words ("Your sound"), because a black box breeds distrust.
5. **Never injects into the user's things.** Their playlists, albums and shuffle are not touched without permission.
6. **Doesn't touch the engines.** ApoloEngine and mpv stay out, as in Radio v2.
7. **Same method as Radio v2.** Pure, tested policies, one phase per push, CI IPA and QA on the iPhone.

## Architecture

```
PlaybackEventRecorder ─┐
RadioSession ──────────┼─▶ BrainSignals ─▶ ListenerModel (pure) ─▶ BrainStore (disk)
LikeStore / blocks ────┘                         │
                                                 ▼
             Radio · Home · Autoplay · Surprise me · Search
                    (each asks: Brain.recommend(objective))
```

- **`BrainSignals`**: the single way in. Every event knows which screen it came from (radio, Home, search, library) and whether it counts toward the profile.
- **`ListenerModel`**: pure and tested. Turns signals into conclusions.
- **`BrainStore`**: keeps the model in Application Support. Over time it replaces `TasteProfileStore` and `RadioMemoryStore`.

---

## Phase B0: base and developer mode

**Status:** done (`SecretTapCounter`, `developerMode`, `scripts/test-brain.sh`). In PR #85, waiting for QA on the iPhone.

- Branch, roadmap and `scripts/test-brain.sh` wired into CI.
- **Secret developer mode:** tapping the version 7 times in Settings → About turns it on or off. "Radio diagnostics" (and later the brain's) only appears with it on.

**Acceptance:** without developer mode nobody sees the diagnostics; with it, everything works as today.

## Phase B1: signals in one place

**Status:** done (`BrainSignal`, `BrainSignals`, `BrainSignalLog`). In PR #85, waiting for QA on the iPhone.

- [x] `BrainSignals` (main actor) is the single way in: plays, completions, early and late skips, likes and unlikes from `NowPlaying` and `LikeStore`, and radio control changes from `RadioSession`. Podcasts are left out.
- [x] Each signal carries its **surface**, classified from the queue's context label and the current tab (`BrainSurface.classify`), with radio and autoplay taking over while a radio runs; plus the time slot, weekday or weekend, and for radio songs the ring, whether it opened the radio, and the energy jump from the previous song.
- [x] `BrainSignalLog` keeps them on the device as JSON lines (Application Support/Brain), 90 days and at most 20 000 signals. "Forget radio memory" also clears it.
- [x] **"Don't learn from this session"** in the player's ⋯ menu: the session plays normally, its signals are marked as not counting, and the taste profile and radio memory don't learn from it. A new queue learns again.
- [ ] Marking a whole playlist as "doesn't count" moves to B6, with the rest of the controls.

- `BrainSignals` receives everything: plays, completions, skips (early or late), likes, blocks, radio controls and their context (the song's ring, whether it was part of the opening, energy jump, time of day).
- Every event carries its **surface** (radio, Home, search, library, autoplay), to tell what the user chose apart from what we recommended.
- **"This doesn't count"** at the data level: sessions or playlists marked as such (sleep, kids, party) play normally but teach nothing.

**Acceptance:** pure tests of how every event is classified.

## Phase B2: listener model v1

**Status:** done (`ListenerModel`, `BrainDiagnostics`, `BrainModelStore`, `BrainDiagnosticsView`). In PR #85, CI green; waiting for QA on the iPhone.

Conclusions learned slowly, with caps and fading (half-life of one month):

| Conclusion | Learned from | Range |
|---|---|---|
| **Discovery appetite** | Likes and skips on songs new to the listener (discovery ring) vs familiar ones | Familiar ↔ Explore |
| **Opening** | Early skips in the first 5 songs of each radio | Normal ↔ Very safe |
| **Control habits** | Which Variety, Discovery and Energy the listener leaves set | The most used value, when clear |
| **Energy smoothness** | Skips right after an energy jump | Tolerance 0.25 ↔ 0.15 |
| **Moments** | All of the above per time slot (morning, afternoon, night, late night) and weekday vs weekend | Per slot, when there is enough data |

- A minimum of evidence before anything changes (for example, 5 radios or 40 songs).
- Brain diagnostics (developer mode only): each conclusion, its value, its evidence and why.

How it is built (`ListenerModelPolicy`, pure):
- [x] Only signals that count; sessions marked "don't learn" are listed in the diagnostics but teach nothing. Every signal fades with a one-month half-life, so a 3-month-old habit no longer reaches the minimum.
- [x] Each song's outcome: completed and liked count for it; an early skip against it; a late skip is a weak no (0.3). Rates are pulled towards 50 % when there is little data.
- [x] **Discovery appetite:** new songs (discovery ring) vs familiar ones (anchor and near), at least 40 radio songs with 10 of each. Familiar when new songs go 30 points worse; Explore when they go within 10 points and at least 65 % well; otherwise neutral (no change).
- [x] **Opening:** early-skip rate of opening songs, at least 15 (3 radios): 25 % or more is "safer", 40 % or more "very safe".
- [x] **Energy smoothness:** early skips after a big jump (≥ 0.15) vs a small one (< 0.1), at least 10 of each: 12 points worse gives a tolerance of 0.2, 25 points 0.15; otherwise today's 0.25.
- [x] **Control habits:** the value each control is left on, about 3 recent changes (a faded weight of 2.5) and a 60 % share. A change undone within 2 minutes was a try and doesn't count.
- [x] **Moments:** the same conclusions for each time slot (any day, weekdays, weekends) that has enough data of its own. Asking for a moment falls back to the slot on any day, then to overall, one conclusion at a time.
- [x] Settings → Player → Radio → **Brain diagnostics** (developer mode): every conclusion with its reason, or how far it is from having one, plus the moments, with **Copy report**. "Forget radio memory" also forgets the model.

**Acceptance:** pure simulations. A listener who skips everything new ends up at Familiar, one who likes new songs ends up at Explore, and with mixed data the model doesn't move.

## Phase B3: the radio learns

**Status:** done (`RadioBrainPlan`, `RadioOpening`, picker `maxJump`). In PR #85, CI green; waiting for QA on the iPhone.

The radio is the first to use the model:
- It starts with the Discovery and Variety that suit that listener at that time of day.
- The opening gets safer for listeners who skip a lot at the start.
- Energy fluency adapts to their tolerance.
- Manual controls always win during the session, and they also teach.

How it works:
- [x] When a radio starts, the model's profile for the current moment (time slot and weekday or weekend, falling back to the slot and then overall) becomes a `RadioBrainPlan`. It is fetched while the pool is built, so it adds no wait.
- [x] **Discovery:** the value the listener keeps choosing wins; otherwise the lean (Familiar or Explore; neutral changes nothing). **Variety:** only from the listener's habit. The Energy habit is not applied yet.
- [x] **Opening:** normal is 5 safe songs rotating among the best 3; "safer" makes it 7; "very safe" 8, rotating among the best 2.
- [x] **Fluency:** the largest jump between two songs drops from 0.25 to the listener's tolerance (0.2 or 0.15).
- [x] If the listener touches a control while the radio is being built, their choice wins. The brain's choices are never recorded as control changes, so it never teaches itself.
- [x] Radio diagnostics show a "Brain:" line with what changed and why, or "no changes" when there isn't enough data.

## Phase B4: one engine and memory against repetition

Split in three steps, one push each:

### B4a: memory against repetition

**Status:** done (`BrainFatigueMemory`, `BrainFatigueStore`). In PR #85, CI green; waiting for QA on the iPhone.

- [x] Every shelf that recommends songs records what it offered today: Daily Discover, For you, Surprise me, radio and autoplay. Every song that plays, from anywhere, is recorded too.
- [x] A shelf doesn't offer what **another** shelf offered today, or what played today. Its own offers stay fresh for it, so rebuilding a shelf keeps it stable. Tired songs only come back to reach a minimum (10 for Daily Discover and Surprise me, 8 for For you), so a shelf never ends up empty.
- [x] The radio and autoplay don't drop them: they weigh ×0.7, so they play later rather than sooner.
- [x] Songs meet by id, and by folded title + first artist ("Tití Me Preguntó (Remix)" = "titi me pregunto"), so the same song from Spotify and YouTube counts once.
- [x] A new day starts fresh. Kept on the device for two days (Application Support/Brain/fatigue.json); "Forget radio memory" clears it.
- "Similar to this song" is left alone: the listener asked for it.

### B4b: blocks that really block

**Status:** done (`BrainBlocks`, `BrainBlockStore`). In PR #85, CI green; waiting for QA on the iPhone.

- [x] The player's ⋯ menu has **"Don't recommend this song"** and **"Don't recommend <artist>"** (music only). Tapping again undoes it ("Recommend … again").
- [x] A blocked artist is never recommended, **not even as a guest**: radio and autoplay pools, "Similar to this song", Daily Discover, For you (songs and artists), Surprise me and every Home shelf except the listener's own playlists.
- [x] A blocked song is blocked under all its keys (id, and folded title + first artist), so the same song from Spotify or YouTube is blocked too; undoing from either copy unblocks it.
- [x] Blocking while a radio plays re-picks the upcoming songs. The song playing now and the next one (it may be preloaded) stay.
- [x] Search, the library and the listener's playlists still show blocked music: the listener asked for those.
- [x] Blocks are the listener's decisions: "Forget radio memory" leaves them. Kept in Application Support/Brain/blocks.json. Brain diagnostics list them ("Never recommended").
- The list of everything blocked, with Undo, stays in B6.

### B4c: one engine

`Brain.recommend(objective:)`: the Radio v2 pool, generalized. `ForYouService`, `LocalDiscoveryService`, `DiscoveryService` and the Spotify Home become **sources** of the engine, not separate recommenders.

**Step 1 — status:** done (`Brain`, `BrainObjective`, `BrainRecommendPolicy`). In PR #85, CI green; waiting for QA on the iPhone.
- [x] A screen describes what it wants (`BrainObjective`: shelf, count, minimum, tuning, opening, excluded songs, recent artists). The engine builds a quick radio pool per seed in parallel and merges them: a song several seeds agree on keeps its closest ring and gains 0.05 per extra seed.
- [x] Same rules for every screen: blocks are law, the memory against repetition (fresh songs first, tired ones only to reach the minimum) and the radio's variety rules.
- [x] **"Similar to this song"** and **Daily Discover** use it. Daily Discover now picks from the three liked songs' pools together, so songs close to several of them rise and no artist repeats.

**Step 2 — status:** done (`BrainSource`). In PR #85; waiting for CI and QA on the iPhone.
- [x] The engine takes several **sources** (`BrainSource`): radio pools around seed songs, and ready-made lists in one ring with one vibe.
- [x] **Surprise me** asks the engine with two sources: the AI's picks (near ring, vibe 0.8, when an AI provider is configured) and stations around what's playing (or the listener's top and liked songs). A song both agree on rises. When fewer than 8 songs come out, songs by the listener's learned artists and genres join as a third source (anchor ring). The objective: 30 songs, at least 10.
- [x] **For you** (songs) asks the engine with the AI's picks: 15 songs, at least 8. Note: Daily Discover and For you are built but no screen shows them yet; B5 brings them to Home.
- [x] The Surprise me banner on Home ("Let the sky decide"…) is now translated in the five languages.

**Next step:**
- [ ] The Spotify Home and YouTube Music shelves become sources too.

## Phase B5: Home by objectives

| Section | Objective |
|---|---|
| For you now | One-tap radios for the time of day |
| Quick picks | Instant gratification, almost all familiar |
| Keep listening | Pure continuity, no algorithm |
| Forgotten favourites | What you loved and haven't played in months |
| Weekly discovery | Exploring with a safety net: one song per artist, each explained |
| New from your artists | Complete, chronological feed, no filler |

- Fewer, better sections; reorder or hide them; nothing plays by itself on open.

## Phase B6: control and explanations

- A **"Why?"** chip on every recommendation ("Because you liked X", "Listened together with X", "Your Friday vibe").
- A **Your sound** page: the model's conclusions in plain words, with "more of this", "less of this" and "remove".
- A list of blocked and hidden items, with Undo.
- **"This doesn't count"** in the playlist menu and for the session.

## Phase B7: measure and self-tune

- Local metrics: first-5 hit rate, early-skip rate, time to first like, session length, repeats across screens (goal: 0), block leaks (goal: 0) and diversity.
- With those metrics the brain tunes its own knobs, within the limits of B2.

## Later

Honest shuffle (no repeats until the whole list has played), search that forgives typos and ranks by taste, "Your Apollo" (stats all year), live-station suggestions for the moment, offline mixtape (once ApoloEngine is ready) and an AI-generated music filter if a provider exposes it.

## Closing rule for every phase

Small change → pure tests → push → CI IPA → QA on the iPhone → tick the phase.
