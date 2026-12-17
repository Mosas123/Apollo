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

    def test_selected_recording_evidence_shape(self):
        recordings = OBSERVED["recordings"]
        self.assertEqual(len({r["id"] for r in recordings}), len(recordings))
        self.assertEqual(len({r["isrc"] for r in recordings}), len(recordings))
        for recording in recordings:
            self.assertRegex(recording["isrc"], r"^[A-Z]{2}[A-Z0-9]{3}[0-9]{7}$")
            self.assertEqual(recording["albumID"], "124362732")
            self.assertGreater(recording["seconds"], 0)
            self.assertNotIn(recording["primaryArtistID"], recording.get("featuredArtistIDs", []))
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
