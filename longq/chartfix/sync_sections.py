"""fix_1211 item 3: per-section beat correction for charts whose sections disagree on the vocal offset.
Windows of ~18 s of notes (whole lines) are correlated against the [VOC] stem activity (+-1.5 s). Confident windows give an offset;
GAP absorbs the median, each window's residual is applied as an integer beat shift to its notes and line breaks (non-relative charts only).
Accept ONLY if re-measure |global off - TARGET| <= 80 ms AND pitch-class agreement (RMVPE of the stem) improves; else nothing is written.
TARGET = -75 ms in the sync_scan sign (+ = chart early): operator gold standard sits 75-80 ms AFTER the vocal onset (F8329, Jamelia Superstar -90 on this scan).
usage (venv python): sync_sections.py --dry|--apply [--rels FILE|--only SUB]   -> sync_sections_<mode>.jsonl"""
import sys, json, re, os, shutil, subprocess, hashlib, tempfile, statistics as S
import numpy as np
from pathlib import Path
HERE = Path(__file__).parent; sys.path.insert(0, str(HERE)); from common import *
U = Path.home() / '.local/share/usdx_ai'; sys.path.insert(0, str(U / 'rapnotes')); sys.path.insert(0, str(U / 'rapmelodic'))
import librosa, mel
from usdx import Chart
HOP = 0.01; TARGET = -75; TOL = 80; WIN_S = 18.0; ML = 150
ENG = U / 'engines'

def activity(stem):
    y, sr = librosa.load(str(stem), sr=16000, mono=True)
    r = librosa.feature.rms(y=y, frame_length=640, hop_length=160)[0]
    db = 20 * np.log10(r + 1e-6); thr = max(np.percentile(db, 95) - 24, np.percentile(db, 10) + 8)
    return (db > thr).astype(np.float32)

def mask(notes, gap, b2s, N, shift_of=None):
    m = np.zeros(N, np.float32)
    for n in notes:
        b = n["b"] + (shift_of(n) if shift_of else 0)
        s = int((gap / 1000 + b * b2s) / HOP); e = int((gap / 1000 + (b + max(n["d"], 1)) * b2s) / HOP)
        if e > 0 and s < N: m[max(0, s):min(N, e)] = 1
    return m

def xc(m, a, lo, hi, maxlag):
    mm = m[lo:hi]; n = hi - lo; out = np.full(2 * maxlag + 1, np.nan)
    for i, k in enumerate(range(-maxlag, maxlag + 1)):
        s = lo + k
        if s >= 0 and s + n <= len(a): out[i] = float(np.dot(mm, a[s:s + n]))
    return out

def peak(c):
    """-> (lag_frames, confident) ; lag>0: activity later than chart => chart EARLY"""
    k = int(np.nanargmax(c)); base = np.nanmedian(c); conf = (c[k] - base) / (abs(c[k]) + 1e-9)
    return k - ML, bool(conf >= 0.08 and abs(k - ML) < ML - 5)

def measure(notes, gap, b2s, a, shift_of=None):
    """global off (ms) + per-6-section offsets, same convention as sync_scan"""
    m = mask(notes, gap, b2s, len(a), shift_of)
    if m.sum() < 300: return None
    n = len(m); f = 1 << (n + len(a)).bit_length()
    c = np.fft.irfft(np.fft.rfft(a, f) * np.conj(np.fft.rfft(m, f)), f); c = np.concatenate([c[-250:], c[:251]])
    off = int((int(np.argmax(c)) - 250) * HOP * 1000)
    idx = np.nonzero(m)[0]; ed = np.linspace(idx[0], idx[-1], 7).astype(int); secs = []
    for q in range(6):
        if m[ed[q]:ed[q + 1]].sum() < 150: continue
        secs.append(int((int(np.nanargmax(xc(m, a, ed[q], ed[q + 1], ML))) - ML) * HOP * 1000))
    return off, secs

def f0_for(p, c):
    au = p.parent / (c.hdr.get('AUDIO') or c.hdr.get('MP3') or ''); vp = p.parent / c.hdr.get('VOCALS', '')
    if not au.is_file() or not vp.is_file(): return None
    key = hashlib.sha256((str(au) + str(au.stat().st_size) + str(au.stat().st_mtime_ns)).encode()).hexdigest()[:16]
    d = U / 'chartfix/cache' / key; d.mkdir(parents=True, exist_ok=True); f = d / 'rmvpe_10ms.npz'
    if not f.exists():
        with tempfile.TemporaryDirectory() as td:
            w = Path(td) / 'v.wav'
            subprocess.run(['nice', '-n', '10', 'ffmpeg', '-v', 'error', '-i', str(vp), '-ac', '1', '-ar', '44100', str(w)], check=True)
            subprocess.run(['nice', '-n', '10', 'arch', '-arm64', str(ENG / 'RMVPE/.venv/bin/python'), str(ENG / 'wrappers/rmvpe_run.py'), 'ckpt/model.pt', str(w), str(f)], cwd=ENG / 'RMVPE', capture_output=True)
    return mel.F0(f) if f.exists() else None

def pitch_agree(txt, f0):
    with tempfile.TemporaryDirectory() as td:
        t = Path(td) / "c.txt"; t.write_text(txt, encoding="utf-8"); c = Chart(t)
    d = []
    for r in c.rows:
        if r["kind"] == "note" and r["type"] in ":*":
            j = mel.judge(f0, c.t(r["beat"]), c.t(r["beat"] + r["dur"]))
            if j["ok"]: d.append(mel.pc(j["midi"] - r["pitch"]))
    return (float((np.abs(np.array(d)) <= 1).mean()), len(d)) if len(d) >= 25 else (None, len(d))

def plan(notes, gap, b2s, a):
    """-> (gap_shift_ms, {note index: beat shift}, windows) or None"""
    by_line = {}
    for k, n in enumerate(notes): by_line.setdefault(n["ln"], []).append(k)
    wins, cur, t0 = [], [], None
    for ln in sorted(by_line):
        ks = by_line[ln]; ts = gap / 1000 + notes[ks[0]]["b"] * b2s
        if t0 is None: t0 = ts
        cur.append(ln)
        if ts - t0 >= WIN_S: wins.append(cur); cur = []; t0 = None
    if cur:
        if wins and len(cur) < 3: wins[-1] += cur
        else: wins.append(cur)
    m = mask(notes, gap, b2s, len(a)); offs = []
    for w in wins:
        ks = [k for ln in w for k in by_line[ln]]
        lo = max(0, int((gap / 1000 + notes[ks[0]]["b"] * b2s) / HOP) - 30); hi = min(len(a) - 1, int((gap / 1000 + (notes[ks[-1]]["b"] + notes[ks[-1]]["d"]) * b2s) / HOP) + 30)
        if m[lo:hi].sum() < 150: offs.append(None); continue
        lag, ok = peak(xc(m, a, lo, hi, ML)); offs.append(int(lag * HOP * 1000) if ok else None)
    good = [o for o in offs if o is not None]
    if len(good) < 3: return None
    G = S.median(good); gshift = int(round(G - TARGET))
    step = b2s * 1000; shift = {}
    for w, o in zip(wins, offs):
        d = 0 if o is None else int(round((o - G) / step))   # chart early by (o-G) more than the median -> move later
        if abs(o - G if o is not None else 0) < 100: d = 0           # only real section disagreement is moved
        for ln in w:
            for k in by_line[ln]: shift[k] = d
    return gshift, shift, offs

def apply_plan(txt, notes, lines, gshift, shift, gap):
    L = txt.splitlines(keepends=True); idx_shift = {notes[k]["i"]: d for k, d in shift.items() if d}
    cur = 0; last_note_shift = 0; out = list(L)
    for i, l in enumerate(L):
        if i in idx_shift: cur = idx_shift[i]; last_note_shift = cur
        elif l.startswith("-") and last_note_shift:
            m = re.match(r"^(-\s*)(-?\d+)(\s+-?\d+)?(\s*)$", l.rstrip("\r\n"))
            if m:
                eol = l[len(l.rstrip("\r\n")):]; out[i] = m[1] + str(int(m[2]) + last_note_shift) + (str(int(m[3]) + last_note_shift).join([" ", ""]) if m[3] else "") + m[4] + eol
            last_note_shift = 0
    for i, d in idx_shift.items():
        m = re.match(r"^([:*FRG]\s+)(-?\d+)(.*)$", L[i], re.S); out[i] = m[1] + str(int(m[2]) + d) + m[3]
    t = "".join(out)
    ng = gap + gshift; gs = ("%.2f" % ng).rstrip("0").rstrip(".")
    gm = re.search(r"^#GAP:(\s*)(-?[\d.,]+)", t, re.M)
    return t[:gm.start(2)] + (gs.replace(".", ",") if "," in gm[2] else gs) + t[gm.end(2):]

def monotone(txt):
    h, notes, _ = parse(txt); pe = None
    for n in notes:
        if pe is not None and n["b"] < pe[0]: return False
        pe = (n["b"], n["b"] + n["d"])
    return True

def run(rel, apply):
    p = SONGS / rel; txt, enc = read(p); h, notes, lines = parse(txt)
    r = dict(rel=rel)
    if h.get("RELATIVE", "").lower() == "yes": r["status"] = "RELATIVE"; return r
    bpm = float(h["BPM"].replace(",", ".")); gap = float(h.get("GAP", "0").replace(",", ".")); b2s = 60 / (bpm * 4)
    if not h.get("VOCALS") or not (p.parent / h["VOCALS"]).is_file(): r["status"] = "NO_VOC"; return r
    a = activity(p.parent / h["VOCALS"]); before = measure(notes, gap, b2s, a)
    if not before: r["status"] = "FEW"; return r
    r["before"] = before
    pl = plan(notes, gap, b2s, a)
    if not pl: r["status"] = "NO_PLAN"; return r
    gshift, shift, offs = pl; r["plan"] = dict(gshift=gshift, offs=offs, nshift=sum(1 for d in shift.values() if d), maxbeats=max(abs(d) for d in shift.values()))
    new = apply_plan(txt, notes, lines, gshift, shift, gap)
    h2, n2, _ = parse(new); g2 = float(h2["GAP"].replace(",", "."))
    after = measure(n2, g2, b2s, a); r["after"] = after
    if not after: r["status"] = "AFTER_FEW"; return r
    if not monotone(new): r["status"] = "NOT_MONOTONE"; return r
    f0 = f0_for(p, Chart(p)); 
    if f0 is None: r["status"] = "NO_F0"; return r
    pa0, n0 = pitch_agree(txt, f0); pa1, n1 = pitch_agree(new, f0); r["pitch"] = [pa0, pa1]
    if abs(after[0] - TARGET) > TOL: r["status"] = "REJECT_OFF"; return r
    if pa0 is None or pa1 is None or pa1 <= pa0: r["status"] = "REJECT_PITCH"; return r
    if apply:
        b = BK / rel; b.parent.mkdir(parents=True, exist_ok=True)
        if not b.exists(): shutil.copy2(p, b)
        tmp = p.with_name(p.name + ".lsfixtmp"); tmp.write_bytes(new.encode(enc)); os.replace(tmp, p)
        if p.with_suffix(".reading").exists(): subprocess.run([sys.executable, str(Path.home() / "src/USDX/longq/reading_gen.py"), str(p), "--force"], capture_output=True)
    r["status"] = "APPLIED" if apply else "OK_DRY"; return r

if __name__ == "__main__":
    ap = "--apply" in sys.argv
    if not songs_ok(): sys.exit("songs folder dangling (SSD missing)")
    if ap and subprocess.run(["pgrep", "-x", "ultrastardx"], capture_output=True).stdout.strip(): sys.exit("game running")
    rels = [l.strip() for l in open(sys.argv[sys.argv.index("--rels") + 1]) if l.strip()] if "--rels" in sys.argv else json.load(open(HERE / "sync_fix_lists.json"))["flagged"]
    rels = [x[0] if isinstance(x, list) else x for x in rels]
    skip = ("Tears Dry On Their", "Beat It", "Jolene", "Friends In Low", "KATSEYE - Gabriela")
    out = open(HERE / ("sync_sections_apply.jsonl" if ap else "sync_sections_dry.jsonl"), "w")
    for rel in rels:
        if any(s in rel for s in skip) or "_QUICK" in rel: continue
        if "--only" in sys.argv and sys.argv[sys.argv.index("--only") + 1].lower() not in rel.lower(): continue
        try: r = run(rel, ap)
        except Exception as e: r = dict(rel=rel, status="ERR " + repr(e)[:100])
        out.write(json.dumps(r, ensure_ascii=False) + "\n"); out.flush(); print(r["status"], rel[:60], r.get("before"), r.get("after"), r.get("pitch"), flush=True)
