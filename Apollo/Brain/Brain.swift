import Foundation

/// The one recommendation engine (B4c): the Radio v2 pool, generalized.
/// A screen describes what it wants (`BrainObjective`); the engine builds
/// candidates from its sources, merges them (songs several sources agree
/// on rise), and applies the same rules everywhere: blocks, the memory
/// against repetition and the radio's variety rules.
///
/// Sources today: radio pools from seed songs. Next: the AI picks, the
/// listener's taste and the Spotify Home become sources too.
enum Brain {
    static func recommend(_ objective: BrainObjective, seeds: [SongItem], quick: Bool = true) async -> [SongItem] {
        guard !seeds.isEmpty else { return [] }
        let pools = await seedPools(seeds, quick: quick)
        var merged: [String: SongItem] = [:]
        for pool in pools {
            merged.merge(pool.songs) { current, _ in current }
        }
        let songs = merged
        let candidates = BrainRecommendPolicy.merge(pools.map(\.candidates))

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
