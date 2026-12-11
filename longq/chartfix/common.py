"""shared chart parse for lyrics-sync-1210 (operator 2026-12-10). Read-only helpers."""
import re
from pathlib import Path
H = Path.home()
import sys as _s; _s.path.insert(0, "/Users/longnguyen/src/USDX/longq/chartfix")
try:
    import usdx_songs_dir as _U
except Exception:
    _U = None
SONGS = _U.songs_dir() if _U else H / "Library/Application Support/UltraStarDeluxe2026.2.0/songs"   # SongDir1 (SSD)
BK = H / ".local/state/ultrastar_backup/fix_1211"
NOTE = re.compile(r"^([:*FRG])\s+(-?\d+)\s+(-?\d+)\s+(-?\d+)\s?(.*)$")
def read(p):
    raw = Path(p).read_bytes()
    if raw.startswith(b"\xef\xbb\xbf"): enc = "utf-8-sig"
    else: enc = "utf-8"
    try: txt = raw.decode(enc)
    except UnicodeDecodeError:
        try: enc = "cp1252"; txt = raw.decode(enc)
        except UnicodeDecodeError: enc = "latin-1"; txt = raw.decode(enc)
    return txt, enc
def songs_ok():
    """False when SONGS is a symlink whose target is missing (SSD unplugged): every writer skips, never makes an internal fallback folder."""
    return _U.songs_ok(SONGS) if _U else SONGS.is_dir()
def charts():
    if not songs_ok(): print("songs folder is a dangling symlink (SSD missing): skipping", flush=True); return
    for p in sorted(SONGS.rglob("*.txt")):
        if p.name.startswith("._"): continue
        yield p
def parse(txt):
    h = {}; notes = []; player = 1; lines = txt.splitlines(); line_no = 0
    for i, l in enumerate(lines):
        l2 = l.rstrip("\r\n")
        if l2.startswith("#") and ":" in l2:
            k, v = l2[1:].split(":", 1); h.setdefault(k.strip().upper(), v.strip()); continue
        if re.fullmatch(r"P\s*\d", l2.strip()): player = int(l2.strip()[1:]); continue
        m = NOTE.match(l2)
        if m: notes.append(dict(i=i, t=m[1], b=int(m[2]), d=int(m[3]), p=int(m[4]), txt=m[5], pl=player, ln=line_no))
        elif l2.startswith("-"): line_no += 1
    return h, notes, lines
