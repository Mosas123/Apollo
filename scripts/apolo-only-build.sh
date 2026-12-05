#!/bin/bash
# Unsigned device build only, no IPA, no release.
set -euo pipefail
cd "$(dirname "$0")/.."
ROOT="$PWD"
PBX=Apollo.xcodeproj/project.pbxproj
LOCK=Apollo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved
ENGINE_SHA=ce6d6c32a87435a9e0cfdf3ddddc84257685d86a
A2_SHA=1888b40e32b236b471a87d82595c14e7a9c96287
KIT_SHA=9f04bf1e3c97def70b98e198cb80a57b43ef5b45
REPORT="$ROOT/build/apolo-only-report"
DD=/Volumes/ApolloBuild/apolo-only-dd
SP=/Volumes/ApolloBuild/apolo-only-packages
export REPORT DD SP ENGINE_SHA A2_SHA FFMPEG_KIT_TAG=v9.0.2
mkdir -p "$REPORT"
test "$(git rev-parse HEAD)" = "$GITHUB_SHA"
git diff --exit-code 0f5df2939adfd17947f66667a97f9d2d7da76f0e HEAD -- Apollo ApolloTube "$LOCK" build_ipa.sh \
    ':(exclude)Apollo.xcodeproj/project.pbxproj' \
    ':(exclude)Apollo/Audio/PlaybackManager.swift' \
    ':(exclude)Apollo/Audio/StreamPrebuffer.swift' \
    ':(exclude)Apollo/Audio/CompletedPrebufferPolicy.swift' \
    ':(exclude)Apollo/Audio/NowPlaying.swift' \
    ':(exclude)Apollo/Audio/PlayerController/PlayerController.swift' \
    ':(exclude)Apollo/Audio/InterruptedPlaybackPosition.swift' \
    ':(exclude)Apollo/Audio/AddonFailureRecovery.swift' \
    ':(exclude)Apollo/Audio/PreviousSelectionFailurePolicy.swift' \
    ':(exclude)Apollo/Audio/ConfirmedSourceEvidence.swift' \
    ':(exclude)Apollo/Audio/ConfirmedSourceHistory.swift'
git diff --stat 0f5df2939adfd17947f66667a97f9d2d7da76f0e HEAD -- Apollo > "$REPORT/candidate-source-diff.txt"
swiftc -swift-version 6 Apollo/Audio/CompletedPrebufferPolicy.swift tests/Playback/CompletedPrebufferChecks.swift -o "$REPORT/../completed-prebuffer-checks"
"$REPORT/../completed-prebuffer-checks" | tee "$REPORT/completed-prebuffer-checks.txt"
swiftc -swift-version 6 Apollo/Audio/InterruptedPlaybackPosition.swift tests/Playback/FailureResumeChecks.swift -o "$REPORT/../failure-resume-checks"
"$REPORT/../failure-resume-checks" | tee "$REPORT/failure-resume-checks.txt"
swiftc -swift-version 6 Apollo/Audio/AddonFailureRecovery.swift tests/Playback/AddonRecoveryChecks.swift -o "$REPORT/../addon-recovery-checks"
"$REPORT/../addon-recovery-checks" | tee "$REPORT/addon-recovery-checks.txt"
swiftc -swift-version 6 Apollo/Audio/PreviousSelectionFailurePolicy.swift tests/Playback/PreviousSelectionFailureChecks.swift -o "$REPORT/../previous-selection-failure-checks"
"$REPORT/../previous-selection-failure-checks" | tee "$REPORT/previous-selection-failure-checks.txt"
swiftc -swift-version 6 Apollo/Audio/ConfirmedSourceEvidence.swift tests/Playback/ConfirmedSourceEvidenceChecks.swift -o "$REPORT/../confirmed-source-evidence-checks"
"$REPORT/../confirmed-source-evidence-checks" | tee "$REPORT/confirmed-source-evidence-checks.txt"
swiftc -swift-version 6 Apollo/Audio/ConfirmedSourceEvidence.swift tests/Playback/ConfirmedSourceSamplerChecks.swift -o "$REPORT/../confirmed-source-sampler-checks"
"$REPORT/../confirmed-source-sampler-checks" | tee "$REPORT/confirmed-source-sampler-checks.txt"
swiftc -swift-version 6 Apollo/Audio/ConfirmedSourceHistory.swift tests/Playback/ConfirmedSourceHistoryChecks.swift -o "$REPORT/../confirmed-source-history-checks"
"$REPORT/../confirmed-source-history-checks" | tee "$REPORT/confirmed-source-history-checks.txt"
test "$(git hash-object "$PBX")" = 7fb568bce3a5b7bd478a62909ad591442ec6e374
# The only permitted project change is the immutable engine revision.
python3 - <<'PY'
import subprocess
from pathlib import Path
p='Apollo.xcodeproj/project.pbxproj'
base=subprocess.check_output(['git','show','0f5df2939adfd17947f66667a97f9d2d7da76f0e:'+p])
old=b'806773c935c3473496a7233b436477909871678a'
new=b'ce6d6c32a87435a9e0cfdf3ddddc84257685d86a'
assert base.count(old)==1 and Path(p).read_bytes()==base.replace(old,new)
PY
test "$(git hash-object "$LOCK")" = e0f03c99685f8064950c1d5997fb6cd52f7b60fd
test "$(git hash-object build_ipa.sh)" = 005a0213e555c996dbc1c32d68bdf65446e2bc9f
cp "$LOCK" "$REPORT/original-lock.json"
xcodebuild -version > "$REPORT/toolchain.txt"
printf 'apollo=%s\nengine=%s\na2=%s\nkit=%s\n' "$GITHUB_SHA" "$ENGINE_SHA" "$A2_SHA" "$KIT_SHA" > "$REPORT/pins.txt"
# Fail on actual MPV API imports/calls and Xcode references, not historical docs.
if git grep -nE 'import (Libmpv|MPVKit)|\bmpv_[[:alnum:]_]+|\bwithMpv\b' -- Apollo ApolloTube > "$REPORT/mpv-source-hits.txt"; then
    cat "$REPORT/mpv-source-hits.txt"; exit 1
fi
if grep -inE 'mpvkit|libmpv' "$PBX" "$LOCK"; then exit 1; fi
python3 - <<'PY'
from pathlib import Path
s=Path('build_ipa.sh').read_text()
marker='\ncd "$BUILD_DIR"\n\nXCODEBUILD_ACTION='
assert s.count(marker)==1
prefix=s.split(marker)[0]
assert 'sanitize_framework_binaries "$OUTPUT_APP_PATH"' not in prefix and 'zip -vr' not in prefix
Path('.apolo-only-prepare.sh').write_text(prefix+'\n')
PY
test ! -e build/ffmpeg-kit-next
test ! -e build/ffmpeg-kit-xcframeworks
git init -q build/ffmpeg-kit-next
git -C build/ffmpeg-kit-next remote add origin https://github.com/arthenica/ffmpeg-kit-next.git
git -C build/ffmpeg-kit-next fetch --depth=1 origin refs/tags/v9.0.2
git -C build/ffmpeg-kit-next checkout --detach FETCH_HEAD
test "$(git -C build/ffmpeg-kit-next rev-parse HEAD)" = "$KIT_SHA"
bash .apolo-only-prepare.sh
test "$(git -C build/ffmpeg-kit-next rev-parse HEAD)" = "$KIT_SHA"
plutil -lint "$PBX"
args=(-project "$ROOT/Apollo.xcodeproj" -scheme Apollo -configuration Release -destination 'generic/platform=iOS' -derivedDataPath "$DD" -clonedSourcePackagesDirPath "$SP")
xcodebuild "${args[@]}" -resolvePackageDependencies
cp "$LOCK" "$REPORT/resolved-lock.json"
python3 - <<'PY'
import json,os,subprocess
from pathlib import Path
r=Path(os.environ['REPORT']); sp=Path(os.environ['SP'])
orig=json.loads((r/'original-lock.json').read_text())['pins']
pins=json.loads((r/'resolved-lock.json').read_text())['pins']
by={p['identity'].lower():p for p in pins}
assert set(by)=={'apoloengine','apoloffmpeg','grdb.swift','marquee','nuke'}, by
for p in orig: assert by[p['identity'].lower()]['state']==p['state'],p
for name,key in [('apoloengine','ENGINE_SHA'),('apoloffmpeg','A2_SHA')]:
    sha=os.environ[key]
    assert by[name]['state']['revision']==sha
    dirs=[p for p in (sp/'checkouts').iterdir() if p.name.lower()==name]
    assert len(dirs)==1, dirs
    def git(*args): return subprocess.check_output(['git','-C',str(dirs[0]),*args],text=True).strip()
    assert git('rev-parse','HEAD')==sha
    if name=='apoloengine':
        # Compare the approved A2 engine tree, excluding only the verified HTTP files.
        base='806773c935c3473496a7233b436477909871678a'
        assert git('diff','--name-only',base,'HEAD','--','Sources','Tests').splitlines()==[
            'Sources/ApoloEngine/HTTPStream.swift','Tests/ApoloEngineTests/HTTPStreamTests.swift']
        assert git('rev-parse','HEAD:Sources/ApoloEngine/HTTPStream.swift')=='a3f6cad404f9f6e6d1a35c35ffeca36cb4c52131'
        assert git('rev-parse','HEAD:Tests/ApoloEngineTests/HTTPStreamTests.swift')=='fd9a97e7621d5958a39aac603bf17667e58dc21d'
        print('APOLO_ONLY_HTTP_CONSOLIDATION=PASS',flush=True)
        assert git('hash-object','Package.swift')=='66c31d9c1fad95ad6d3ec7b0055e82450dd0ebe1'
    print('APOLO_ONLY_RESOLVED',name,sha,flush=True)
PY
xcodebuild "${args[@]}" -disableAutomaticPackageResolution build \
  SKIP_SWIFTLINT=YES CODE_SIGN_IDENTITY="" CODE_SIGNING_REQUIRED=NO \
  CODE_SIGN_ENTITLEMENTS="" CODE_SIGNING_ALLOWED=NO LD_GENERATE_MAP_FILE=YES
cmp "$LOCK" "$REPORT/resolved-lock.json"
export APP="$DD/Build/Products/Release-iphoneos/Apollo.app"
test -d "$APP"
python3 scripts/apolo-only-audit.py
test ! -e build/Apollo.ipa
echo APOLO_ONLY_BUILD_GATE_COMPLETE=1
