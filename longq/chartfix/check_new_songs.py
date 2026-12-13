#!/usr/bin/env python3
"""check_new_songs.py QUEUE.tsv... : operator 12-12 "make sure they work then open usdx". For each queued artist/title, find its
installed chart(s) under the songs dir and run validate_edited.check (headers, audio present, notes, line grammar) plus an audio
length check (chart end <= audio + 2 s). Prints OK/BAD/MISSING per song; exit 1 if any BAD."""
import sys, re, json, subprocess
from pathlib import Path
sys.path.insert(0, str(Path(__file__).parent)); import validate_edited as V, usdx_songs_dir as U
sys.path.append(str(Path.home() / "Desktop/COD/scripts")); import usdx_originals as OG  # #16221
def norm(s): return re.sub(r"[^a-z0-9]", "", s.lower())
def audio_len(p):
    try: return float(subprocess.run(["ffprobe", "-v", "0", "-show_entries", "format=duration", "-of", "csv=p=0", str(p)], capture_output=True, text=True, timeout=20).stdout.strip())
    except Exception: return None
def chart_end(txt):
    h, notes, lines = V.parse(txt)
    bpm = float(h.get("BPM", "0").replace(",", ".")); gap = float(h.get("GAP", "0").replace(",", "."))
    last = max((int(l.split()[1]) + int(l.split()[2]) for l in txt.splitlines() if re.match(r"^[:*FRG]\s", l)), default=0)
    return gap / 1000 + last * 60 / (bpm * 4) if bpm else None
def main(qs):
    songs = U.songs_dir(); dirs = [d for d in songs.rglob("*") if d.is_dir() and list(d.glob("*.txt"))]; bad = 0
    for q in qs:
        for l in Path(q).read_text().splitlines():
            if l.count("\t") < 1: continue
            a, t = l.split("\t")[:2]
            if OG.problem(a, t): print(f"BAD {OG.problem(a, t)}  {a} - {t}"); bad += 1; continue
            ka, kt = norm(a)[:5], norm(t.split("(")[0])[:14]
            hits = [d for d in dirs if kt in norm(d.name) and ka in norm(d.name) and "_QUICK" not in str(d)]
            if not hits: print(f"MISSING {a} - {t}"); continue
            for d in hits:
                for p in d.glob("*.txt"):
                    errs = V.check(p) or []
                    txt, _ = V.read(p); h, _, _ = V.parse(txt); au = d / (h.get("MP3") or h.get("AUDIO") or "")
                    end, alen = chart_end(txt), audio_len(au) if au.is_file() else None
                    if end and alen and end > alen + 2: errs.append(f"chart ends {end:.0f}s > audio {alen:.0f}s")
                    print(("BAD " + "; ".join(errs) if errs else "OK ") + f"  {p.relative_to(songs)}"); bad += bool(errs)
    return 1 if bad else 0
if __name__ == "__main__": sys.exit(main(sys.argv[1:]))
