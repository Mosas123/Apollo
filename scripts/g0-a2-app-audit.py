#!/usr/bin/env python3
"""Audit the unsigned, unsanitized device app. No media or executable upload."""
import hashlib, json, os, plistlib, re, subprocess
from pathlib import Path

app=Path(os.environ['APP']); dd=Path(os.environ['DD'])
arm=os.environ['ARM']; report=Path(os.environ['REPORT'])
sp=Path(os.environ['SP'])
fwdir=app/'Frameworks'
assert fwdir.is_dir()
def run(*args):
    return subprocess.check_output(args,text=True,stderr=subprocess.STDOUT).strip()
def info(p):
    return plistlib.loads((p/'Info.plist').read_bytes())
def digest(p):
    h=hashlib.sha256()
    with p.open('rb') as f:
        for b in iter(lambda:f.read(1024*1024),b''): h.update(b)
    return h.hexdigest()
def uuids(p):
    return sorted(re.findall(r'UUID: ([0-9A-Fa-f-]+) \(([^)]+)\)',run('xcrun','dwarfdump','--uuid',str(p))))
def record(p,bundle=None):
    data={'relative':str(p.relative_to(app)), 'sha256':digest(p),
          'arch':run('lipo','-archs',str(p)), 'uuid':uuids(p),
          'dependencies':run('otool','-L',str(p)).splitlines()[1:],
          'build_version':run('xcrun','vtool','-show-build',str(p))}
    if bundle:
        data.update(bundle_id=bundle.get('CFBundleIdentifier'),bundle_executable=bundle.get('CFBundleExecutable'),
                    minimum_os=bundle.get('MinimumOSVersion'))
    return data
errors=[]; rows=[]
frameworks=sorted(fwdir.glob('*.framework'))
names=[p.name for p in fwdir.iterdir()]
if len({n.casefold() for n in names})!=len(names): errors.append('casefold collision in Frameworks')
ids=[]
app_info=info(app)
rows.append(record(app/app_info['CFBundleExecutable'],app_info))
for f in frameworks:
    meta=info(f); exe=meta.get('CFBundleExecutable')
    if not isinstance(exe,str) or '/' in exe or not (f/exe).is_file():
        errors.append(f'missing executable {f.name}'); continue
    ids.append(meta.get('CFBundleIdentifier'))
    row=record(f/exe,meta)
    row['install_id']=run('otool','-D',str(f/exe)).splitlines()[1:]
    rows.append(row)
    for child in f.iterdir():
        if child.is_file() and child.name!=exe and 'Mach-O' in run('file','-b',str(child)):
            errors.append(f'extra Mach-O {f.name}/{child.name}')
if None in ids or len(set(ids))!=len(ids): errors.append('missing or duplicate framework bundle IDs')
for f in fwdir.iterdir():
    if f.is_file() and 'Mach-O' in run('file','-b',str(f)):
        rows.append(record(f))
# Validate required names and recorded dependencies against exact embedded paths.
required=['AetherLibavcodec','AetherLibavformat','AetherLibavutil','AetherLibswresample']
for base in required:
    if not (fwdir/(base+'.framework')).is_dir(): errors.append('missing '+base)
if not any(n.startswith('fk_') for n in names): errors.append('missing fk family')
if not any(n.startswith('Libav') for n in names): errors.append('missing MPV libav family')
for row in rows:
    if row['arch'].split()!=['arm64']: errors.append('unexpected arch '+row['relative'])
    if not row['uuid']: errors.append('missing UUID '+row['relative'])
    for dep in row['dependencies']:
        name=dep.strip().split(' (compatibility version',1)[0]
        if name.startswith('@rpath/') and '.framework/' in name:
            relative=name[len('@rpath/'):]
            # Exact case even on a case-insensitive FS.
            parts=relative.split('/')
            if len(parts)!=2 or parts[0] not in names or not (fwdir/relative).is_file():
                errors.append('unresolved embedded framework '+row['relative']+' -> '+name)
            source=row['relative'].split('/')[-2] if '/' in row['relative'] else ''
            dest=parts[0]
            if source.startswith('Aether') and (dest.startswith('fk_') or dest.startswith('Libav')):
                errors.append('Aether foreign libav reference '+name)
            if source.startswith('fk_') and (dest.startswith('Aether') or dest.startswith('Libav')):
                errors.append('fk foreign libav reference '+name)
            if source.startswith('Libav') and (dest.startswith('Aether') or dest.startswith('fk_')):
                errors.append('MPV foreign libav reference '+name)
# Compare embedded Aether UUIDs to exact selected package device slices.
identity='ffmpegbuild' if arm=='legacy' else 'apoloffmpeg'
checkouts=[p for p in (sp/'checkouts').iterdir() if p.name.lower()==identity]
assert len(checkouts)==1
checkout=checkouts[0]
for row in rows:
    path=Path(row['relative'])
    if not path.name.startswith('Aether') or path.parent.suffix!='.framework': continue
    candidates=[p/path.name for p in checkout.rglob(path.parent.name)
                if 'ios-arm64' in p.parts and (p/path.name).is_file()]
    row['source_candidates']=[{'path':str(p.relative_to(checkout)),'uuid':uuids(p),'sha256':digest(p)} for p in candidates]
    if len(candidates)!=1 or row['source_candidates'][0]['uuid']!=row['uuid']:
        errors.append('Aether source UUID mismatch '+row['relative'])
# Link maps are diagnostic; retain only lines referring to the library families.
maps=list(dd.rglob('*LinkMap*.txt'))
map_lines=[]
for p in maps:
    for line in p.read_text(errors='replace').splitlines():
        if re.search(r'AetherLib|fk_lib|Libav|FFmpegKit|MPVKit',line):
            map_lines.append(line)
(report/(arm+'-linkmap-filtered.txt')).write_text('\n'.join(map_lines)+'\n')
result={'arm':arm,'framework_count':len(frameworks),'mach_o_count':len(rows),
        'link_map_count':len(maps),'link_map_filtered_lines':len(map_lines),
        'rows':rows,'errors':errors}
(report/(arm+'-audit.json')).write_text(json.dumps(result,indent=2)+'\n')
print('G0_APP_AUDIT',arm,'frameworks',len(frameworks),'mach_o',len(rows),'errors',len(errors))
for err in errors: print('G0_APP_ERROR',err)
assert not errors, errors
