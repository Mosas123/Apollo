#!/usr/bin/env python3
"""M0 fixture integrity checks only; not a production matcher or semantic regression."""
import json
import unittest
import uuid
from pathlib import Path

FIXTURE = json.loads((Path(__file__).parent / "fixtures.json").read_text(encoding="utf-8"))
OBSERVED = FIXTURE["observed"]
CASES = {case["id"]: case for case in FIXTURE["cases"]}


class BaselineFixtureTests(unittest.TestCase):
    def test_provenance(self):
        self.assertEqual(FIXTURE["schema"], 1)
        self.assertRegex(FIXTURE["source"]["baseline"], r"^[0-9a-f]{40}$")
        self.assertEqual(len(set(FIXTURE["source"]["captures"])), 2)
        uuid.UUID(OBSERVED["musicBrainzArtistMBID"])
        self.assertRegex(OBSERVED["apple2019CollectionID"], r"^[0-9]+$")

    def test_artist_ids_are_distinct_despite_normalized_name(self):
        artists = OBSERVED["artists"]
        self.assertEqual(len({a["id"] for a in artists}), 2)
        self.assertEqual(len({a["name"].casefold() for a in artists}), 1)
        self.assertEqual(CASES["A01"]["expected"], "unknown")

    def test_release_ids_and_track_counts(self):
        releases = OBSERVED["releases"]
        self.assertEqual(len({r["id"] for r in releases}), len(releases))
        editions = [r for r in releases if r["title"] == "JACKBOYS 2"]
        self.assertEqual(sorted(r["trackCount"] for r in editions), [17, 18])
        self.assertEqual(next(r for r in releases if r["id"] == "124362732")["trackCount"], 7)
        self.assertEqual(CASES["R01"]["expected"], "preserve-separate")

    def test_negative_control_release_and_artist_are_distinct(self):
        other = next(r for r in OBSERVED["releases"] if r.get("artist") == "spiderboyjay")
        self.assertEqual(other["id"], "991511541")
        self.assertEqual(other["artistID"], "372565261")
        self.assertNotEqual(other["id"], other["artistID"])

    def test_m2_group_evidence_does_not_prove_edition(self):
        proof = FIXTURE["m2Evidence"]
        uuid.UUID(proof["group2019"]["id"])
        uuid.UUID(proof["group2025"]["id"])
        self.assertNotEqual(proof["group2019"]["id"], proof["group2025"]["id"])
        rows = proof["group2025"]["observations"]
        for row in rows:
            uuid.UUID(row["mbReleaseID"])
        self.assertEqual(rows[0]["barcode"], rows[1]["barcode"])
        self.assertNotEqual(rows[0]["mbReleaseID"], rows[1]["mbReleaseID"])
        self.assertEqual(rows[0]["linkedDeezerID"], "787248701")
        self.assertEqual(rows[2]["candidateDeezerID"], "947476781")
        self.assertNotIn("linkedDeezerID", rows[2])
        self.assertEqual(rows[3]["linkedDeezerID"], "789878991")
        self.assertEqual(CASES["R01"]["expected"], "preserve-separate")

    def test_m2_native_capture_exact_ids_upcs_and_track_inventory(self):
        capture = FIXTURE["m2Evidence"]["nativeCapture"]
        self.assertRegex(capture["commit"], r"^[0-9a-f]{40}$")
        native = {r["id"]: r for r in capture["releases"]}
        self.assertEqual(set(native), {124362732, 787248701, 947476781, 991511541})
        for row in native.values():
            self.assertTrue(row["trackListComplete"])
            self.assertEqual(row["trackCount"], len(row["tracks"]))
            self.assertEqual(row["returnedTrackCount"], len(row["tracks"]))
            self.assertEqual(len({track["id"] for track in row["tracks"]}), row["trackCount"])
            self.assertTrue(all(track["albumID"] == row["id"] for track in row["tracks"]))
            self.assertTrue(all("isrc" not in track for track in row["tracks"]))
            self.assertRegex(row["upc"], r"^[0-9]{12}$")
        self.assertEqual(native[124362732]["upc"], "886448209393")
        self.assertEqual(native[991511541]["upc"], "827425613499")
        self.assertEqual(native[991511541]["artistID"], 372565261)
        self.assertNotEqual(native[124362732]["artistID"], native[787248701]["artistID"])
        matrix = FIXTURE["m2Evidence"]["group2025"]["observations"]
        self.assertEqual(native[787248701]["upc"], matrix[0]["barcode"])
        self.assertEqual(native[947476781]["upc"], matrix[2]["barcode"])
        self.assertNotEqual(native[787248701]["upc"], native[947476781]["upc"])
        self.assertNotIn("linkedDeezerID", matrix[2])

    def test_m2_distinct_editions_preserve_all_native_tracks(self):
        native = {r["id"]: r for r in FIXTURE["m2Evidence"]["nativeCapture"]["releases"]}
        left, right = native[787248701], native[947476781]
        self.assertEqual(left["artistID"], right["artistID"])
        self.assertEqual((left["trackCount"], right["trackCount"]), (17, 18))
        def signature(track):
            return tuple(track.get(key) for key in ("title", "artistID", "duration", "explicitLyrics", "titleVersion"))
        self.assertEqual([signature(x) for x in left["tracks"]], [signature(x) for x in right["tracks"][:17]])
        self.assertFalse({x["id"] for x in left["tracks"]} & {x["id"] for x in right["tracks"]})
        self.assertEqual(right["tracks"][-1]["title"], "DA WIZARD")
        self.assertEqual(right["tracks"][-1]["id"], 3921591601)
        self.assertEqual(CASES["R01"]["expected"], "preserve-separate")

    def test_m2_apple_capture_inventory_and_unknowns(self):
        capture = FIXTURE["m2Evidence"]["appleCapture"]
        self.assertEqual(capture["country"], "US")
        self.assertRegex(capture["commit"], r"^[0-9a-f]{40}$")
        by_upc = {r["queriedUPC"]: r for r in capture["releases"]}
        self.assertEqual(set(by_upc), {"0886448209393", "0827425613499"})
        self.assertEqual(set(capture["unknownUPCs"]), {"196873402772", "196874255995"})
        old = by_upc["0886448209393"]
        self.assertEqual((old["collectionID"], old["artistID"], len(old["tracks"])),
                         (1492785997, 1492785998, 7))
        negative = by_upc["0827425613499"]
        self.assertEqual((negative["collectionID"], negative["artistID"], len(negative["tracks"])),
                         (6773337779, 1876361215, 1))
        self.assertEqual(negative["artist"], "spiderboyjay")
        self.assertNotEqual(old["artistID"], negative["artistID"])
        for row in by_upc.values():
            self.assertEqual([t["position"] for t in row["tracks"]], list(range(1, len(row["tracks"]) + 1)))
            self.assertEqual(len({t["id"] for t in row["tracks"]}), len(row["tracks"]))

    def test_m2_apple_2019_descriptive_comparison_not_alias(self):
        native = next(r for r in FIXTURE["m2Evidence"]["nativeCapture"]["releases"] if r["id"] == 124362732)
        apple = next(r for r in FIXTURE["m2Evidence"]["appleCapture"]["releases"] if r["collectionID"] == 1492785997)
        self.assertEqual(apple["artist"], "JACKBOYS & Travis Scott")
        self.assertEqual(len(native["tracks"]), len(apple["tracks"]))
        pairs = list(zip(native["tracks"], apple["tracks"]))
        self.assertEqual(max(abs(a["duration"] * 1000 - b["durationMS"]) for a, b in pairs), 874)
        self.assertEqual(sum(a["title"].casefold() == b["title"].casefold() for a, b in pairs), 6)
        self.assertTrue(all(a["explicitLyrics"] and b["explicitness"] == "explicit" for a, b in pairs))
        self.assertNotEqual(native["tracks"][0]["title"], apple["tracks"][0]["title"])
        self.assertEqual(CASES["R02"]["expected"], "preserve-separate")

    def test_selected_recording_evidence_shape(self):
        recordings = OBSERVED["recordings"]
        self.assertEqual(len({r["id"] for r in recordings}), len(recordings))
        self.assertEqual(len({r["isrc"] for r in recordings}), len(recordings))
        for recording in recordings:
            self.assertRegex(recording["isrc"], r"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$")
            self.assertEqual(recording["albumID"], "124362732")
            self.assertGreater(recording["seconds"], 0)
            self.assertIn(recording["primaryArtistID"], recording["mainArtistIDs"])
            self.assertFalse(set(recording["mainArtistIDs"]) & set(recording["featuredArtistIDs"]))
        gang = next(r for r in recordings if r["id"] == "841897062")
        self.assertEqual(gang["mainArtistIDs"], ["249619382", "13200787"])
        self.assertEqual(gang["featuredArtistIDs"], [])
        self.assertEqual(next(r for r in recordings if r["id"] == "841897052")["seconds"], 46)
        self.assertNotEqual(recordings[0]["primaryArtistID"], recordings[2]["primaryArtistID"])

    def test_m1_relationship_transcription(self):
        proof = FIXTURE["m1Evidence"]
        artist = proof["artist"]
        old = proof["oldRecording"]
        capture = next(r for r in OBSERVED["recordings"] if r["id"] == old["deezerTrackID"])
        self.assertEqual(old["deezerArtistIDs"], [capture["primaryArtistID"]])
        self.assertEqual(old["deezerReleaseID"], capture["albumID"])
        self.assertEqual(old["isrc"], capture["isrc"])
        self.assertEqual(old["deezerDurationMS"], capture["seconds"] * 1000)
        self.assertEqual(old["musicBrainzRecordingArtistIDs"], [artist["musicBrainzID"]])
        self.assertIn(artist["musicBrainzID"], old["musicBrainzReleaseArtistIDs"])
        self.assertEqual(artist["directDeezerArtistURL"], "https://www.deezer.com/artist/81764332")
        self.assertEqual(old["musicBrainzReleaseDeezerURL"], "https://www.deezer.com/album/" + capture["albumID"])
        self.assertTrue(old["uniqueRecordingAtCapture"])
        self.assertLessEqual(abs(old["musicBrainzDurationMS"] - old["deezerDurationMS"]), 3000)
        self.assertEqual(old["musicBrainzRecordingTitle"], capture["title"])
        self.assertNotEqual(old["releaseTrackTitle"], old["musicBrainzRecordingTitle"])
        uuid.UUID(old["musicBrainzRecordingID"])
        uuid.UUID(old["musicBrainzReleaseID"])
        self.assertIn(OBSERVED["apple2019CollectionID"], proof["appleCorroboration"]["collections"])

    def test_case_matrix_contract(self):
        self.assertEqual(len(CASES), len(FIXTURE["cases"]))
        self.assertEqual(set(CASES), {
            "A01", "A02", "A03", "A04", "A05",
            "R01", "R02", "R03", "R04",
            "T01", "T02", "T03", "T04", "T05",
            "C01", "C02", "C03",
        })
        allowed = {"unknown", "accept", "reject", "preserve-separate",
                   "group-preserve-editions", "no-negative-cache-on-error",
                   "coalesce", "distinct-cache-keys"}
        for case in CASES.values():
            self.assertIn(case["phase"], {"M1", "M2", "M3", "M4"})
            self.assertIn(case["kind"], {"observed", "synthetic"})
            self.assertTrue(case["input"])
            self.assertIn(case["expected"], allowed)
        self.assertEqual(CASES["A03"]["expected"], "reject")
        self.assertEqual(CASES["A05"]["expected"], "unknown")
        self.assertEqual(CASES["C01"]["expected"], "no-negative-cache-on-error")


if __name__ == "__main__":
    unittest.main(verbosity=2)
