#!/bin/bash
# E5: build identical E4 gate, with isolated app identity, then package one unsigned IPA.
set -euo pipefail
cd "$(dirname "$0")/.."
test "$(git hash-object scripts/apolo-only-build.sh)" = 5030a30a04ff899f87cd634ea49379aa570d1cfe
test "$(git hash-object scripts/apolo-only-audit.py)" = 1510b6969b6f212fea60c0147f1829972a948374
test "$(git hash-object Apollo/Resources/Info.plist)" = 64e97888d26e619787805d8093a3e3ef903a24c6
test "$(git hash-object Apollo/Auth/KeychainStorage.swift)" = 120cb7e6ad641bc56f845d6c2dbf78b8e899837c
python3 - <<'PY'
from pathlib import Path
s=Path('scripts/apolo-only-build.sh').read_text()
old='plutil -lint "$PBX"'
assert s.count(old)==1
overlay=r'''python3 - <<'IDENTITY'
import plistlib
from pathlib import Path
p=Path('Apollo.xcodeproj/project.pbxproj')
s=p.read_text()
old='PRODUCT_BUNDLE_IDENTIFIER = com.cl0udly.Apollo;'
assert s.count(old)==2
p.write_text(s.replace(old,'PRODUCT_BUNDLE_IDENTIFIER = com.cl0udly.Apollo.experimental;'))
p=Path('Apollo/Resources/Info.plist')
d=plistlib.loads(p.read_bytes())
assert d['CFBundleDisplayName']=='Apollo'
d['CFBundleDisplayName']='Apollo Experimental'
p.write_bytes(plistlib.dumps(d,sort_keys=False))
p=Path('Apollo/Auth/KeychainStorage.swift')
s=p.read_text()
old='static let serviceName = "com.cl0udly.apollo.app"'
assert s.count(old)==1
p.write_text(s.replace(old,'static let serviceName = "com.cl0udly.apollo.experimental.app"'))
IDENTITY
git diff -- Apollo/Resources/Info.plist Apollo/Auth/KeychainStorage.swift "$PBX" > "$REPORT/identity-overlay.diff"
'''
s=s.replace(old,overlay+old)
Path('scripts/.apolo-only-ipa-build.sh').write_text(s)
PY
bash -n scripts/.apolo-only-ipa-build.sh
bash scripts/.apolo-only-ipa-build.sh
REPORT="$PWD/build/apolo-only-report"
APP=/Volumes/ApolloBuild/apolo-only-dd/Build/Products/Release-iphoneos/Apollo.app
STAGE=/Volumes/ApolloBuild/apolo-only-ipa-stage
IPA="$PWD/build/Apollo-Experimental.ipa"
export REPORT APP STAGE IPA
test ! -e "$IPA"
test ! -e "$STAGE"
mkdir -p "$STAGE/Payload"
ditto "$APP" "$STAGE/Payload/Apollo.app"
# No change to the audited executable or embedded library bytes.
# The user must sign with a separate app identifier and provisioning profile.
python3 - <<'PY'
import hashlib,json,os,plistlib
from pathlib import Path
r=Path(os.environ['REPORT']); app=Path(os.environ['STAGE'])/'Payload/Apollo.app'
plist=app/'Info.plist'
before=plist.read_bytes()
d=plistlib.loads(before)
assert d['CFBundleIdentifier']=='com.cl0udly.Apollo.experimental',d['CFBundleIdentifier']
assert d['CFBundleDisplayName']=='Apollo Experimental'
assert d.get('CFBundleExecutable')=='Apollo'
assert 'audio' in d.get('UIBackgroundModes',[])
assert not (app/'embedded.mobileprovision').exists(), 'unexpected provisioning profile'
assert not (app/'_CodeSignature').exists(), 'unexpected root signature'
# The source enables file sharing. Normalize only this key in the unsigned
# staged bundle, recording Xcode's original value/type before any mutation.
source=plistlib.loads(Path('Apollo/Resources/Info.plist').read_bytes())
assert source.get('UIFileSharingEnabled') is True, 'source permission changed'
observed=d.get('UIFileSharingEnabled')
changed=observed is not True
if changed:
    d['UIFileSharingEnabled']=True
    plist.write_bytes(plistlib.dumps(d,fmt=plistlib.FMT_BINARY,sort_keys=False))
after=plist.read_bytes()
actual=plistlib.loads(after)
assert actual.get('UIFileSharingEnabled') is True
assert {k:v for k,v in actual.items() if k!='UIFileSharingEnabled'}=={k:v for k,v in plistlib.loads(before).items() if k!='UIFileSharingEnabled'}
permission={'before_present':'UIFileSharingEnabled' in plistlib.loads(before),'before_type':type(observed).__name__,'before_repr':repr(observed),'changed':changed,'after':True,'before_sha256':hashlib.sha256(before).hexdigest(),'after_sha256':hashlib.sha256(after).hexdigest()}
(r/'ipa-file-sharing.json').write_text(json.dumps(permission,indent=2))
print('APOLO_EXPERIMENTAL_FILE_SHARING',json.dumps(permission),flush=True)
summary=json.loads((r/'summary.json').read_text())
assert summary['frameworks']==17 and summary['mach_o']==18
assert summary['confirmed_a2_imports']==49 and summary['app_local_overlap']==0 and not summary['errors']
rows=json.loads((r/'binary-audit.json').read_text())
ids=[d['CFBundleIdentifier']]
for row in rows:
    p=app/row['relative']
    assert p.is_file() and hashlib.sha256(p.read_bytes()).hexdigest()==row['sha256'],p
    if p.parent.suffix=='.framework':
        ids.append(plistlib.loads((p.parent/'Info.plist').read_bytes())['CFBundleIdentifier'])
assert len(ids)==18 and len(set(ids))==18,ids
assert not list(app.rglob('*.mobileprovision'))
assert not list(app.rglob('*.xctest'))
(r/'ipa-identity.json').write_text(json.dumps({'bundle_id':d['CFBundleIdentifier'],'display_name':d['CFBundleDisplayName'],'minimum_os':d.get('MinimumOSVersion'),'version':d.get('CFBundleShortVersionString'),'build':d.get('CFBundleVersion'),'unsigned_app':True,'verified_mach_o':len(rows),'distinct_bundle_ids':len(ids),'keychain_service':'com.cl0udly.apollo.experimental.app'},indent=2))
PY
# Preserve available notices and precise source references; no added media fixtures.
LEGAL="$STAGE/Payload/Apollo.app/Legal"
mkdir -p "$LEGAL"
cp LICENSE.txt "$LEGAL/Apollo-LICENSE.txt"
cp NOTICE "$LEGAL/Apollo-NOTICE.txt"
cp -R /Volumes/ApolloBuild/apolo-only-packages/checkouts/ApoloFFmpeg/LICENSES "$LEGAL/ApoloFFmpeg-LICENSES"
cp /Volumes/ApolloBuild/apolo-only-packages/checkouts/ApoloFFmpeg/LICENSE "$LEGAL/ApoloFFmpeg-LICENSE"
cp /Volumes/ApolloBuild/apolo-only-packages/checkouts/ApoloFFmpeg/BUILD-INFO.txt "$LEGAL/ApoloFFmpeg-BUILD-INFO.txt"
printf 'Apollo source: https://github.com/Mosas123/Apollo/tree/%s\nApoloEngine: https://github.com/Mosas123/ApoloEngine/tree/806773c935c3473496a7233b436477909871678a\nApoloFFmpeg: https://github.com/Mosas123/ApoloFFmpeg/tree/1888b40e32b236b471a87d82595c14e7a9c96287\nFFmpegKit: https://github.com/arthenica/ffmpeg-kit-next/tree/9f04bf1e3c97def70b98e198cb80a57b43ef5b45\nExperimental identity overlay: see workflow scripts and accompanying report.\n' "$GITHUB_SHA" > "$LEGAL/SOURCE-REFERENCES.txt"
cp "$REPORT/identity-overlay.diff" "$LEGAL/identity-overlay.diff"
(cd "$STAGE" && zip -qry "$IPA" Payload)
python3 - <<'PY'
import hashlib,json,os,plistlib,zipfile
from pathlib import Path
r=Path(os.environ['REPORT']); ipa=Path(os.environ['IPA'])
prefix='Payload/Apollo.app/'
with zipfile.ZipFile(ipa) as z:
    assert z.testzip() is None
    names=z.namelist()
    assert len(names)==len(set(names))
    assert all(n=='Payload/' or n.startswith(prefix) for n in names)
    d=plistlib.loads(z.read(prefix+'Info.plist'))
    assert d['CFBundleIdentifier']=='com.cl0udly.Apollo.experimental'
    assert d['CFBundleDisplayName']=='Apollo Experimental'
    assert d.get('UIFileSharingEnabled') is True
    assert 'audio' in d.get('UIBackgroundModes',[])
    assert z.getinfo(prefix+'Apollo').external_attr>>16 & 0o111
    rows=json.loads((r/'binary-audit.json').read_text())
    for row in rows:
        assert hashlib.sha256(z.read(prefix+row['relative'])).hexdigest()==row['sha256']
    assert len(rows)==18
    meta={'ipa':ipa.name,'bytes':ipa.stat().st_size,'sha256':hashlib.sha256(ipa.read_bytes()).hexdigest(),'zip_entries':len(names),'crc_ok':True,'mach_o_hashes_verified':len(rows),'bundle_id':d['CFBundleIdentifier']}
(r/'ipa-package.json').write_text(json.dumps(meta,indent=2))
print('APOLO_EXPERIMENTAL_IPA',json.dumps(meta),flush=True)
PY
test ! -e build/Apollo.ipa
