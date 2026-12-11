"""lyrics-sync-1210 new-chart loop (operator 12-10: re-run every check on each chart the library agent lands). Run via detach_run, no LaunchAgent.
Every 5 min: charts with a NEW note-body hash (header edits ignored) and mtime > 2 min -> fix_struct (unmask/zero-len/overlap/junk/tilde), sync scan + GAP fix,
lyricref dry then apply (AI charts), f2r3 rap fix. Stops when library-1210.md no longer starts with 'STATUS: OPEN' and nothing is pending, or after 10 h."""
import sys, json, time, hashlib, subprocess, os, glob
from pathlib import Path
here = Path(__file__).parent; sys.path.insert(0, str(here))
from common import *; import fix_struct
ST = here / "watch_state.json"; LIB = Path.home() / ".local/share/usdx_ai/handoff/library-1210.md"
seen = json.load(open(ST)) if ST.exists() else {}
def body(p):
    try: return hashlib.md5("\n".join(l for l in read(p)[0].splitlines() if not l.startswith("#")).encode()).hexdigest()
    except Exception: return None
if not seen:   # baseline = everything present at first start (covered by the bulk pass)
    seen = {str(p.relative_to(SONGS)): body(p) for p in charts()}; json.dump(seen, open(ST, "w"))
VENV = str(Path.home() / ".venvs/librosa/bin/python"); t0 = time.time(); R = lambda *a: subprocess.run(list(a), capture_output=True, text=True)
while True:
    if subprocess.run(['pgrep', '-x', 'ultrastardx'], capture_output=True).stdout.strip(): time.sleep(300); continue   # fix_1211: never write song files while the game runs
    new = []
    for p in charts():
        rel = str(p.relative_to(SONGS))
        if "_QUICK_LYRICS" in rel or time.time() - p.stat().st_mtime < 120: continue
        h = body(p)
        if h and seen.get(rel) != h: new.append((rel, p, h))
    if new:
        print(time.strftime("%T"), "new/changed charts:", len(new), flush=True)
        for rel, p, h in new: fix_struct.process(p, True)
        fix_struct.snapshot(f"watch_new struct fix {len(new)} charts")
        rels = here / "watch_rels.txt"; rels.write_text("\n".join(r for r, _, _ in new))
        outf = here / f"sync_new_{int(time.time())}.jsonl"
        R("nice", "-n", "5", VENV, str(here / "sync_scan.py"), "0", "1", "--rels", str(rels), "--out", str(outf))
        if outf.exists(): print(R(sys.executable, str(here / "sync_fix.py"), "--apply", "--min-age", "120", "--files", str(outf)).stdout[-300:], flush=True)
        for rel, p, h in new:
            if "_NEW_AI" in rel or "_NEW_USDB" in rel:
                R(sys.executable, str(here / "f2r3.py"), "--ship", "--only", rel)
        # lyric refs: dry on the new charts, then apply (AI/USDB only)
        sys.path.insert(0, str(Path.home() / ".local/share/usdx_ai/growth/work/lyricref")); import lyricref
        for rel, p, h in new:
            try: r = lyricref.run(p, False, verbose=False)
            except Exception as e: r = dict(chart=str(p), status="error", err=repr(e)[:100])
            r["t"] = time.strftime("%F %T"); open(here / "ref_dry_new.jsonl", "a").write(json.dumps(r, ensure_ascii=False) + "\n")
            if r.get("status") == "dry" and "_NEW_AI" in rel:
                Path(here / "watch_one.txt").write_text(rel); R(sys.executable, str(here / "apply_ref.py"), "--rels", str(here / "watch_one.txt"))
        for rel, p, h in new: seen[rel] = body(p) or h
        json.dump(seen, open(ST, "w"))
        # operator 12-10 post-build loop: stale .reading (md5), tags + playlists for new songs
        U = Path.home() / ".local/share/usdx_ai"
        R(sys.executable, str(U / "growth/bin/censor_slurs.py"), "--apply")   # n-word only
        R("/bin/zsh", str(U / "bin/reading_refresh.sh"))
        for a in (["python3", str(U / "forktags/apply_tags.py"), "--apply", "--playlists"], ["python3", str(U / "forktags/goldies.py"), "--apply"]):
            try: subprocess.run(a, capture_output=True, text=True, timeout=1800)
            except Exception as e: print("post-step failed", a[1], e, flush=True)
        R("/bin/zsh", str(U / "bin/reading_refresh.sh"))   # apply_tags re-md5s readings, refresh again catches any left stale
        fix_struct.snapshot(f"watch_new sync/rap/ref/tags {len(new)} charts")
    open_ = LIB.read_text().split("\n")[0].startswith("STATUS: OPEN") or R("pgrep", "-f", "queue_request_library1210").returncode == 0   # builds still running (operator 12-10)
    if (not open_ and not new) or time.time() - t0 > 36000: print("WATCHDONE", flush=True); break
    time.sleep(300)
