#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/../.."
test "$(uname -m)" = arm64
test "${APOLLO_COMPILE_ONLY:-0}" = 1
test ! -e build/Apollo.ipa

# Reuse the existing build preparation without modifying the tracked
# device build script, packaging, pinned dependencies or Xcode settings.
scratch="$(mktemp "$PWD/.deezer-simulator-build.XXXXXX")"
trap 'rm -f "$scratch"' EXIT
python3 - "$scratch" <<'PY'
from pathlib import Path
import sys
source = Path("build_ipa.sh").read_text()
pairs = [
    ("-destination 'generic/platform=iOS' \\", "-destination 'generic/platform=iOS Simulator' ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \\"),
    ("Build/Products/Release-iphoneos/", "Build/Products/Release-iphonesimulator/"),
]
for before, after in pairs:
    assert source.count(before) == 1, f"Unexpected build contract: {before}"
    source = source.replace(before, after)
Path(sys.argv[1]).write_text(source)
PY
bash "$scratch" 2>&1 | tee "$RUNNER_TEMP/deezer-simulator-build.log"
grep -F APOLLO_INTEGRATION_COMPILE_PASS "$RUNNER_TEMP/deezer-simulator-build.log"
app=/Volumes/ApolloBuild/DerivedDataApp/Build/Products/Release-iphonesimulator/Apollo.app
test -d "$app"
test ! -e build/Apollo.ipa

python3 - "$app" <<'PY'
import base64, hashlib, json, pathlib, plistlib, re, subprocess, sys, time, zlib

def sim(*args, timeout=45):
    print("SIMCTL", args[0], flush=True)
    return subprocess.check_output(["xcrun", "simctl", *args], text=True, timeout=timeout)

def cleanup(*args, timeout=30):
    # Cleanup must never mask the original infrastructure or smoke failure.
    try:
        subprocess.run(["xcrun", "simctl", *args], timeout=timeout, check=False)
    except (subprocess.TimeoutExpired, OSError) as exc:
        print(f"SIMCTL_CLEANUP_WARNING {args[0]}: {type(exc).__name__}", flush=True)

def fresh_install(udid, bundle, app):
    # Do not terminate an app that has not been installed/launched yet.
    # Uninstall only if present, and require success before reinstalling.
    raw = sim("listapps", udid, timeout=90)
    if bundle in raw:
        sim("uninstall", udid, bundle, timeout=90)
        assert bundle not in sim("listapps", udid, timeout=90), "Stale app sandbox"
    sim("install", udid, str(app), timeout=120)

app = pathlib.Path(sys.argv[1])
with (app / "Info.plist").open("rb") as f:
    bundle = plistlib.load(f)["CFBundleIdentifier"]
assert bundle == "com.cl0udly.Apollo", bundle
data = json.loads(sim("list", "devices", "available", "-j"))
devices = []
for runtime, rows in data["devices"].items():
    match = re.search(r"\.iOS-(\d+)-(\d+)(?:-(\d+))?$", runtime)
    if not match:
        continue
    version = tuple(int(n or 0) for n in match.groups())
    if version < (26, 2, 0):
        continue
    for row in rows:
        if row.get("isAvailable") and row["name"].startswith("iPhone"):
            devices.append((version, row["state"] == "Booted", row["name"], row["udid"]))
assert devices, "No available compatible iPhone simulator (iOS >= 26.2)"
version, booted, name, udid = max(devices)
print(f"DEEZEER_SIMULATOR_TARGET {name} iOS={version}", flush=True)
try:
    if not booted:
        sim("boot", udid, timeout=90)
    sim("bootstatus", udid, "-b", timeout=180)
    # CI simulator only. Give each launch a fresh app sandbox so the
    # real queue cannot inherit a previous run's settings or history.
    cases = [
        ([], "DEEZER_OWNED_ENGINE_SMOKE_PASS canonical_identity=1 clock_advanced=1 duration_verified=1"),
        (["--deezer-main-queue-smoke"], "DEEZER_MAIN_QUEUE_SMOKE_PASS canonical_identity=1 clock_advanced=1 pause_resume=1 next_previous=1 repeated_position=1 synthetic_sources=3 typed_sources=3 disk_staging=1"),
        (["--deezer-local-opus-smoke"], "DEEZER_LOCAL_OPUS_SMOKE_PASS webm=1 ogg=1 libavcodec=1 clock_advanced=1 duration_verified=1"),
    ]
    for extra, expected in cases:
        print(f"DEEZEER_SMOKE_CASE_START {expected.split()[0]}", flush=True)
        fresh_install(udid, bundle, app)
        container = pathlib.Path(sim("get_app_container", udid, bundle, "data").strip())
        marker = container / "tmp" / "deezer-owned-engine-smoke.txt"
        marker.unlink(missing_ok=True)
        if "--deezer-local-opus-smoke" in extra:
            # Original 3s mono silence, FFmpeg/libopus 48 kHz at 6 kb/s.
            # Compressed fixture bytes avoid a new runner tool dependency.
            fixtures = {
                "ogg": ("820c9271120f1a7a895b9f0eb2e979b20b9ce21c2bfb6d5ba736ea7e16c65ca6",
                        "eNrzT08PZmBigIKzHLkyIPrtpVh1RmH/gtJij9TEFEZGC8aG3WAF/iDlDMjKGYF0JPfeT4y2IOUhienFPEARn8SyNDNDPXM9QwNjkApZIE7NS85PSS2yBcolA+UMLYGShgo5mUn5QI0Qg6G2gA0GOSrDWeipETsbqYCD+5m18uoEDo41m/mOjZL4SWiUljPCQ54ZFPJtK5YbsZEe8qOBSmLANxgxwQOeBUg7uO0WGg142gc8yw5jRMCzAulPGYHLGaHhCADU3Y7F"),
                "webm": ("ca4edc39b487a70f367d7f96ff0d0690e4a5008d05482f6dafee6a15bbaa3d24",
                         "eNq11t1LU2EcwPFzzHPOc86hF4OioiiLLgqSjejFInBro4TmqqkRFKXTRpS9sFZ0EexxU1caIdJFVNgcEZVJYhY1AqUX7KKLLkq6COmiNyjohYiopDMt9u0P6GGD74/znLOH8bk4s/wjmU5vs1S935zvZ1no/SKFtzF5pL62wdvijE2yYEYoHlGV3BKjRYGzh+4Esq2hq8lp5Zd3hbplenyaXtmzx5meBbJtzjS18l4k1N2olo2Ps0NZ52KjePt+/DnKVuV/rdypri8e7k1M9pYF4m0bag7vWu4uWVHidi3d4vln9B1PlV2Kj92UO/yrnj9n2zYs1eiDVLVnpL2obeTHOanM7z+XiO2rS0mludmzI7ixKlR9JREuuVCdTRbev6EkZMHL9k6p9qfK3hwYe0RtnZwS7uoIHohF19fX1KnqSjWeHbuS+2N+RqOd4YF4ZOiMP9Pir1gb9Pk3+1r+OVs0OhweaA3nTxEZ6uLm087msLPZXersds/bu7t2v/NbkaG0P5PyVW32VJYHK3wtHS7XqtxnaYnLtdI1tpS5a2/G1hW/kUqmVSpKXNivVy+4ujNzQirT4kJ09016mOtF6DXoTeh69FH0SXQa3Y9+hH6B/pRvVUPPRC9Be9BV6N3oY+h29EX0bfRj9Ev013wXmOg5aDfaj96KbkBL9Gn0ZfRd9BP0K/T3fE+YiC5GL0OXo7ejD6Kb0GfQ19CD6Kfod+hf+S4sQi9El6ID6Bp0DH0cfR7di36Afo7+kG9NRcO/Bv8a/Gvwr8G/Bv8a/Gvwr8G/Bv8a/Gvwr8O/Dv86/Ovwr8O/Dv86/Ovwr8O/Dv86/Ovwr8O/Af8G/Bvwb8C/Af8G/Bvwb8C/Af8G/Bvwb8C/Af8C/gX8C/gX8C/gX8C/gH8B/wL+BfwL+BfwL+DfhH8T/k34N+HfhH8T/k34N+HfhH8T/k34N+Hfgn8L/i34t+Dfgn8L/i34t+Dfgn8L/i34t+Dfgn8b/m34t+Hfhn8b/m34t+Hfhn/7r/8LHWlnuq2MT7GupPJ4dGfujaU9e6pPKrdOOG9GnxrVwY9ywm8NNJWI"),
            }
            for ext, (digest, encoded) in fixtures.items():
                payload = zlib.decompress(base64.b64decode(encoded))
                assert hashlib.sha256(payload).hexdigest() == digest, ext
                (container / "tmp" / f"deezer-original-opus-fixture.{ext}").write_bytes(payload)
        sim("launch", udid, bundle, "--deezer-owned-audio-smoke", *extra, timeout=60)
        deadline = time.monotonic() + 60
        while time.monotonic() < deadline:
            if marker.is_file():
                result = marker.read_text().strip()
                print(result, flush=True)
                assert result == expected, result
                break
            time.sleep(0.5)
        else:
            raise RuntimeError(f"Simulator smoke produced no fresh result: {extra}")
finally:
    cleanup("terminate", udid, bundle)
    if not booted:
        cleanup("shutdown", udid, timeout=60)
PY
test ! -e build/Apollo.ipa
echo 'DEEZER_SIMULATOR_SMOKE_PASS no IPA'
