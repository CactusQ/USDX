import sys, re, json, subprocess, glob
sys.path.insert(0, '.'); from common import *
rows={}
for f in sorted(glob.glob('sync_scan_[0-9].jsonl'))+sorted(glob.glob('sync_new_*.jsonl')):
    for l in open(f):
        r=json.loads(l)
        if 'off_ms' in r: rows[r['rel']]=r
pit={}
for l in open('pitch_scan.jsonl'):
    r=json.loads(l); pit[r['rel']]=r
out=[]
for l in open('wrong_version_list.txt'):
    m=re.match(r'\s*([\d.]+)%\s+(.*)$', l.rstrip('\n'))
    if not m: continue
    rel=m[2]; p=SONGS/rel
    if not p.exists(): out.append((rel,'MISSING')); continue
    txt,enc=read(p); h,notes,_=parse(txt)
    try: bpm=float(h['BPM'].replace(',','.')); gap=float(h.get('GAP','0').replace(',','.'))
    except: continue
    a=p.parent/(h.get('MP3') or h.get('AUDIO') or '')
    try: dur=float(subprocess.run(['ffprobe','-v','error','-show_entries','format=duration','-of','csv=p=0',str(a)],capture_output=True,text=True).stdout)
    except: dur=0
    rel_ch=h.get('RELATIVE','').lower()=='yes'
    end=gap/1000+max(n['b']+n['d'] for n in notes)*60/(bpm*4) if notes and not rel_ch else None
    s=rows.get(rel); pr=pit.get(rel,{})
    out.append(dict(rel=rel[-60:],pct=m[1],dur=round(dur),end=None if end is None else round(end),off=s and s['off_ms'],spread=s and s['spread'],ag0=pr.get('agree0'),agS=pr.get('agree_s'),shift=pr.get('shift')))
for o in out: print(o)
