"""Targeted read-only evidence for R4/R5. Public metadata only."""
import jackboys_discography_probe as probe

JACKBOYS = [841897042, 841897052, 841897062, 841897072, 841897092, 841897102, 841897112]
SALSA = [64501104, 686071602, 686087472, 13192526, 686087482, 687809822, 429988262]


def credits(root):
    return [probe.artist(r) for r in (root.get("contributors") or []) if isinstance(r, dict)]


def track(row):
    countries = row.get("available_countries")
    album = row.get("album")
    return {
        "id": probe.ident(row), "title": row.get("title"), "title_version": row.get("title_version"),
        "duration": row.get("duration"), "isrc": row.get("isrc"), "explicit_lyrics": row.get("explicit_lyrics"),
        "readable": row.get("readable"), "artist": probe.artist(row.get("artist")),
        "contributors": credits(row), "album": probe.release(album) if isinstance(album, dict) else None,
        "countries_count": len(countries) if isinstance(countries, list) else None,
        "us_listed": "US" in countries if isinstance(countries, list) else None,
    }


def main():
    probe.MAX_REQUESTS = 23
    release_ids = {124362732}  # MusicBrainz release URL, not assumed available.
    artist_ids = {81764332}
    for key in JACKBOYS + SALSA:
        root = probe.fetch("/track/" + str(key))
        if root is None or probe.ident(root) != key:
            probe.emit("R5_TRACK_INCONCLUSIVE", {"id": key})
            continue
        probe.emit("R5_TRACK_DETAIL", track(root))
        if key in JACKBOYS:
            album_id = probe.ident(root.get("album"))
            if album_id:
                release_ids.add(album_id)
    for key in sorted(release_ids)[:4]:
        root = probe.fetch("/album/" + str(key))
        if root is None or probe.ident(root) != key:
            probe.emit("R4_EXACT_RELEASE_INCONCLUSIVE", {"id": key})
            continue
        cs = credits(root)
        probe.emit("R4_EXACT_RELEASE", {
            "release": probe.release(root), "contributors": cs,
            "track_count": root.get("nb_tracks"), "available": root.get("available"),
            "track_ids": [probe.ident(r) for r in probe.rows(root.get("tracks"))],
        })
        primary = probe.artist(root.get("artist"))
        if primary and primary["id"]:
            artist_ids.add(primary["id"])
        artist_ids.update(c["id"] for c in cs if c["id"] and str(c["name"]).strip().casefold() == "jackboys")
    for key in sorted(artist_ids)[:3]:
        root = probe.fetch("/artist/" + str(key) + "/albums", index=0, limit=50)
        if root is not None:
            rows = probe.rows(root)
            probe.emit("R4_EXACT_ARTIST_MEMBERSHIP", {
                "artist_id": key, "total": root.get("total"), "returned": len(rows),
                "release_ids_observed": [probe.ident(r) for r in rows if probe.ident(r) in release_ids],
                "candidate_titles": [probe.release(r) for r in rows if "jackboys" in str(r.get("title", "")).casefold()],
            })
    print("R4_R5_EXACT_PROBE_COMPLETE requests=" + str(probe.used) + " (missing responses are inconclusive)")


if __name__ == "__main__":
    main()
