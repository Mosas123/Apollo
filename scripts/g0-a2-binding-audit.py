#!/usr/bin/env python3
"""Record real imports, static archive evidence and selected link-map symbols."""
import collections, json, os, plistlib, re, subprocess
from pathlib import Path
app=Path(os.environ['APP']); dd=Path(os.environ['DD']); report=Path(os.environ['REPORT'])
assert os.environ['ARM']=='a2'
def run(*args):
    return subprocess.check_output(args,text=True,stderr=subprocess.STDOUT,errors='replace')
def save(name,text): (report/name).write_text(text)
base=json.loads((report/'a2-audit.json').read_text())
rows=base['rows']; stubs=[]; dynamic=[]; errors=[]
symbols=re.compile(r'\b_(?:av[a-z0-9_]*|swr_[a-z0-9_]+|sws_[a-z0-9_]+|ff_[a-z0-9_]+|mpv_[a-z0-9_]+)\b')
for row in rows:
    p=app/row['relative']
    if p==app/'Apollo': continue
    framework=p.parent.name
    if not (framework.startswith('Aether') or framework.startswith('fk_') or framework=='ffmpegkit.framework'):
        source=app.parent/framework/p.name
        ftype=run('file','-b',str(source)).strip() if source.is_file() else 'missing'
        export=run('xcrun','nm','-gjU',str(p))
        exports=[s.strip() for s in export.splitlines() if s.startswith('_')]
        # The build product is the source archive; the embedded binary is a separate stub.
        archive_members=[]
        if source.is_file() and 'archive' in ftype.lower():
            archive_members=run('xcrun','ar','-t',str(source)).splitlines()
        stubs.append({'name':framework,'source_type':ftype,'archive_members':len(archive_members),
                      'embedded_exports':exports,'embedded_minimum_os':row.get('minimum_os'),
                      'embedded_install_id':row.get('install_id')})
        if row.get('minimum_os')!='100.0' or not archive_members:
            errors.append('unexpected stub/source '+framework)
        if any(symbols.search(s) for s in exports):
            errors.append('stub exports media API '+framework)
    else: dynamic.append(row)
stub_names={s['name'] for s in stubs}
imports={}; overlap={}; suspect=[]
for row in [rows[0]]+dynamic:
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
assert len(app_maps)==1, [str(m) for m in app_maps]
obj={}; live=[]; dead=[]; section=''
for l in app_maps[0].read_text(errors='replace').splitlines():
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
if not imports.get('Apollo',{}).get('media_rows'): errors.append('missing app import evidence')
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
assert not errors, errors
