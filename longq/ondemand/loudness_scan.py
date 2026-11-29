#!/usr/bin/env python3
"""EBU R128 loudness table for the game (operator 2026-11-29: normalise loudness IN GAME, never modify audio files).

Reads every song's #MP3 (read-only), measures integrated loudness (LUFS) and true peak (dBTP) with ffmpeg ebur128 and
keeps ~/.local/share/usdx_ai/loudness.tsv: `path TAB lufs TAB tp TAB mtime`. The game (ULongqVolume.pas) turns that into
gain = -14 - lufs dB, capped so tp + gain <= -1 dBTP. A song whose mtime did not change is not measured again.

  loudness_scan.py [--limit N] [--dir SONGDIR ...]   night run (background priority, freezes while someone sings)
  loudness_scan.py --file /path/song.mp3             one file (the on-demand worker calls this after a build)
"""
import argparse, os, re, subprocess, sys, tempfile, time
from pathlib import Path

sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import usdx_state

HOME = Path(os.environ.get("HOME", "~")).expanduser()
TABLE = Path(os.environ.get("USDX_LOUDNESS_TSV", HOME / ".local/share/usdx_ai/loudness.tsv"))
FAST = False   # --fast (night window 01:00-07:00): normal priority; run_pausable still freezes ffmpeg while someone sings
SONGS = HOME / "Library/Application Support/UltraStarDeluxe2026.2.0/songs"
RE_I = re.compile(r"^\s*I:\s*(-?[\d.]+|-inf)\s+LUFS", re.M)
RE_TP = re.compile(r"^\s*Peak:\s*(-?[\d.]+|-inf)\s+dBFS", re.M)


def parse_ebur128(stderr):
    """(lufs, true_peak_dbtp) from the ffmpeg ebur128 summary (the last I: / Peak: lines), or None."""
    i = RE_I.findall(stderr)
    p = RE_TP.findall(stderr)
    if not i or not p or "inf" in i[-1] or "inf" in p[-1]:
        return None
    return float(i[-1]), float(p[-1])


def measure(path, timeout=600):
    cmd = ["ffmpeg", "-nostdin", "-hide_banner", "-nostats", "-i", str(path), "-vn", "-af", "ebur128=peak=true", "-f", "null", "-"]
    if not FAST and not usdx_state.is_singing():
        cmd = ["taskpolicy", "-b"] + cmd
    out = tempfile.TemporaryFile("w+")
    rc = usdx_state.run_pausable(cmd, timeout=timeout, stdout=subprocess.DEVNULL, stderr=out)
    out.seek(0)
    txt = out.read()
    out.close()
    return parse_ebur128(txt) if rc == 0 else None


def load():
    rows = {}
    try:
        for line in TABLE.read_text(encoding="utf-8").splitlines():
            f = line.split("\t")
            if len(f) >= 4 and not f[0].startswith("#"):
                rows[f[0]] = (f[1], f[2], f[3])
    except FileNotFoundError:
        pass
    return rows


def save(rows):
    TABLE.parent.mkdir(parents=True, exist_ok=True)
    tmp = TABLE.with_suffix(".tsv.tmp")
    tmp.write_text("".join(f"{p}\t{l}\t{t}\t{m}\n" for p, (l, t, m) in sorted(rows.items())), encoding="utf-8")
    os.replace(tmp, TABLE)


def mp3_of(txt):
    try:
        for line in txt.read_text(encoding="utf-8", errors="replace").splitlines()[:40]:
            if line.upper().startswith("#MP3:") or line.upper().startswith("#AUDIO:"):
                f = txt.parent / line.split(":", 1)[1].strip()
                if f.is_file():
                    return f
    except OSError:
        pass
    return None


def scan_file(path, rows):
    path = Path(path)
    m = str(int(path.stat().st_mtime))
    key = str(path)
    if key in rows and rows[key][2] == m:
        return "same"
    r = measure(path)
    if not r:
        return "failed"
    rows[key] = (f"{r[0]:.1f}", f"{r[1]:.1f}", m)
    return "measured"


def todo(dirs, rows):
    """mp3 files whose table row is missing or has a stale mtime (deduped, sorted)"""
    out = {}
    for d in dirs:
        for txt in sorted(d.rglob("*.txt")):
            mp3 = mp3_of(txt)
            if mp3 and str(mp3) not in out:
                r = rows.get(str(mp3))
                if not r or r[2] != str(int(mp3.stat().st_mtime)):
                    out[str(mp3)] = mp3
    return list(out.values())


def main_parallel(a, rows):
    from concurrent.futures import ThreadPoolExecutor, as_completed
    files = todo([Path(x) for x in (a.dir or [SONGS])], rows)
    if a.limit:
        files = files[:a.limit]
    print(f"{len(files)} files to measure with {a.jobs} jobs", flush=True)
    n = 0
    with ThreadPoolExecutor(a.jobs) as ex:
        fut = {ex.submit(measure, f): f for f in files}
        for f in as_completed(fut):
            try:
                r = f.result()
            except Exception as e:
                r = None
            p = fut[f]
            n += 1
            if r:
                rows[str(p)] = (f"{r[0]:.1f}", f"{r[1]:.1f}", str(int(p.stat().st_mtime)))
            print("measured" if r else "failed", p, flush=True)
            if n % 20 == 0:
                save(rows)
    save(rows)
    print(f"scanned {n}, table rows {len(rows)}")


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--limit", type=int, default=0)
    ap.add_argument("--dir", action="append")
    ap.add_argument("--file")
    ap.add_argument("--jobs", type=int, default=1)
    ap.add_argument("--fast", action="store_true")
    a = ap.parse_args()
    global FAST
    FAST = a.fast
    rows = load()
    if a.file:
        print(scan_file(a.file, rows))
        save(rows)
        return
    if a.jobs > 1:
        return main_parallel(a, rows)
    n = 0
    for d in [Path(x) for x in (a.dir or [SONGS])]:
        for txt in sorted(d.rglob("*.txt")):
            mp3 = mp3_of(txt)
            if not mp3:
                continue
            if a.limit and n >= a.limit:
                break
            try:
                r = scan_file(mp3, rows)
            except Exception as e:
                r = f"error {e}"
            if r != "same":
                n += 1
                print(r, mp3, flush=True)
                if n % 20 == 0:
                    save(rows)
    save(rows)
    print(f"scanned {n}, table rows {len(rows)}")


if __name__ == "__main__":
    main()
