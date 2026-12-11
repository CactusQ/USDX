#!/usr/bin/env python3
"""Scored-chart backfill for on-demand songs (operator 2026-11-29).

Every quick lyrics-only chart in songs/_QUICK_LYRICS (marked by .ondemand.json without "scored") is rebuilt by the
existing ai_queue.py pipeline (real pitched notes, REBUILD row so the quick folder does not count as "already in the
library"). The scored chart then REPLACES the quick files IN PLACE in the same folder (same .txt and .mp3 names, so a
running game needs no restart: the sing path re-reads the chart file), and the temporary _NEW_AI folder is removed.

usage:  backfill.py --night   build pending songs until 08:00 local (LaunchAgent com.longnguyen.usdx-backfill, 01:20)
        backfill.py --now     build pending songs now (idle in-session; runs niced + background QoS)
        backfill.py --apply <quick-folder> <ai-folder>   only the in-place replace step (tested)
Host: Mac only (arm64 venv, MPS). Reads/writes under $HOME. Never touches ai_queue.py or the priority scripts.
"""
import argparse, json, os, re, shutil, subprocess, sys, time
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import usdx_state
from pathlib import Path

HOME = Path.home()
AI = HOME / ".local/share/usdx_ai"
OD = AI / "ondemand"
DATA = Path(os.environ.get("USDX_DATA", HOME / "Library/Application Support/UltraStarDeluxe2026.2.0"))
QUEUE_BIN = AI / "growth/bin/ai_queue.py"
VPY = AI / "UltraSinger/.venv/bin/python"
WORK = AI / "growth/work/aiq"
STOP_HOUR = 8
MAX_TRIES = 2


def header_value(lines, key):
    for l in lines:
        if l.upper().startswith("#" + key + ":"):
            return l.split(":", 1)[1].strip()
    return ""


def set_header(lines, key, value):
    """replace (or insert after #TITLE) a header line; header ends at the first non-# line"""
    out, done = [], False
    for l in lines:
        if not done and l.upper().startswith("#" + key + ":"):
            out.append(f"#{key}:{value}")
            done = True
        else:
            out.append(l)
    if not done:
        out.insert(min(2, len(out)), f"#{key}:{value}")
    return out


def pending(out_dir=None):
    """[(quick folder, meta dict)] for on-demand songs that still have the quick chart"""
    import ondemand   # F15668: SongDir1 aware, never the internal folder when the library volume is missing
    out_dir = out_dir or ondemand.quick_dir()
    res = []
    if out_dir is None:
        return res
    for d in sorted(out_dir.glob("* (quick)")):
        mf = d / ".ondemand.json"
        if not mf.exists():
            continue
        try:
            meta = json.loads(mf.read_text(encoding="utf-8"))
        except Exception:
            continue
        failed = str(meta.get("scored")).startswith("error:") and int(meta.get("tries") or 0) < MAX_TRIES   # 12-07: a timeout was final
        if not meta.get("scored") or failed or str(meta.get("scored")) in ("skipped:usdb_no_audio_source", "skipped:error"):   # fixed 2026-11-29: retry
            res.append((d, meta))
    return res


def apply_scored(quick, ai):
    """Replace the quick chart in `quick` by the scored chart from `ai`, keeping the quick file names. Returns the txt path."""
    q_txt = next(quick.glob("*.txt"))
    a_txt = next(p for p in sorted(ai.glob("*.txt")) if "romaji" not in p.name.lower() and "kanji" not in p.name.lower())
    lines = a_txt.read_text(encoding="utf-8", errors="replace").splitlines()
    q_lines = q_txt.read_text(encoding="utf-8", errors="replace").splitlines()
    q_mp3 = header_value(q_lines, "MP3")
    a_mp3 = ai / header_value(lines, "MP3")
    if not a_mp3.is_file():
        raise RuntimeError("scored chart has no audio file")
    tmp = quick / (q_mp3 + ".new")
    shutil.copyfile(a_mp3, tmp)
    os.replace(tmp, quick / q_mp3)             # same name, new inode: a loaded preview keeps its old file
    lines = set_header(lines, "MP3", q_mp3)
    lines = set_header(lines, "COVER", header_value(q_lines, "COVER") or "cover.jpg")
    vid = header_value(lines, "VIDEO")
    if vid and (ai / vid).is_file():
        shutil.copyfile(ai / vid, quick / vid)
    elif vid:
        lines = [l for l in lines if not l.upper().startswith("#VIDEO:")]
    tmp = q_txt.with_suffix(".txt.new")
    tmp.write_text("\n".join(lines) + "\n", encoding="utf-8")
    os.replace(tmp, q_txt)
    return q_txt


def mark(quick, meta, **kw):
    meta.update(kw)
    (quick / ".ondemand.json").write_text(json.dumps(meta, indent=1, ensure_ascii=False), encoding="utf-8")


def library_copy(artist, title):
    """a scored chart of the same song already in the library (not the quick folder, not _QUICK_LYRICS), or None.
    2026-11-29: Ariana Grande - 7 rings was requested although 'Ariana Grande - 7 Rings' (USDB human chart) is in the library."""
    try:
        sys.path.insert(0, str(QUEUE_BIN.parent))
        import find_song
        lib = find_song.lookup(artist, title, usdb_ok=False)["library"]
    except Exception:
        return None
    lib = [x for x in lib if not x.startswith("_QUICK_LYRICS/") and not x.startswith("_REQUESTED/")]
    return lib[0] if lib else None


def local_audio(quick):
    """the quick folder's own audio (already downloaded): ai_queue then needs no YouTube download"""
    try:
        q_txt = next(quick.glob("*.txt"))
        f = quick / header_value(q_txt.read_text(encoding="utf-8", errors="replace").splitlines(), "MP3")
        return f if f.is_file() else None
    except StopIteration:
        return None


def build_one(quick, meta, night=False):
    artist, title = meta["artist"], meta["title"]
    lib = library_copy(artist, title)
    if lib:
        mark(quick, meta, scored="in_library:" + lib)
        return "in_library"
    src = local_audio(quick)
    # 2026-11-29: Frank Ocean - Thinkin Bout You built a valid scored chart (419 notes) and then died at "no cover" because the
    # cover lookup failed that night; the quick folder already has one. Seed it (cover.sh only overwrites on success).
    slug_ = re.sub(r"[^A-Za-z0-9]+", "_", f"{artist}_{title}").strip("_")[:80]
    if (quick / "cover.jpg").is_file():
        (WORK / slug_).mkdir(parents=True, exist_ok=True)
        if not (WORK / slug_ / "cover.jpg").exists():
            shutil.copyfile(quick / "cover.jpg", WORK / slug_ / "cover.jpg")
    q = OD / "requests_od_backfill.tsv"          # name matches ai_queue REQUEST_QUEUE: installs into the live _NEW_AI
    q.write_text(f"{artist}\t{title}\t{src or 'yt'}\tREBUILD\n", encoding="utf-8")
    # 12-07 (#6846): under taskpolicy -b Frost Children - Creep hit the 3 h timeout on 12-02 (same clamp as caveat 6130)
    cmd = ([] if night else ["taskpolicy", "-b"]) + ["nice", "-n", "10", "arch", "-arm64", str(VPY), str(QUEUE_BIN), str(q), "--limit", "1", "--force"]
    # transport aware (operator 2026-11-29): the whole job freezes while the game is on the singing screen
    usdx_state.run_pausable(cmd, timeout=3 * 3600, env={**os.environ, "AIQ_DEST": "live", "AIQ_STOP_HOUR": str(STOP_HOUR)})
    slug = re.sub(r"[^A-Za-z0-9]+", "_", f"{artist}_{title}").strip("_")[:80]
    st = json.loads((WORK / slug / "status.json").read_text())
    if st.get("status") != "installed":
        mark(quick, meta, scored="skipped:" + str(st.get("status")))
        return st.get("status")
    ai = Path(st["folder"])
    apply_scored(quick, ai)
    shutil.rmtree(ai, ignore_errors=True)
    mark(quick, meta, scored=time.strftime("%F %T"))
    return "scored"


def run(night):
    done = 0
    for quick, meta in pending():
        if night and not (1 <= time.localtime().tm_hour < STOP_HOUR):
            print("outside the night window"); break
        print(f"backfill {quick.name}", flush=True)
        try:
            print("  ->", build_one(quick, meta, night), flush=True)
        except Exception as e:
            print("  -> error", e, flush=True)
            mark(quick, meta, scored="error:" + str(e)[-80:], tries=int(meta.get("tries") or 0) + 1)
        done += 1
    return done


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--night", action="store_true")
    ap.add_argument("--now", action="store_true")
    ap.add_argument("--apply", nargs=2, metavar=("QUICK", "AI"))
    a = ap.parse_args()
    if a.apply:
        print(apply_scored(Path(a.apply[0]), Path(a.apply[1])))
    elif a.night or a.now:
        run(a.night)
        if a.night:  # #5850 "cover arts still missing": new songs get art the same night
            subprocess.run([sys.executable, str(Path(__file__).resolve().parents[1] / "cover_upgrade.py")], timeout=3600)
    else:
        ap.print_help()


if __name__ == "__main__":
    main()
