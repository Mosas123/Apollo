#!/usr/bin/env python3
"""Apply an explicitly reviewed, nonsecret provider scope to the unsigned app.

No network requests or implicit grants. Empty configuration removes all four
keys, including stale configuration from an incremental build product.
"""
import argparse
import os
import plistlib
import re
import tempfile
from pathlib import Path

METADATA = "ApolloApprovedDeezerMetadataRoutes"
FINITE = "ApolloApprovedAudioHosts"
DIRECT = "ApolloApprovedDirectAudioHosts"
OFFLINE = "ApolloApprovedOfflineAudioHosts"
KEYS = (METADATA, FINITE, DIRECT, OFFLINE)
ROUTES = set("""
searchTracks searchAlbums searchArtists searchPlaylists
trackDetail albumDetail artistDetail playlistDetail isrcLookup upcLookup
chartTracks chartAlbums chartArtists chartPlaylists genres genreDetail genreArtists
editorials editorialSelection editorialReleases editorialCharts artistTop artistAlbums
artistRelated artistPlaylists albumTracks playlistTracks
""".split())

def require(condition, message):
    if not condition:
        raise ValueError(message)

def valid_host(host):
    if not isinstance(host, str) or len(host) > 253 or host != host.lower():
        return False
    labels = host.split(".")
    return (len(labels) >= 2 and re.fullmatch(r"[a-z]{2,63}", labels[-1]) is not None
            and labels[-1] not in {"localhost","local","internal","invalid","test","example","onion"}
            and all(re.fullmatch(r"[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?", label)
                    for label in labels))

def validate(raw):
    require(isinstance(raw, dict) and set(raw) <= set(KEYS), "unexpected scope key")
    routes = raw.get(METADATA, [])
    require(isinstance(routes, list) and all(isinstance(r, str) for r in routes)
            and len(routes) == len(set(routes)) and set(routes) <= ROUTES,
            "invalid metadata route list")
    # A missing metadata restriction uses the fixed read-only client policy.
    # An explicitly empty restriction must survive and disable all routes.
    values = {METADATA: routes if METADATA in raw else None}
    for key in (FINITE, DIRECT, OFFLINE):
        sources = raw.get(key, {})
        require(isinstance(sources, dict) and len(sources) <= 10, "invalid source map")
        for name, hosts in sources.items():
            require(isinstance(name, str) and (name in ("apolloTube","jioSaavn")
                    or re.fullmatch(r"addon:[0-9a-f]{64}", name)), "invalid source identity")
            require(isinstance(hosts, list) and 1 <= len(hosts) <= 32
                    and all(valid_host(h) for h in hosts) and len(hosts) == len(set(hosts)),
                    "invalid exact host list")
        values[key] = sources
    for key in (DIRECT, OFFLINE):
        for name, hosts in values[key].items():
            require(set(hosts) <= set(values[FINITE].get(name, [])), "scope exceeds finite host approval")
    require(not values[FINITE] or METADATA not in raw or "trackDetail" in routes,
            "audio configured with a metadata restriction excluding trackDetail")
    return values

def apply_scope(app_plist, scope):
    with app_plist.open("rb") as fp:
        app = plistlib.load(fp)
    require(isinstance(app, dict), "invalid app plist")
    for key in KEYS:
        app.pop(key, None)
        if scope[key] or (key == METADATA and scope[key] is not None):
            app[key] = scope[key]
    fd, temp = tempfile.mkstemp(prefix=".apollo-scope-", dir=app_plist.parent)
    try:
        with os.fdopen(fd, "wb") as fp:
            plistlib.dump(app, fp, fmt=plistlib.FMT_BINARY)
        os.chmod(temp, app_plist.stat().st_mode & 0o777)
        os.replace(temp, app_plist)
    finally:
        if os.path.exists(temp):
            os.unlink(temp)

def self_test():
    valid = {METADATA:["trackDetail"], FINITE:{"apolloTube":["media.example.com"]},
             DIRECT:{"apolloTube":["media.example.com"]}}
    scope = validate(valid)
    for raw in (
        {"secret":"not a scope"},
        {METADATA:["unknown"]},
        {METADATA:["trackDetail"], FINITE:{"apolloTube":["*.example.com"]}},
        {METADATA:["trackDetail"], FINITE:{"apolloTube":["127.0.0.1"]}},
        {METADATA:["trackDetail"], FINITE:{"apolloTube":["media.example.com"]},
         DIRECT:{"apolloTube":["other.example.com"]}},
        {METADATA:[], FINITE:{"apolloTube":["media.example.com"]}},
    ):
        try:
            validate(raw)
        except ValueError:
            continue
        raise AssertionError("unsafe configuration accepted")
    with tempfile.TemporaryDirectory() as root:
        path = Path(root) / "Info.plist"
        path.write_bytes(plistlib.dumps({"CFBundleName":"Apollo", DIRECT:{"old":["stale.example.com"]}}))
        apply_scope(path, scope)
        actual = plistlib.loads(path.read_bytes())
        assert actual[DIRECT] == valid[DIRECT] and actual["CFBundleName"] == "Apollo"
        apply_scope(path, validate({FINITE:{"apolloTube":["media.example.com"]}}))
        actual = plistlib.loads(path.read_bytes())
        assert METADATA not in actual and FINITE in actual
        apply_scope(path, validate({METADATA:[]}))
        assert plistlib.loads(path.read_bytes())[METADATA] == []
        apply_scope(path, validate({}))
        assert plistlib.loads(path.read_bytes()) == {"CFBundleName":"Apollo"}
    print("APPROVED_SCOPE_CONFIG_PASS")

def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--scope", type=Path)
    parser.add_argument("--app-plist", type=Path)
    parser.add_argument("--self-test", action="store_true")
    args = parser.parse_args()
    if args.self_test:
        self_test()
        return
    raw = {}
    if args.scope is not None:
        require(args.scope.is_absolute(), "scope file must be an absolute path")
        with args.scope.open("rb") as fp:
            raw = plistlib.load(fp)
    scope = validate(raw)
    if args.app_plist is not None:
        apply_scope(args.app_plist, scope)
    print("APPROVED_SCOPE_CONFIG_VALIDATED" + (" (explicit input)" if args.scope else " (empty default)"))

if __name__ == "__main__":
    main()
