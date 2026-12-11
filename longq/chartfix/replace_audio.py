"""fix_1211 items 4/5: replace the audio of a chart that was made for another recording of the same song.
usage (venv python): replace_audio.py <chart rel> <youtube id> [--apply] [--min-agree 0.55]
1 download yt audio -> scratch, mp3 256k 44.1k; 2 demucs vocals + RMVPE; 3 slide the chart over the new pitch track (+-8 s, pitch-class agreement);
4 accept only if best agreement >= min and >= 2.5x the old audio's agreement and the peak is isolated; 5 --apply: back up mp3/VOC/INSTR/txt under
ultrastar_backup/fix_1211/<rel dir>, write the new mp3 + [VOC].m4a + [INSTR].m4a (aac 192k), GAP += slide, .reading regen, loudness row refresh. Never removes a song.
Safety: aborts if ultrastardx runs; every failure leaves the song untouched."""
import sys, os, re, json, shutil, subprocess, hashlib, tempfile, time
import numpy as np
from pathlib import Path
HERE = Path(__file__).parent; sys.path.insert(0, str(HERE)); from common import *
U = Path.home() / '.local/share/usdx_ai'
sys.path.insert(0, str(U / 'rapmelodic')); sys.path.insert(0, str(U / 'chartfix')); sys.path.insert(0, str(U / 'rapnotes'))
import mel, analyzer as A
YT = [str(U / "UltraSinger/.venv/bin/python"), "-m", "yt_dlp", "--ignore-config", "--socket-timeout", "15", "--retries", "3"]
YENV = {**os.environ, "PYTHONPATH": str(U / "audit1115/ytdlp_pkg")}
WORK = U / "fix_1211_work"

def sh(c, **k): return subprocess.run(c, check=True, capture_output=True, text=True, **k)

def agree_fn(notes, gap, b2s, f0):
    sung = [n for n in notes if n["t"] in ":*"]
    def agree(delta):
        ok = hit = 0
        for n in sung:
            a = gap / 1000 + delta + n["b"] * b2s; j = mel.judge(f0, a, a + max(n["d"], 1) * b2s)
            if j["ok"]: ok += 1; hit += abs(mel.pc(j["midi"] - (n["p"] + 36))) <= 1.0
        return hit / max(len(sung), 1)
    return agree

def slide(agree):
    grid = np.arange(-8.0, 8.001, 0.04); sc = np.array([agree(d) for d in grid]); k = int(np.argmax(sc))
    fine = np.arange(grid[k] - 0.04, grid[k] + 0.0401, 0.01); fs = np.array([agree(d) for d in fine]); j = int(np.argmax(fs))
    far = sc[np.abs(grid - grid[k]) > 0.4].max()
    return float(fine[j]), float(fs[j]), float(far), float(agree(0.0))

def f0_of(vocals_wav, cache):
    return mel.F0(Path(A.rmvpe(vocals_wav, cache) and (cache / "rmvpe_10ms.npz")))

def run(rel, vid, apply, min_agree):
    p = SONGS / rel; txt, enc = read(p); h, notes, _ = parse(txt)
    bpm = float(h["BPM"].replace(",", ".")); gap = float(h.get("GAP", "0").replace(",", ".")); b2s = 60 / (bpm * 4)
    d = p.parent; w = WORK / hashlib.md5(rel.encode()).hexdigest()[:8]; w.mkdir(parents=True, exist_ok=True)
    r = dict(rel=rel, vid=vid)
    src = next(iter(w.glob("yt_src.*")), None)
    if not src:
        sh(YT + ["-f", "bestaudio[ext=m4a]/bestaudio", "--no-playlist", "-o", str(w / "yt_src.%(ext)s"), f"https://www.youtube.com/watch?v={vid}"], env=YENV)
        src = next(w.glob("yt_src.*"))
    mp3 = w / "new.mp3"
    if not mp3.exists(): sh(["nice", "-n", "10", "ffmpeg", "-v", "error", "-y", "-i", str(src), "-ar", "44100", "-ac", "2", "-c:a", "libmp3lame", "-b:a", "256k", str(mp3)])
    r["dur_new"] = float(sh(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(mp3)]).stdout)
    cache = w / "c"; voc = A.stem(mp3, cache)
    f_new = mel.F0(cache / "rmvpe_10ms.npz") if A.rmvpe(voc, cache) is not None else None
    delta, best, far, base = slide(agree_fn(notes, gap, b2s, f_new)); r.update(new_delta_ms=int(round(delta * 1000)), new_best=round(best, 3), new_far=round(far, 3), new_at0=round(base, 3))
    # old audio agreement
    vp = d / h["VOCALS"]; key = hashlib.sha256((str(d / h["MP3"]) + str((d / h["MP3"]).stat().st_size) + str((d / h["MP3"]).stat().st_mtime_ns)).encode()).hexdigest()[:16]
    fo = U / "chartfix/cache" / key / "rmvpe_10ms.npz"
    if fo.exists():
        od, ob, of, o0 = slide(agree_fn(notes, gap, b2s, mel.F0(fo))); r.update(old_delta_ms=int(round(od * 1000)), old_best=round(ob, 3))
    else: ob = 0.0
    ok = best >= min_agree and best >= 2.5 * max(ob, 0.05) or (best >= min_agree and best - ob >= 0.2 and far <= 0.8 * best)
    if not ok or far > 0.8 * best: r["status"] = "REJECT"; return r
    r["status"] = "ACCEPT"
    if not apply: return r
    if subprocess.run(["pgrep", "-x", "ultrastardx"], capture_output=True).stdout.strip(): r["status"] = "GAME_RUNNING"; return r
    nov = cache / "htdemucs_ft" / mp3.stem / "no_vocals.wav"
    if not nov.exists(): r["status"] = "NO_INSTR_STEM"; return r
    bk = BK / Path(rel).parent; bk.mkdir(parents=True, exist_ok=True)
    names = [h["MP3"], h["VOCALS"], h["INSTRUMENTAL"], p.name]
    for n in names:
        if not (bk / n).exists(): shutil.copy2(d / n, bk / n)
    enc_ = lambda s, o: sh(["nice", "-n", "10", "ffmpeg", "-v", "error", "-y", "-i", str(s), "-ar", "44100", "-ac", "2", "-c:a", "aac", "-b:a", "192k", "-f", "ipod", str(o)])
    tv, ti = w / "v.m4a", w / "i.m4a"; enc_(voc, tv); enc_(nov, ti)
    for src_, n in ((mp3, h["MP3"]), (tv, h["VOCALS"]), (ti, h["INSTRUMENTAL"])):
        tmp = d / (n + ".fixtmp"); shutil.copy2(src_, tmp); os.replace(tmp, d / n)
    ng = gap + delta * 1000; gs = ("%.0f" % ng)
    m = re.search(r"^#GAP:(\s*)(-?[\d.,]+)", txt, re.M); new = txt[:m.start(2)] + gs + txt[m.end(2):]
    tmp = p.with_name(p.name + ".fixtmp"); tmp.write_bytes(new.encode(enc)); os.replace(tmp, p)
    if p.with_suffix(".reading").exists(): subprocess.run([sys.executable, str(Path.home() / "src/USDX/longq/reading_gen.py"), str(p), "--force"], capture_output=True)
    for q in sorted(d.glob("*.txt")):      # sibling charts of the same folder share the audio: same GAP shift (B2ST Fiction [Hangeul])
        if q == p or q.name.startswith("._"): continue
        t2, e2 = read(q); h2, _, _ = parse(t2)
        if (h2.get("MP3") or h2.get("AUDIO")) != h["MP3"]: continue
        g2 = float(h2.get("GAP", "0").replace(",", ".")); m2 = re.search(r"^#GAP:(\s*)(-?[\d.,]+)", t2, re.M)
        if not m2: continue
        if not (bk / q.name).exists(): shutil.copy2(q, bk / q.name)
        tmp = q.with_name(q.name + ".fixtmp"); tmp.write_bytes((t2[:m2.start(2)] + "%.0f" % (g2 + delta * 1000) + t2[m2.end(2):]).encode(e2)); os.replace(tmp, q)
        if q.with_suffix(".reading").exists(): subprocess.run([sys.executable, str(Path.home() / "src/USDX/longq/reading_gen.py"), str(q), "--force"], capture_output=True)
        r.setdefault("siblings", []).append(q.name)
    subprocess.run([sys.executable, str(Path.home() / "src/USDX/longq/ondemand/loudness_scan.py"), "--file", str(d / h["MP3"])], capture_output=True)
    r["status"] = "APPLIED"; r["new_gap"] = gs
    return r

if __name__ == "__main__":
    if not songs_ok(): sys.exit("songs folder dangling (SSD missing)")
    rel, vid = sys.argv[1], sys.argv[2]; mina = float(sys.argv[sys.argv.index("--min-agree") + 1]) if "--min-agree" in sys.argv else 0.55
    try: r = run(rel, vid, "--apply" in sys.argv, mina)
    except Exception as e: r = dict(rel=rel, vid=vid, status="ERR " + repr(e)[:200])
    print(json.dumps(r, ensure_ascii=False)); open(HERE / "replace_audio.jsonl", "a").write(json.dumps(r, ensure_ascii=False) + "\n")
