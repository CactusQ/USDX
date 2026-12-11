#!/usr/bin/env python3
"""guard.py (library-1210): (1) disk guard: write growth/work/aiq/STOP when free space < 33.5 GB (operator 12-10: 30 GB floor is absolute,
stop building at 33), (2) lean sweep: human charts installed by this run into _NEW_USDB bring their own big mp4; re-encode it to
720p30 ~1.2 Mbps picture-only H.264 when > 35 MB (budget ~60 MB/song). One log line per action in guard.log."""
import os, time, shutil, subprocess
from pathlib import Path
H = Path.home(); W = H / '.local/share/usdx_ai'
import sys as _s; _s.path.insert(0, "/Users/longnguyen/src/USDX/longq/chartfix")
try:
    import usdx_songs_dir as _U
except Exception:
    _U = None
SONGS = _U.songs_dir() if _U else H / 'Library/Application Support/UltraStarDeluxe2026.2.0/songs'
STOP = W / 'growth/work/aiq/STOP'; LOG = W / 'library1211/guard.log'; T0 = time.time()
FLOOR_GB = 33.5; RESUME_GB = 36.0

def log(s):
    with open(LOG, 'a') as f: f.write(time.strftime('%F %T ') + s + '\n')

def free_gb(): return min(shutil.disk_usage('/').free, shutil.disk_usage(SONGS).free) / 1e9   # songs now on the SSD, work files on internal

def lean(p):
    tmp = p.with_name('.lean_' + p.name)
    r = subprocess.run(['nice', '-n', '10', 'ffmpeg', '-v', 'error', '-y', '-i', str(p), '-an', '-vf', "scale=-2:'min(720,ih)',fps=30",
                        '-c:v', 'libx264', '-preset', 'veryfast', '-crf', '29', '-maxrate', '1400k', '-bufsize', '2800k',
                        '-pix_fmt', 'yuv420p', '-f', 'mp4', '-movflags', '+faststart', str(tmp)], capture_output=True, text=True)
    if r.returncode == 0 and 10000 < tmp.stat().st_size < p.stat().st_size:
        a, b = p.stat().st_size, tmp.stat().st_size
        os.replace(tmp, p); log('lean %s %.0f -> %.0f MB' % (p.name, a / 1e6, b / 1e6))
    else:
        tmp.unlink(missing_ok=True); log('lean skipped ' + p.name + ' ' + r.stderr[-100:])

def songs_ok(): return _U.songs_ok(SONGS) if _U else SONGS.is_dir()
seen = set()
while True:
    fg = free_gb()
    if fg < FLOOR_GB and not STOP.exists():
        STOP.write_text('library-1210 guard: free %.1f GB < %.1f' % (fg, FLOOR_GB)); log('STOP written, free %.1f GB' % fg)
    if STOP.exists() and STOP.read_text().startswith('library-1210') and fg >= RESUME_GB:
        STOP.unlink(); log('STOP removed, free %.1f GB' % fg)
    for p in ((SONGS / '_NEW_USDB').glob('*/*.mp4') if songs_ok() else []):
        try: st = p.stat()
        except OSError: continue
        if st.st_mtime > T0 - 60 and st.st_size > 35e6 and p not in seen and time.time() - st.st_mtime > 90:
            seen.add(p); lean(p)
    time.sleep(45)
