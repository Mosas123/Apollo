"""Read-only metadata evidence. Never use provider-supplied continuation URLs."""
import json
import time
import urllib.parse
import urllib.request
import urllib.error

BASE = "https://api.deezer.com"
MAX_REQUESTS = 15
used = 0


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, req, fp, code, msg, headers, newurl):
        return None


opener = urllib.request.build_opener(NoRedirect())


def fetch(path, **params):
    global used
    if used >= MAX_REQUESTS:
        print("R4_PROBE budget exhausted")
        return None
    used += 1
    if used > 1:
        time.sleep(1.1)
    url = BASE + path + ("?" + urllib.parse.urlencode(params) if params else "")
    try:
        request = urllib.request.Request(url, headers={
            "User-Agent": "Apollo metadata validation (com.cl0udly.Apollo)",
            "Accept": "application/json",
        })
        with opener.open(request, timeout=8) as response:
            data = response.read(2_000_001)
        if len(data) > 2_000_000:
            raise ValueError("response too large")
        root = json.loads(data)
        if not isinstance(root, dict) or "error" in root:
            err = root.get("error") if isinstance(root, dict) else None
            code = err.get("code") if isinstance(err, dict) else None
            print("R4_PROBE unavailable", path, "API error", code if type(code) is int else "unknown")
            return None
        return root
    except (OSError, ValueError, urllib.error.URLError):
        print("R4_PROBE unavailable", path, "transport or invalid response")
        return None


def ident(row):
    raw = row.get("id") if isinstance(row, dict) else None
    return raw if type(raw) is int and 0 < raw < 2**63 else None


def rows(root):
    return [r for r in (root or {}).get("data", []) if isinstance(r, dict)]


def artist(row):
    if not isinstance(row, dict):
        return None
    return {"id": ident(row), "name": row.get("name"), "role": row.get("role")}


def release(row):
    return {"id": ident(row), "title": row.get("title"), "record_type": row.get("record_type"),
            "release_date": row.get("release_date"), "artist": artist(row.get("artist"))}


def emit(label, value):
    print(label, json.dumps(value, ensure_ascii=True, separators=(",", ":")))


def main():
    ids = set()
    search = fetch("/search/artist", q="JACKBOYS", limit=20)
    exact = [r for r in rows(search) if str(r.get("name", "")).strip().casefold() == "jackboys"]
    emit("R4_ARTIST_SEARCH", [artist(r) for r in exact])
    ids.update(ident(r) for r in exact if ident(r))
    found = {}
    for query in ("JACKBOYS", "JACKBOYS 2"):
        page = fetch("/search/album", q=query, limit=20)
        candidates = [r for r in rows(page) if str(r.get("title", "")).strip().casefold() in ("jackboys", "jackboys 2")]
        emit("R4_ALBUM_SEARCH", {"query": query, "rows": [release(r) for r in candidates]})
        for row in candidates:
            if ident(row):
                found[ident(row)] = row
    by_title = {}
    for key, row in found.items():
        by_title.setdefault(str(row.get("title", "")).casefold().strip(), []).append(key)
    selected = [key for group in by_title.values() for key in group[:2]]
    for key in selected[:4]:
        detail = fetch("/album/" + str(key))
        if detail is None or ident(detail) != key:
            continue
        credits = [artist(r) for r in (detail.get("contributors") or []) if isinstance(r, dict)]
        emit("R4_ALBUM_DETAIL", {"release": release(detail), "contributors": credits,
                                 "track_count": detail.get("nb_tracks")})
        primary = artist(detail.get("artist"))
        if primary and primary["id"]:
            ids.add(primary["id"])
        ids.update(r["id"] for r in credits if r["id"] and str(r["name"]).strip().casefold() == "jackboys")
    for key in sorted(ids)[:4]:
        detail = fetch("/artist/" + str(key))
        if detail and ident(detail) == key:
            emit("R4_ARTIST_DETAIL", {"id": key, "name": detail.get("name"), "nb_album": detail.get("nb_album")})
        page = fetch("/artist/" + str(key) + "/albums", index=0, limit=50)
        if page is not None:
            emit("R4_DISCOGRAPHY", {"artist_id": key, "total": page.get("total"),
                                    "returned": len(rows(page)), "rows": [release(r) for r in rows(page)]})
            if isinstance(page.get("total"), int) and page["total"] > len(rows(page)) and len(rows(page)) > 0:
                more = fetch("/artist/" + str(key) + "/albums", index=len(rows(page)), limit=50)
                if more is not None:
                    emit("R4_DISCOGRAPHY_NEXT", {"artist_id": key, "total": more.get("total"),
                                                 "rows": [release(r) for r in rows(more)]})
    print("R4_PROBE_COMPLETE requests=" + str(used) + " (missing responses are inconclusive)")


if __name__ == "__main__":
    main()
