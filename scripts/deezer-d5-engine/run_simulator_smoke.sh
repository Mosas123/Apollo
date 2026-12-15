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
import json, pathlib, plistlib, re, subprocess, sys, time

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
    ]
    for extra, expected in cases:
        print(f"DEEZEER_SMOKE_CASE_START {expected.split()[0]}", flush=True)
        fresh_install(udid, bundle, app)
        container = pathlib.Path(sim("get_app_container", udid, bundle, "data").strip())
        marker = container / "tmp" / "deezer-owned-engine-smoke.txt"
        marker.unlink(missing_ok=True)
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
