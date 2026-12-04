#!/usr/bin/env python3
"""Check final device Mach-O graph and prior 49 media API references."""
import hashlib,json,os,plistlib,re,subprocess
from pathlib import Path
app=Path(os.environ['APP']); dd=Path(os.environ['DD']); sp=Path(os.environ['SP']); report=Path(os.environ['REPORT'])
errors=[]
def save(name,data): (report/name).write_text(data)
def run(*args):
    try:
        p=subprocess.run(args,text=True,capture_output=True,errors='replace',timeout=180)
        code,out,err=p.returncode,p.stdout,p.stderr
    except (OSError,subprocess.TimeoutExpired) as exc:
        code,out,err=-1,'',str(exc)
    with (report/'commands.jsonl').open('a') as f:
        f.write(json.dumps({'argv':args,'exit':code,'stderr':err,'stdout_lines':len(out.splitlines())})+'\n')
    if code:
        errors.append('tool failure: '+' '.join(args))
        return ''
    return out
def digest(p):
    h=hashlib.sha256()
    with p.open('rb') as f:
        for b in iter(lambda:f.read(1024*1024),b''): h.update(b)
    return h.hexdigest()
def uuids(p): return sorted(re.findall(r'UUID: ([0-9A-Fa-f-]+) \(([^)]+)\)',run('xcrun','dwarfdump','--uuid',str(p))))
aether={'Aether'+n for n in ('Libavcodec','Libavfilter','Libavformat','Libavutil','Libdav1d','Libswresample','Libswscale','Libzimg','Libzvbi')}
kit={'ffmpegkit'}|{'fk_lib'+n for n in ('avcodec','avdevice','avfilter','avformat','avutil','swresample','swscale')}
expected=aether|kit
fw=app/'Frameworks'; frameworks=sorted(fw.glob('*.framework'))
actual={f.stem for f in frameworks}
if actual!=expected: errors.append('framework set mismatch missing='+repr(sorted(expected-actual))+' extra='+repr(sorted(actual-expected)))
if len({f.name.casefold() for f in frameworks})!=len(frameworks): errors.append('case collision')
# Save all link maps before parsing, including unfiltered object and symbol records.
maps=[]
for i,m in enumerate(sorted(dd.rglob('*LinkMap*.txt'))):
    data=m.read_bytes(); name=f'linkmap-{i:02d}.txt'
    (report/name).write_bytes(data)
    maps.append({'file':name,'relative':str(m.relative_to(dd)),'sha256':hashlib.sha256(data).hexdigest(),'headers':data.decode(errors='replace').splitlines()[:8]})
save('linkmaps.json',json.dumps(maps,indent=2))
if not maps: errors.append('no link maps')
checkout=[p for p in (sp/'checkouts').iterdir() if p.name.lower()=='apoloffmpeg']
if len(checkout)!=1: errors.append('missing exact A2 checkout')
rows=[]; app_imports={}; app_defs=set(); all_imports={}; aether_exports={}
sym=re.compile(r'\b_(?:av[a-z0-9_]*|swr_[a-z0-9_]+|sws_[a-z0-9_]+|ff_[a-z0-9_]+|mpv_[a-z0-9_]+)\b')
import_pat=re.compile(r'(_[A-Za-z0-9_]+)\s+\(from ([^)]+)\)')
bundles=[app]+frameworks
for b in bundles:
    try:
        meta=plistlib.loads((b/'Info.plist').read_bytes()); name=meta['CFBundleExecutable']; p=b/name
        assert isinstance(name,str) and '/' not in name and p.is_file()
    except Exception as exc:
        errors.append('invalid bundle '+str(b)+': '+str(exc)); continue
    raw=run('xcrun','nm','-m',str(p))
    imports=run('xcrun','nm','-m','-u',str(p))
    deps=run('otool','-L',str(p)).splitlines()[1:]
    build_version=run('xcrun','vtool','-show-build',str(p))
    arch=run('lipo','-archs',str(p)).split()
    uuid=uuids(p)
    row={'relative':str(p.relative_to(app)),'arch':arch,'uuid':uuid,'sha256':digest(p),'dependencies':deps,'build_version':build_version,'minimum_os':meta.get('MinimumOSVersion')}
    rows.append(row)
    if arch!=['arm64'] or not uuid: errors.append('arch/UUID '+name)
    if re.search(r'\b_mpv_[A-Za-z0-9_]+\b',raw) or re.search(r'\b_mpv_[A-Za-z0-9_]+\b',imports): errors.append('MPV symbol '+name)
    if any(float(x)>=100.0 for x in re.findall(r'(?m)^\s*minos\s+(\d+(?:\.\d+)?)',build_version)): errors.append('stub minOS '+name)
    for dep in deps:
        d=dep.strip().split(' (compatibility version',1)[0]
        if d.startswith('@rpath/') and '.framework/' in d:
            rel=d[len('@rpath/'):]; fam=rel.split('/')[0].removesuffix('.framework')
            if fam not in expected or not (fw/rel).is_file(): errors.append('unresolved framework '+name+' -> '+d)
            if (name in aether and fam in kit) or (name in kit and fam in aether): errors.append('cross-family load '+name+' -> '+d)
    selected=[l for l in imports.splitlines() if sym.search(l)]
    save('imports-'+name+'.txt','\n'.join(selected)+'\n')
    providers={}
    for l in selected:
        m=import_pat.search(l)
        if m: providers.setdefault(m[1],set()).add(m[2])
        if name in aether and m and m[2] in kit: errors.append('foreign symbol '+name+' '+l)
        if name in kit and m and m[2] in aether: errors.append('foreign symbol '+name+' '+l)
    all_imports[name]={k:sorted(v) for k,v in providers.items()}
    if b==app:
        app_imports=providers
        defs=[l for l in raw.splitlines() if '(undefined)' not in l and sym.search(l)]
        save('apollo-media-definitions.txt','\n'.join(defs)+'\n')
        app_defs={l.split()[-1] for l in defs if l.split()}
    if name in aether and len(checkout)==1:
        candidates=[f/name for f in checkout[0].rglob(b.name) if 'ios-arm64' in f.parts and (f/name).is_file()]
        row['source_candidates']=[{'path':str(f.relative_to(checkout[0])),'uuid':uuids(f),'sha256':digest(f)} for f in candidates]
        if len(candidates)!=1 or row['source_candidates'][0]['uuid']!=uuid or row['source_candidates'][0]['sha256']!=row['sha256']: errors.append('A2 source mismatch '+name)
        aether_exports[name]=set(run('xcrun','nm','-gjU',str(p)).splitlines())
    if b!=app:
        for child in b.iterdir():
            if child.is_file() and child!=p and 'Mach-O' in run('file','-b',str(child)): errors.append('extra Mach-O '+str(child.relative_to(app)))
for p in fw.iterdir():
    if p.is_file() and 'Mach-O' in run('file','-b',str(p)): errors.append('unexpected standalone Mach-O '+p.name)
save('binary-audit.json',json.dumps(rows,indent=2))
save('import-providers.json',json.dumps(all_imports,indent=2))
# Baseline names copied from prior audited artifact 15897373598.
baseline=set("""_av_channel_layout_copy _av_channel_layout_default _av_channel_layout_from_string _av_channel_layout_uninit _av_dict_free _av_dict_get _av_dict_set _av_find_best_stream _av_frame_alloc _av_frame_free _av_free _av_malloc _av_packet_alloc _av_packet_clone _av_packet_free _av_packet_unref _av_read_frame _av_rescale_q _av_write_frame _av_write_trailer _avcodec_alloc_context3 _avcodec_find_decoder _avcodec_flush_buffers _avcodec_free_context _avcodec_get_name _avcodec_open2 _avcodec_parameters_copy _avcodec_parameters_to_context _avcodec_receive_frame _avcodec_send_packet _avformat_alloc_context _avformat_alloc_output_context2 _avformat_close_input _avformat_find_stream_info _avformat_flush _avformat_free_context _avformat_new_stream _avformat_open_input _avformat_seek_file _avformat_write_header _avio_alloc_context _avio_close_dyn_buf _avio_context_free _avio_open_dyn_buf _swr_alloc_set_opts2 _swr_convert _swr_free _swr_get_out_samples _swr_init""".split())
assert len(baseline)==49
objdirs=list(dd.rglob('ApoloEngine.build/Objects-normal/arm64'))
objects=sorted({p for d in objdirs for p in d.glob('*.o')})
refs=set()
for o in objects: refs.update(sym.findall(run('xcrun','nm','-u',str(o))))
save('engine-object-media-references.txt','\n'.join(sorted(refs))+'\n')
if not objects or refs!=baseline: errors.append('engine reference set changed or unavailable')
bindings=[]
for n in sorted(baseline|refs):
    providers=app_imports.get(n,set())
    owners={k for k,v in aether_exports.items() if n in v}
    ok=n not in app_defs and len(providers)==1 and providers<=owners and providers<=aether
    bindings.append({'symbol':n,'defined_in_app':n in app_defs,'app_import_providers':sorted(providers),'A2_exporters':sorted(owners),'confirmed_dynamic_import':ok})
    if not ok: errors.append('unconfirmed A2 import '+n)
save('bindings.json',json.dumps(bindings,indent=2))
summary={'frameworks':len(frameworks),'expected_frameworks':len(expected),'mach_o':len(rows),'engine_objects':len(objects),'engine_refs':len(refs),'baseline_refs':len(baseline),'app_local_overlap':len((baseline|refs)&app_defs),'confirmed_a2_imports':sum(b['confirmed_dynamic_import'] for b in bindings),'link_maps':len(maps),'errors':errors}
save('summary.json',json.dumps(summary,indent=2))
print('APOLO_ONLY_AUDIT',json.dumps(summary),flush=True)
if errors: raise SystemExit('APOLO_ONLY_GATE_INCOMPLETE')
