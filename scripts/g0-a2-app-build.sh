#!/bin/bash
# Disposable G0 experiment. No IPA, signing, release or installation.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
APP_SHA=8ffa525a0f3fdada1012ccc86ffa5f9f2ca251d8
ENGINE_SHA=ddfec6bc22baf72d85b22540cd55801546825f3e
LEGACY_SHA=c12701ebf9b51fab0940948dd630c22f041fcfe9
A2_SHA=1888b40e32b236b471a87d82595c14e7a9c96287
KIT_SHA=9f04bf1e3c97def70b98e198cb80a57b43ef5b45
PBX=Apollo.xcodeproj/project.pbxproj
LOCK=Apollo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
ENGINE="$ROOT/build/ApoloEngine"
REPORT="$ROOT/build/g0-a2-report"
VOL=/Volumes/ApolloBuild
export FFMPEG_KIT_TAG=v9.0.2
mkdir -p "$REPORT"
test "$(git rev-parse HEAD^{} )" = "$GITHUB_SHA"
git diff --exit-code "$APP_SHA" HEAD -- Apollo ApolloTube "$PBX" "$LOCK" build_ipa.sh
test "$(git hash-object "$PBX")" = 21a31ea9608fabc7a6d035cba8808e1256a8f719
test "$(git hash-object build_ipa.sh)" = 005a0213e555c996dbc1c32d68bdf65446e2bc9f
test "$(git hash-object "$LOCK")" = a383e2cc6097f1ce9c842edeba648b03ee1f6c4f
cp "$LOCK" "$REPORT/original-lock.json"
xcodebuild -version > "$REPORT/toolchain.txt"
printf 'apollo=%s\nengine=%s\nlegacy=%s\na2=%s\nkit=%s\n' "$APP_SHA" "$ENGINE_SHA" "$LEGACY_SHA" "$A2_SHA" "$KIT_SHA" > "$REPORT/pins.txt"
# Reuse the production preparation prefix only; never execute its archive/sanitize/zip tail.
python3 - <<'PY'
from pathlib import Path
s = Path('build_ipa.sh').read_text()
marker = '\ncd "$BUILD_DIR"\n\nXCODEBUILD_ACTION='
assert s.count(marker) == 1
prefix = s.split(marker)[0]
assert 'sanitize_framework_binaries "$OUTPUT_APP_PATH"' not in prefix
assert 'zip -vr' not in prefix
Path('.g0-prepare.sh').write_text(prefix + '\n')
PY
# One kit checkout/build for both arms, no mutable cache or tag fallback.
test ! -e build/ffmpeg-kit-next
test ! -e build/ffmpeg-kit-xcframeworks
git init -q build/ffmpeg-kit-next
git -C build/ffmpeg-kit-next remote add origin https://github.com/arthenica/ffmpeg-kit-next.git
git -C build/ffmpeg-kit-next fetch --depth=1 origin refs/tags/v9.0.2
git -C build/ffmpeg-kit-next checkout --detach FETCH_HEAD
test "$(git -C build/ffmpeg-kit-next rev-parse HEAD)" = "$KIT_SHA"
bash .g0-prepare.sh
test "$(git -C build/ffmpeg-kit-next rev-parse HEAD)" = "$KIT_SHA"
test ! -e build/Apollo.ipa
# Local package override in both arms, so the Engine source commit is identical.
git init -q "$ENGINE"
git -C "$ENGINE" remote add origin https://github.com/Mosas123/ApoloEngine.git
git -C "$ENGINE" fetch --depth=1 origin "$ENGINE_SHA"
git -C "$ENGINE" checkout --detach FETCH_HEAD
test "$(git -C "$ENGINE" rev-parse HEAD)" = "$ENGINE_SHA"
test "$(git -C "$ENGINE" hash-object Package.swift)" = 784223bdce017ef9767d2716cfe96f8129c67231
python3 - <<'PY'
from pathlib import Path
p = Path('Apollo.xcodeproj/project.pbxproj')
s = p.read_text()
old = '''isa = XCRemoteSwiftPackageReference;
			repositoryURL = "https://github.com/Mosas123/ApoloEngine.git";
			requirement = {
				kind = revision;
				revision = ddfec6bc22baf72d85b22540cd55801546825f3e;
			};'''
assert s.count(old) == 1
s = s.replace(old, 'isa = XCLocalSwiftPackageReference;\n\t\t\trelativePath = build/ApoloEngine;')
s = s.replace('XCRemoteSwiftPackageReference "ApoloEngine"', 'XCLocalSwiftPackageReference "ApoloEngine"')
p.write_text(s)
PY
plutil -lint "$PBX"
for arm in legacy a2; do
    echo "G0_ARM_START=$arm"
    git -C "$ENGINE" checkout "$ENGINE_SHA" -- Package.swift
    export ARM="$arm" LEGACY_SHA A2_SHA ENGINE
    python3 - <<'PY'
import os
from pathlib import Path
p=Path(os.environ['ENGINE'])/'Package.swift'
s=p.read_text()
old='branch: "apolo-union"'
assert s.count(old)==1 and s.count('package: "FFmpegBuild"')==9
sha=os.environ['LEGACY_SHA' if os.environ['ARM']=='legacy' else 'A2_SHA']
s=s.replace(old, 'revision: "'+sha+'"')
if os.environ['ARM']=='a2':
    assert s.count('https://github.com/Mosas123/FFmpegBuild')==1
    s=s.replace('https://github.com/Mosas123/FFmpegBuild','https://github.com/Mosas123/ApoloFFmpeg')
    s=s.replace('package: "FFmpegBuild"', 'package: "ApoloFFmpeg"')
p.write_text(s)
PY
    test "$(git -C "$ENGINE" rev-parse HEAD)" = "$ENGINE_SHA"
    git -C "$ENGINE" diff --exit-code "$ENGINE_SHA" -- Sources Tests
    test "$(git -C "$ENGINE" diff --name-only "$ENGINE_SHA")" = Package.swift
    cp "$REPORT/original-lock.json" "$LOCK"
    cp "$ENGINE/Package.swift" "$REPORT/$arm-manifest.swift"
    DD="$VOL/g0-$arm-dd"
    SP="$VOL/g0-$arm-packages"
    args=(-project "$ROOT/Apollo.xcodeproj" -scheme Apollo -configuration Release -destination 'generic/platform=iOS' -derivedDataPath "$DD" -clonedSourcePackagesDirPath "$SP")
    xcodebuild "${args[@]}" -resolvePackageDependencies
    cp "$LOCK" "$REPORT/$arm-lock.json"
    export LOCK REPORT SP
    python3 - <<'PY'
import json,os,subprocess
from pathlib import Path
r=Path(os.environ['REPORT']); arm=os.environ['ARM']
orig=json.loads((r/'original-lock.json').read_text())['pins']
pins=json.loads((r/(arm+'-lock.json')).read_text())['pins']
by={p['identity'].lower():p for p in pins}
for p in orig:
    assert by[p['identity'].lower()]['state']==p['state'], (arm,p['identity'])
target='ffmpegbuild' if arm=='legacy' else 'apoloffmpeg'
other='apoloffmpeg' if arm=='legacy' else 'ffmpegbuild'
sha=os.environ['LEGACY_SHA' if arm=='legacy' else 'A2_SHA']
assert target in by and by[target]['state']['revision']==sha and other not in by
if arm=='a2':
    prev=json.loads((r/'legacy-lock.json').read_text())['pins']
    def stable(ps): return {p['identity'].lower():p for p in ps if p['identity'].lower() not in ('ffmpegbuild','apoloffmpeg')}
    assert stable(prev)==stable(pins), 'other pins differ'
dirs=[p for p in (Path(os.environ['SP'])/'checkouts').iterdir() if p.name.lower()==target]
assert len(dirs)==1, dirs
head=subprocess.check_output(['git','-C',str(dirs[0]),'rev-parse','HEAD'],text=True).strip()
assert head==sha
print('G0_RESOLVED',arm,target,head)
PY
    xcodebuild "${args[@]}" -disableAutomaticPackageResolution build \
      SKIP_SWIFTLINT=YES CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO \
      CODE_SIGN_ENTITLEMENTS="" CODE_SIGNING_ALLOWED=NO LD_GENERATE_MAP_FILE=YES
    cmp "$LOCK" "$REPORT/$arm-lock.json"
    APP="$DD/Build/Products/Release-iphoneos/Apollo.app"
    test -d "$APP"
    export APP DD
    python3 scripts/g0-a2-app-audit.py
    test ! -e build/Apollo.ipa
    echo "G0_ARM_DONE=$arm"
done
# Restore the initial source/pins in the disposable checkout; no commits or releases.
git -C "$ENGINE" checkout "$ENGINE_SHA" -- Package.swift
git checkout "$APP_SHA" -- "$PBX" "$LOCK"
test ! -e build/Apollo.ipa
echo 'G0_BUILD_ONLY_COMPLETE=1'
