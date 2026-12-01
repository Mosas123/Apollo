import Foundation

/// Where the engine's candidates come from.
enum BrainSource: Sendable {
    /// A quick radio pool around each of these songs.
    case seeds([SongItem])
    /// A ready-made list (the AI's picks, songs by the listener's artists),
    /// all in one ring with one vibe.
    case songs([SongItem], ring: RadioRing, vibe: Double)
}

/// The one recommendation engine (B4c): the Radio v2 pool, generalized.
/// A screen describes what it wants (`BrainObjective`) and where to look
/// (`BrainSource`); the engine merges the candidates (songs several sources
/// agree on rise), and applies the same rules everywhere: blocks, the memory
/// against repetition and the radio's variety rules.
enum Brain {
    static func recommend(_ objective: BrainObjective, seeds: [SongItem], quick: Bool = true) async -> [SongItem] {
        await recommend(objective, sources: [.seeds(seeds)], quick: quick)
    }

    static func recommend(_ objective: BrainObjective, sources: [BrainSource], quick: Bool = true) async -> [SongItem] {
        var lists: [[RadioCandidate]] = []
        var known: [String: SongItem] = [:]
        var seeds: [SongItem] = []
        for source in sources {
            switch source {
            case .seeds(let songs):
                seeds += songs
            case .songs(let songs, let ring, let vibe):
                let entries = songs.map { (key: RadioKeys.key($0), artists: RadioKeys.artistKeys($0)) }
                lists.append(BrainRecommendPolicy.listCandidates(entries, ring: ring, vibe: vibe))
                for song in songs where known[RadioKeys.key(song)] == nil {
                    known[RadioKeys.key(song)] = song
                }
            }
        }
        for pool in await seedPools(seeds, quick: quick) {
            lists.append(pool.candidates)
            known.merge(pool.songs) { current, _ in current }
        }
        guard !lists.isEmpty else { return [] }
        let songs = known
        let candidates = BrainRecommendPolicy.merge(lists)

        let blocks = await MainActor.run { BrainBlockStore.shared.blocks }
        var tired: Set<String> = []
        if let shelf = objective.shelf {
            tired = await BrainFatigueStore.shared.tiredKeys(for: shelf)
        }

        var goal = objective
        goal.excluding.formUnion(seeds.map(RadioKeys.key))
        if goal.recentArtists.isEmpty {
            goal.recentArtists = seeds.map(RadioKeys.artistKeys)
        }
        let songKeys: (RadioCandidate) -> [String] = { candidate in
            songs[candidate.key].map(BrainFatigueStore.keys(for:)) ?? [candidate.key]
        }
        var generator = SystemRandomNumberGenerator()
        let picks = BrainRecommendPolicy.choose(
            from: candidates,
            objective: goal,
            isBlocked: { candidate in
                !blocks.isEmpty && blocks.blocks(artistKeys: candidate.artistKeys, songKeys: songKeys(candidate))
            },
            isTired: { candidate in
                !tired.isEmpty && songKeys(candidate).contains { tired.contains($0) }
            },
            using: &generator
        )
        let result = picks.compactMap { songs[$0.key] }
        if let shelf = objective.shelf {
            await BrainFatigueStore.shared.record(result, shelf: shelf)
        }
        return result
    }

    /// One quick radio pool per seed, built in parallel.
    private static func seedPools(_ seeds: [SongItem], quick: Bool) async -> [RadioPool] {
        guard !seeds.isEmpty else { return [] }
        let allowExplicit = !ExplicitContentPolicy.hidesExplicit
        return await withTaskGroup(of: (Int, RadioPool).self) { group in
            for (index, seed) in seeds.enumerated() {
                group.addTask {
                    (index, await RadioPoolBuilder(seed: seed, allowExplicit: allowExplicit).build(quick: quick))
                }
            }
            var pools: [(Int, RadioPool)] = []
            for await pool in group {
                pools.append(pool)
            }
            // Seed order, so the first seed's songs lead when scores tie.
            return pools.sorted { $0.0 < $1.0 }.map(\.1)
        }
    }
}
