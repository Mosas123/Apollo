#!/usr/bin/env python3
"""D0: opt-in, read-only Deezer public catalogue probe; no credentials/audio.
Default mode runs offline fixtures. Live mode: one sequential bounded sample per
endpoint, no retries, no pagination, no private endpoints. Python stdlib only.
"""
import argparse
import json
import time
import unittest
import urllib.error
import urllib.parse
import urllib.request

BASE = "https://api.deezer.com"
CAP = 2_000_000
TIMEOUT = 8
CASES = (
    ("tracks", "/search/track", {"q": "Travis Scott JACKBOYS", "limit": "5"}),
    ("albums", "/search/album", {"q": "JACKBOYS", "limit": "5"}),
    ("artists", "/search/artist", {"q": "Travis Scott", "limit": "5"}),
    ("playlists", "/search/playlist", {"q": "hip hop", "limit": "5"}),
    ("genres", "/genre", {}),
    ("charts", "/chart/0/tracks", {"limit": "5"}),
)

class ProbeError(Exception):
    pass

class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None

def parse_page(body):
    try:
        root = json.loads(body)
    except (ValueError, UnicodeError) as exc:
        raise ProbeError("invalid JSON") from exc
    if not isinstance(root, dict):
        raise ProbeError("invalid root")
    if "error" in root:
        error = root["error"]
        code = error.get("code") if isinstance(error, dict) else None
        raise ProbeError("API error code " + str(code))
    data = root.get("data")
    if not isinstance(data, list) or any(not isinstance(x, dict) for x in data):
        raise ProbeError("invalid data list")
    return data

def describe(rows):
    if not rows:
        return {"status": "empty", "count": 0}
    ids = [x.get("id") for x in rows]
    if any(type(i) is not int or i < 0 for i in ids):
        raise ProbeError("missing/invalid numeric ID")
    fields = sorted({k for x in rows for k in x})
    return {"status": "ok", "count": len(rows), "fields": fields,
            "unique_ids": len(set(ids))}

def live():
    opener = urllib.request.build_opener(NoRedirect())
    failed = False
    for label, path, query in CASES:
        start = time.monotonic()
        result = {"endpoint": label}
        try:
            url = BASE + path + ("?" + urllib.parse.urlencode(query) if query else "")
            request = urllib.request.Request(url, headers={
                "Accept": "application/json", "User-Agent": "Apollo-Deezer-Catalog-Probe/0.1"})
            with opener.open(request, timeout=TIMEOUT) as response:
                if response.status != 200:
                    raise ProbeError("HTTP " + str(response.status))
                if response.headers.get_content_type() != "application/json":
                    raise ProbeError("unexpected content type")
                body = response.read(CAP + 1)
                if len(body) > CAP:
                    raise ProbeError("response exceeds bound")
            result.update(describe(parse_page(body)))
        except (ProbeError, urllib.error.URLError, TimeoutError, OSError) as exc:
            failed = True
            result.update(status="error", error=str(exc))
        result["elapsed_ms"] = round((time.monotonic() - start) * 1000)
        print(json.dumps(result, sort_keys=True), flush=True)
        # Stop rather than retry if access is refused or the service fails.
        if failed:
            break
        time.sleep(0.5)
    return 1 if failed else 0

class Fixtures(unittest.TestCase):
    def test_success(self):
        self.assertEqual(describe(parse_page(b'{"data":[{"id":42,"title":"Song"}]}'))["status"], "ok")
    def test_empty(self):
        self.assertEqual(describe(parse_page(b'{"data":[]}'))["status"], "empty")
    def test_api_error_http_200(self):
        with self.assertRaises(ProbeError):
            parse_page(b'{"error":{"code":50,"message":"Application error"},"data":[]}')
    def test_bad_json(self):
        with self.assertRaises(ProbeError):
            parse_page(b'<html>')
    def test_bad_shape(self):
        with self.assertRaises(ProbeError):
            parse_page(b'{"data":{}}')
    def test_missing_id(self):
        with self.assertRaises(ProbeError):
            describe([{"title":"Song"}])
    def test_genre_zero_id(self):
        self.assertEqual(describe([{"id":0,"name":"All"}])["status"], "ok")

if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--live", action="store_true", help="make public read-only API requests")
    args = parser.parse_args()
    if args.live:
        raise SystemExit(live())
    unittest.main(argv=["deezer_catalog_probe"], verbosity=2)
