#!/usr/bin/env python3
"""Record real imports, static archive evidence and selected link-map symbols."""
import collections, json, os, re, subprocess, tempfile
from pathlib import Path
app=Path(os.environ['APP']); dd=Path(os.environ['DD']); report=Path(os.environ['REPORT'])
assert os.environ['ARM']=='a2'
errors=[]
def save(name,text): (report/name).write_text(text)
def probe(*args, retain_stdout=False):
    try:
        p=subprocess.run(args,text=True,capture_output=True,errors='replace',timeout=180)
        code,out,err=p.returncode,p.stdout,p.stderr
    except (OSError,subprocess.TimeoutExpired) as exc:
        code,out,err=-1,'',str(exc)
    event={'argv':list(args),'returncode':code,'stderr':err,'stdout':out if retain_stdout or code else '',
           'stdout_lines':len(out.splitlines())}
    with (report/'binding-commands.jsonl').open('a') as f:
        f.write(json.dumps(event)+'\n')
    if code:
        print('G0_BINDING_TOOL_FAILURE',json.dumps(event),flush=True)
    return code,out
def run(*args):
    code,out=probe(*args)
    if code: errors.append('tool failure: '+' '.join(args))
    return out if code==0 else ''
def archive_info(source):
    result={'source_type':'missing','source_archs':[],'archive_members':0,'method':'unresolved'}
    if not source.is_file(): return result
    fc,ft=probe('file','-b',str(source),retain_stdout=True)
    ac,arch=probe('xcrun','lipo','-archs',str(source),retain_stdout=True)
    result.update(source_type=ft.strip(),source_archs=arch.split() if ac==0 else [])
    with source.open('rb') as f: magic=f.read(8)
    result['source_magic']=magic.hex()
    code,listing=probe('xcrun','ar','-t',str(source),retain_stdout=True)
    method='direct'
    if magic[:4] in (bytes.fromhex('cafebabe'),bytes.fromhex('bebafeca'),bytes.fromhex('cafebabf'),bytes.fromhex('bfbafeca')):
        if ac or 'arm64' not in arch.split(): return result
        with tempfile.TemporaryDirectory(prefix='g0-archive-') as tmp:
            thin=Path(tmp)/'device.a'
            tc,_=probe('xcrun','lipo',str(source),'-thin','arm64','-output',str(thin))
            if tc or not thin.is_file(): return result
            vc,va=probe('xcrun','lipo','-archs',str(thin),retain_stdout=True)
            with thin.open('rb') as f: tm=f.read(8)
            if vc or va.split()!=['arm64'] or tm!=b'!<arch>\n': return result
            code,listing=probe('xcrun','ar','-t',str(thin),retain_stdout=True)
            method='validated-arm64-slice'
    elif magic!=b'!<arch>\n' or ac or arch.split()!=['arm64']:
        return result
    if fc==0 and code==0 and listing.strip():
        result.update(archive_members=len(listing.splitlines()),method=method)
        save('archive-members-'+source.parent.name+'.txt',listing)
    return result
base=json.loads((report/'a2-audit.json').read_text())
rows=base['rows']; stubs=[]; dynamic=[]
app_rows=[r for r in rows if r['relative']=='Apollo']
if len(app_rows)!=1: errors.append('unexpected main executable row')
symbols=re.compile(r'\b_(?:av[a-z0-9_]*|swr_[a-z0-9_]+|sws_[a-z0-9_]+|ff_[a-z0-9_]+|mpv_[a-z0-9_]+)\b')
for row in rows:
    p=app/row['relative']
    if p==app/'Apollo': continue
    framework=p.parent.name
    if not (framework.startswith('Aether') or framework.startswith('fk_') or framework=='ffmpegkit.framework'):
        source=app.parent/framework/p.name
        info=archive_info(source)
        export=run('xcrun','nm','-gjU',str(p))
        exports=[s.strip() for s in export.splitlines() if s.startswith('_')]
        # MinimumOSVersion in Info.plist is distinct from Mach-O LC_BUILD_VERSION.
        minos=re.findall(r'(?m)^\s*minos\s+(\S+)',row.get('build_version',''))
        stubs.append({'name':framework,**info,'embedded_exports':exports,
                      'embedded_plist_minimum_os':row.get('minimum_os'),
                      'embedded_macho_minos':minos,'embedded_install_id':row.get('install_id')})
        save('binding-stubs-partial.json',json.dumps(stubs,indent=2)+'\n')
        if not minos or any(float(x)!=100.0 for x in minos) or not info['archive_members']:
            errors.append('unexpected stub/source '+framework)
        if any(symbols.search(s) for s in exports):
            errors.append('stub exports media API '+framework)
    else: dynamic.append(row)
stub_names={s['name'] for s in stubs}
imports={}; overlap={}; suspect=[]
for row in app_rows+dynamic:
    p=app/row['relative']; name=p.name
    raw=run('xcrun','nm','-m','-u',str(p))
    selected=[l for l in raw.splitlines() if symbols.search(l)]
    save('imports-'+name+'.txt','\n'.join(selected)+'\n')
    imports[name]={'all_rows':len(raw.splitlines()),'media_rows':len(selected),
                   'providers':dict(collections.Counter(re.findall(r'\(from ([^)]+)\)', '\n'.join(selected))))}
    for dep in row['dependencies']:
        if any('/'+s+'/' in dep for s in stub_names): errors.append('load command targets stub '+name)
    for l in selected:
        if name.startswith('Aether') and re.search(r'\(from (?:fk_|Libav|ffmpegkit)',l): suspect.append([name,l])
        if (name.startswith('fk_') or name=='ffmpegkit') and re.search(r'\(from (?:Aether|Libav)',l): suspect.append([name,l])
    save('binding-imports-partial.json',json.dumps(imports,indent=2)+'\n')
    if name=='Apollo':
        raw_defs=run('xcrun','nm','-m',str(p))
        defs=[l for l in raw_defs.splitlines() if symbols.search(l) and '(undefined)' not in l]
        save('apollo-media-definitions.txt','\n'.join(defs)+'\n')
        overlap['app_defined_media_symbols']=len(defs)
        overlap['app_imported_media_symbols']=len(selected)
# Object-level source references do not themselves prove final call-site ownership.
engine_dir=dd/'Build/Intermediates.noindex/ApoloEngine.build/Release-iphoneos/ApoloEngine.build/Objects-normal/arm64'
objects=sorted(engine_dir.glob('*.o')); refs=set()
for p in objects:
    for l in run('xcrun','nm','-u',str(p)).splitlines():
        refs.update(symbols.findall(l))
save('engine-object-media-references.txt','\n'.join(sorted(refs))+'\n')
# Recover provenance from complete app link map (not the filtered prior excerpt).
maps=list(dd.rglob('*LinkMap*.txt'))
app_maps=[]
for m in maps:
    lines=m.read_text(errors='replace').splitlines()
    if any(l.startswith('# Path:') and l.endswith('/Apollo.app/Apollo') for l in lines[:8]):
        app_maps.append(m)
if len(app_maps)!=1: errors.append('expected one app link map: '+repr([str(m) for m in app_maps]))
obj={}; live=[]; dead=[]; section=''
for l in (app_maps[0].read_text(errors='replace').splitlines() if len(app_maps)==1 else []):
    if l.startswith('# Object files:'): section='objects'; continue
    if l.startswith('# Symbols:'): section='symbols'; continue
    if l.startswith('# Dead Stripped Symbols:'): section='dead'; continue
    if l.startswith('# '): section=''; continue
    if section=='objects':
        m=re.match(r'^\[\s*(\d+)\]\s+(.+)',l)
        if m: obj[m[1]]=m[2]
    elif section in ('symbols','dead'):
        m=re.search(r'\[\s*(\d+)\]\s+(_\S+)$',l)
        if m and symbols.fullmatch(m[2]):
            row={'symbol':m[2],'object':obj.get(m[1],'UNKNOWN')}
            (live if section=='symbols' else dead).append(row)
save('app-map-media-symbols.json',json.dumps({'live':live,'dead':dead},indent=2))
local={r['symbol'] for r in live}
collision=sorted(refs & local)
save('engine-reference-app-definition-overlap.txt','\n'.join(collision)+'\n')
if not objects or not refs or not live: errors.append('missing object/map media evidence')
if any(r['object']=='UNKNOWN' for r in live+dead): errors.append('unresolved link map ownership')
if len(imports)!=18 or not imports.get('Apollo',{}).get('all_rows'): errors.append('missing app/import evidence')
if suspect: errors.append('foreign dynamic media imports')
if len(stubs)!=27 or len(dynamic)!=17: errors.append('framework classification changed')
summary={'stubs':stubs,'dynamic_count':len(dynamic),'imports':imports,'engine_objects':len(objects),
         'engine_media_refs':len(refs),'app_map_live_media':len(live),'app_map_dead_media':len(dead),
         'engine_ref_local_definition_overlap':len(collision),'foreign_dynamic_imports':suspect,
         'counts':overlap,'errors':errors}
save('binding-summary.json',json.dumps(summary,indent=2)+'\n')
print('G0_BINDING_SUMMARY',json.dumps({k:v for k,v in summary.items() if k not in ('stubs','imports')},sort_keys=True))
for name,stats in imports.items(): print('G0_BINDING_IMPORTS',name,json.dumps(stats,sort_keys=True))
# Overlap is an investigation finding, not proof of which provider a call site uses.
if errors:
    raise SystemExit('G0_BINDING_INCOMPLETE: '+repr(errors))
