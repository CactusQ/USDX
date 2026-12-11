#!/usr/bin/env python3
"""driver.py (library-1211): lib1210 driver + caps. Restarts the 2 ai_queue workers on queue_request_library1210.tsv (rows with a usdb outage
now fall through to the AI build, see ai_queue.usdb_falls_through). Caps (operator 12-10): 200-400 new songs total, <= 25 GB new songs,
stop below 33.5 GB free (guard.py). When a cap is hit it writes work/aiq/STOP ('library-1211 cap') and ends."""
import os, subprocess, time, json, shutil, re
from pathlib import Path
H = Path.home(); G = H / '.local/share/usdx_ai/growth'
Q = G / 'work/aiq/queue_request_library1210.tsv'; STOP = G / 'work/aiq/STOP'; RUNS = G / 'work/aiq/runs.jsonl'
import sys as _s; _s.path.insert(0, "/Users/longnguyen/src/USDX/longq/chartfix")
try:
    import usdx_songs_dir as _U
except Exception:
    _U = None
SONGS = _U.songs_dir() if _U else H / 'Library/Application Support/UltraStarDeluxe2026.2.0/songs'
VPY = H / '.local/share/usdx_ai/UltraSinger/.venv/bin/python'
MAX_SONGS, MAX_GB = 400, 25.0
cmd = ['taskpolicy', '-c', 'background', 'arch', '-arm64', str(VPY), str(G / 'bin/ai_queue.py'), str(Q)]
def songs_ok(): return _U.songs_ok(SONGS) if _U else SONGS.is_dir()
def running(): return subprocess.run(['pgrep', '-f', 'ai_queue.py.*queue_request_library1210'], capture_output=True).stdout.split()

def built():
    """queue songs whose latest run installed a chart (AI or human) -> (count, set of folder names)"""
    qs = {(l.split('\t')[0].strip(), l.split('\t')[1].strip()) for l in Q.read_text().splitlines() if l.count('\t') >= 1 and not l.startswith('#')}
    last = {}
    for l in RUNS.read_text().splitlines():
        try: r = json.loads(l)
        except Exception: continue
        k = (r.get('artist', '').strip(), r.get('title', '').strip())
        if k in qs: last[k] = r
    return sum(1 for r in last.values() if r.get('status') in ('installed', 'usdb_ok'))

def new_gb():
    t0 = time.mktime(time.strptime('2026-12-10', '%Y-%m-%d')); tot = 0
    for d in ('_NEW_AI', '_NEW_USDB'):
        for p in (SONGS / d).iterdir():
            # audio-file mtime survives a library move/copy; folder mtime/birthtime do not (2026-12-11: SSD move reset them, counted 31.6 GB)
            if not p.is_dir(): continue
            fs = [f for f in p.iterdir() if f.is_file()]
            if max((f.stat().st_mtime for f in fs if f.suffix.lower() in ('.mp3', '.m4a', '.mp4')), default=0) >= t0:
                tot += sum(f.stat().st_size for f in fs)
    return tot / 1e9

def capped():
    n, g = built(), new_gb()
    print('caps: built %d/%d, new %.1f/%.0f GB, free %.0f GB' % (n, MAX_SONGS, g, MAX_GB, shutil.disk_usage(SONGS).free / 1e9), flush=True)
    return n >= MAX_SONGS or g >= MAX_GB

if __name__ == '__main__':
    for npass in range(1, 40):
        while STOP.exists() or running() or not songs_ok(): time.sleep(60)   # dangling SSD symlink: wait, never build into an internal fallback
        if capped(): STOP.write_text('library-1211 cap'); break
        print('pass', npass, time.strftime('%T'), flush=True)
        ps = [subprocess.Popen(cmd, stdout=subprocess.PIPE, text=True) for _ in range(2)]
        n = 0
        for p in ps:
            for l in p.stdout:
                if l.startswith('== '): n += 1
                print(l, end='', flush=True)
            p.wait()
        print('pass', npass, 'attempted', n, flush=True)
        if n == 0 and not STOP.exists(): break
    print('driver done', flush=True)
