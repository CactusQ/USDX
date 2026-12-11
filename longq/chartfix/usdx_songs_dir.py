"""One resolver for every chartfix / library / lyrics-sync songs writer (coordinator 2026-12-11: songs live on the SSD, SongDir1 in the game's config.ini).
songs_dir()  : SongDir1 (if set) else the default <data>/songs path. Returns a Path; may not exist.
songs_ok(p)  : True only if p is an existing folder AND is not the empty internal default (a real, empty dir there means the library moved away:
               never write into it, never fall back to it). A missing volume (unplugged SSD) is not ok -> callers skip and log.
rekey_table(): rewrite a path-keyed TSV (loudness.tsv) from one songs prefix to another, atomically. Stdlib only."""
import os
from pathlib import Path

DATA = Path(os.environ.get("USDX_DATA", Path.home() / "Library/Application Support/UltraStarDeluxe2026.2.0"))

def songs_dir(data=None):
    data = Path(data) if data else DATA
    sect = ""
    try:
        for line in (data / "config.ini").read_text(encoding="utf-8", errors="replace").splitlines():
            s = line.strip()
            if s.startswith("["): sect = s.lower()
            elif sect == "[directories]" and s.lower().startswith("songdir1="):
                v = s.split("=", 1)[1].strip()
                if v: return Path(v).expanduser()
                break
    except OSError:
        pass
    return data / "songs"

def songs_ok(p=None, data=None):
    data = Path(data) if data else DATA
    p = Path(p) if p else songs_dir(data)
    if not p.is_dir(): return False
    internal = data / "songs"
    if p == internal and not p.is_symlink() and not any(p.iterdir()): return False
    return True

def rekey_table(tsv, old_prefix, new_prefix):
    """-> rows changed. Idempotent; keeps unknown rows; atomic replace."""
    tsv = Path(tsv); n = 0; out = []
    for l in tsv.read_text(encoding="utf-8").splitlines(keepends=True):
        if l.startswith(old_prefix): l = new_prefix + l[len(old_prefix):]; n += 1
        out.append(l)
    if n:
        tmp = tsv.with_name(tsv.name + ".rekeytmp"); tmp.write_text("".join(out), encoding="utf-8"); os.replace(tmp, tsv)
    return n

if __name__ == "__main__":   # usdx_songs_dir.py rekey <tsv> <old_prefix> <new_prefix> | show
    import sys
    if sys.argv[1:2] == ["rekey"]: print(rekey_table(*sys.argv[2:5]))
    else: print(songs_dir(), songs_ok())
