#!/usr/bin/env python3
"""Tokenless AI-chart queue runner (no LLM). 2026-11-09.

usage: ai_queue.py <queue.tsv> [--limit N] [--dry-run] [--force]
queue.tsv: one row per song, tab-separated: artist <TAB> title <TAB> source [<TAB> yt_audio_id]
  source = local audio path (copied, never modified) or "yt" (official audio found via yt-dlp).
  Lines starting with # are skipped.

Per row:
  1. USDB check: usdb.search -> step2_match.pick; a hit installs the HUMAN chart via step2_build.build
     into _NEW_USDB (no AI build).
  2. else: audio (copy local file / yt-dlp official audio: "- Topic" or artist channel, duration sane),
     lrclib synced lyrics (prep.py), build_chart.py (MPS), validate, official-only video
     (channel must be the artist / artist VEVO / "- Topic" is audio-only so never video),
     cover, install into _NEW_AI/<Artist> - <Title> (AI)/, CHANGES.csv ledger row (new_ai, verified=no).
  3. status JSON per song: growth/work/aiq/<slug>/status.json (+ one line in growth/work/aiq/runs.jsonl).
--dry-run: every step runs into the work dir, but nothing is installed, no human chart is fetched
           into the library and no ledger row is written.
CPU: reads ~/.config/cpu-governor/mode each step. LIMIT -> heavy steps run under `nice -n 10` and
     songs run strictly one at a time; FULL -> same order, normal priority. Heavy models use MPS
     (analyzer.stem device "mps", MMS aligner picks mps when available).
Japanese: lyrics with kana get kanji -> hiragana (priority/ja_kana.py; MAC-ONLY: Apple /usr/bin/python3 + pyobjc
     tokenizer; on other hosts the step is skipped and kanji syllables stay unaligned) and #LANGUAGE:Japanese.
Launch (needs the arm64 venv: step2_build imports scipy):
  python3 ~/scripts/detach_run.py --name usdx-ai-queue -- arch -arm64 ~/.local/share/usdx_ai/UltraSinger/.venv/bin/python <this> <queue.tsv> ...
"""
import os, sys, re, json, time, shutil, subprocess, argparse, traceback
from pathlib import Path

BIN = Path(__file__).resolve().parent
sys.path.insert(0, str(BIN))
from common import LIVE, G, YTARGS, norm, _U  # noqa: E402

HOME = Path.home()
PRIO = Path(G) / "work" / "priority"           # builder + helpers
BUILDER = PRIO / "build_chart.py"
VPY = HOME / ".local/share/usdx_ai/UltraSinger/.venv/bin/python"
WORK = Path(G) / "work" / "aiq"
GOV = HOME / ".config/cpu-governor/mode"
DEST = Path(LIVE) / "_NEW_AI"
# operator 2026-11-10 ("stage, not delete"): only request queues build into the live library; every other queue
# (queue_full.tsv and any bulk crawl) builds into staged_songs/_NEW_AI, picked into the game from report/staged.html
STAGED_DEST = HOME / ".local/share/usdx_ai/staged_songs/_NEW_AI"
REQUEST_QUEUE = re.compile(r"^(queue_request|queue_nip|requests_|r\d+\.tsv|q\d+\.tsv)")
_REQ = None


def requested(artist, title):
    """row matches an operator ask in requests.tsv (same matcher as find_song / stage_songs.py)"""
    global _REQ
    if _REQ is None:
        _REQ = []
        try:
            for i, l in enumerate(open(HOME / ".local/share/usdx_ai/requests.tsv", encoding="utf-8")):
                p = l.rstrip("\n").split("\t")
                if i and len(p) >= 3: _REQ.append((p[1], p[2]))
        except OSError: pass
        # usdx-requests-1115: tracks of operator-approved watched playlists (watched_playlists.txt, fetched nightly by
        # playlist_watch.py into watched_tracks.tsv: artist, title, playlist_id, uri, first_seen) are explicit asks too
        try:
            for l in open(WORK / "watched_tracks.tsv", encoding="utf-8"):
                p = l.rstrip("\n").split("\t")
                if len(p) >= 2 and not l.startswith("#"): _REQ.append((p[0], p[1]))
        except OSError: pass
    import find_song as f_
    return any(f_.tnorm(rt) and f_.tnorm(rt) in f_.tnorm(title) and any(x[:5] in f_.norm(artist) for x in f_.artist_tokens(ra)) for ra, rt in _REQ)


_BLOCK = None


def blocked(artist):
    """operator artist blocklist (growth/work/aiq/blocklist.tsv, col 1 = artist prefix, case-insensitive; usdx-requests-1115,
    operator 11-15 "remove aidn. songs"): a blocked artist is never built or installed from any source"""
    global _BLOCK
    if _BLOCK is None:
        _BLOCK = []
        try:
            for l in open(WORK / "blocklist.tsv", encoding="utf-8"):
                if l.strip() and not l.startswith("#"): _BLOCK.append(l.split("\t")[0].strip().lower())
        except OSError: pass
    a = (artist or "").strip().lower()
    return next((b for b in _BLOCK if b and a.startswith(b)), None)


YTID = re.compile(r"^[A-Za-z0-9_-]{11}$")


def row_opts(col4):
    """queue column 4 = optional YouTube id, else a free-text note (2026-11-15: notes like "drain/lean iconic 11-15" were
    passed to yt-dlp as video ids). Note flags: REBUILD = build even if a chart with this artist/title is already in the
    library (wrong-song rebuilds); EARLY_MAX=NN = per-row onset gate (operator-requested, marked in the ledger)."""
    c = (col4 or "").strip(); tok = c.split()[0].rstrip(";,") if c else ""
    ytid = tok if YTID.match(tok) else ""
    m = re.search(r"\bEARLY_MAX=(\d+(?:\.\d+)?)", c)
    return ytid, dict(rebuild=bool(re.search(r"\bREBUILD\b", c)), early_max=float(m.group(1)) if m else None)


def dest_for(queue, artist, title):
    if os.environ.get("AIQ_DEST") == "live" or REQUEST_QUEUE.match(Path(queue).name) or requested(artist, title): return DEST
    return STAGED_DEST


def gov_mode():
    try: return GOV.read_text().split()[0]
    except Exception: return "LIMIT"


def heavy(cmd):
    """prefix for compute-heavy subprocesses, decided per call from the governor mode"""
    return (["nice", "-n", "10"] if gov_mode() != "FULL" else []) + cmd


def sh(cmd, timeout=3600, **kw):
    r = subprocess.run(cmd, capture_output=True, text=True, timeout=timeout, **kw)
    return r


def slug(a, t): return re.sub(r"[^A-Za-z0-9]+", "_", f"{a}_{t}").strip("_")[:80]


def safe(s): return re.sub(r'[\\/:*?"<>|]+', "", s).strip()[:120]


class Status:
    def __init__(self, d, artist, title):
        self.p = d / "status.json"; self.s = dict(artist=artist, title=title, steps=[], started=time.strftime("%F %T"))
    def step(self, name, **kw):
        self.s["steps"].append(dict(step=name, t=time.strftime("%T"), **kw)); self.s.update(kw.get("set", {}))
        self.flush(); print(f"  [{name}] " + json.dumps({k: v for k, v in kw.items() if k != "set"}, ensure_ascii=False)[:300], flush=True)
    def done(self, status, **kw):
        self.s.update(status=status, finished=time.strftime("%F %T"), **kw); self.flush()
        with open(WORK / "runs.jsonl", "a") as f: f.write(json.dumps(self.s, ensure_ascii=False) + "\n")
    def flush(self): self.p.write_text(json.dumps(self.s, indent=1, ensure_ascii=False))


# ---------------- 1. USDB ----------------
def usdb_check(artist, title, st, dry):
    import usdb, step2_match
    arts = [a.strip() for a in re.split(r",|&| feat\.? | ft\.? | x ", artist) if a.strip()]
    t = step2_match.clean_title(title)
    try:
        rows, _ = usdb.search("", t)
        m = step2_match.pick(rows, arts, t)
        if not m:
            rows, _ = usdb.search(arts[0], "")
            m = step2_match.pick(rows, arts, t)
    except Exception as e:
        st.step("usdb", err=str(e)[-200:]); return None
    # 2026-11-13 chatsongs-1112: clean_title drops "(Remix)", so "Cooler Than Me (Remix)" matched the plain USDB chart.
    # A version tag (remix/live/acoustic/...) in the ask must also be in the USDB title, else it is a different song.
    vt = re.findall(r"\b(remix|live|acoustic|unplugged|version|edit|mix)\b", title, re.I)
    if m and vt and not all(re.search(r"\b%s\b" % v, str(m.get("title", "")), re.I) for v in vt):
        st.step("usdb", hit=False, usdb=m, skipped="version tag %s not in USDB title" % vt); return None
    st.step("usdb", hit=bool(m), usdb=m)
    if not m: return None
    if dry: return dict(status="usdb_hit_dry", usdb=m)
    import step2_build
    rec = dict(sid=slug(artist, title), artists=arts, name=title, ms=240000, usdb=m)
    try:
        usdb.login(); res = step2_build.build(rec)
    except Exception as e:  # 2026-12-11 lib1211: usdb down mid-run (login max retries) failed ~80 rows; fall through to the AI build
        st.step("usdb_install", err=str(e)[-200:]); return dict(status="usdb_unreachable", usdb=m)
    st.step("usdb_install", result=res)
    return dict(status="usdb_" + res.get("status", "?"), usdb=m, install=res)


USDB_DONE = ("usdb_ok", "usdb_exists", "usdb_hit_dry")


def usdb_falls_through(u):
    """2026-12-11 lib1211: only an installed/existing human chart ends the row; any other usdb outcome (no audio source,
    unreachable, txt/audio failure, error) continues into the AI build instead of failing the row."""
    return not u or u.get("status") not in USDB_DONE


# ---------------- 2. audio ----------------
# ASK6765_113008 (ask #6859 "ADD THOSE SONGS"): artists whose official uploads sit on a channel not named after them.
# Frank Ocean = "Blonded": 9 watched-playlist songs failed 11-29 with "no official audio on YouTube".
# ASK6845_1207 (ask #6845): Drain Gang uploads sit on "drain gang"; Thaiboy's Diamonds on Yung Lean's channel.
OFFICIAL_CHANNELS = {"frank ocean": ("blonded",), "bladee": ("drain gang",), "ecco2k": ("drain gang",),
                     "thaiboy digital": ("drain gang", "yung lean")}


def is_official_channel(a1, ch):
    chn = norm(ch)
    if chn in OFFICIAL_CHANNELS.get(a1, ()): return True
    return ch.lower().endswith(" - topic") and a1 in chn or chn == a1 or chn == a1 + " vevo" or chn.replace(" ", "") == a1.replace(" ", "")


def yt_official_audio(artist, title):
    a1 = norm(artist.split(",")[0]); tt = norm(title)
    r = sh(["yt-dlp", *YTARGS, "--flat-playlist", "--print", "%(id)s\t%(duration)s\t%(channel)s\t%(title)s",
            f"ytsearch10:{artist} {title} official audio"], timeout=180)
    for l in r.stdout.splitlines():
        p = l.split("\t")
        if len(p) < 4: continue
        vid, d, ch, ti = p
        official = is_official_channel(a1, ch)
        try: d = float(d)
        except Exception: d = 0
        if official and tt in norm(ti) and 60 <= d <= 600 and not re.search(r"\b(live|remix|sped|slowed|instrumental|karaoke|cover)\b", ti, re.I):
            return vid, ch, ti, d
    return None


def get_audio(sd, artist, title, source, ytid, st):
    if source and source != "yt":
        src = Path(os.path.expanduser(source))
        if not src.is_file(): raise RuntimeError(f"source missing: {src}")
        return src, f"local:{src}"
    if ytid: pick = (ytid, "?", "row", 0)
    else:
        pick = yt_official_audio(artist, title)
        if not pick: raise RuntimeError("no official audio on YouTube")
    st.step("yt_audio", vid=pick[0], channel=pick[1], yt_title=pick[2], dur=pick[3])
    r = sh(["yt-dlp", *YTARGS, "-f", "bestaudio[ext=m4a]/bestaudio", "-o", str(sd / "yt_src.%(ext)s"), "--no-playlist",
            f"https://www.youtube.com/watch?v={pick[0]}"], timeout=900)
    f = [x for x in sd.glob("yt_src.*") if not x.name.endswith(".part")]
    if not f: raise RuntimeError("yt-dlp audio failed: " + r.stderr[-200:])
    return f[0], f"yt:{pick[0]} ({pick[1]})"


# ---------------- 3. build + validate ----------------
def japanese_prep(sd, st):
    """kana in the lyrics -> chart is Japanese: kanji rewritten to hiragana (one note per kana)"""
    try: txt = json.loads((sd / "lrclib.json").read_text()).get("syncedLyrics") or ""
    except Exception: return False
    if not re.search(r"[\u3040-\u30ff]", txt): return False
    r = sh(["/usr/bin/python3", str(PRIO / "ja_kana.py"), str(sd)], timeout=120) if Path("/usr/bin/python3").exists() else None
    st.step("japanese", kanji_to_kana=(r.stdout.strip().splitlines() or ["?"])[-1] if r and r.returncode == 0 else "skipped (no pyobjc)")
    return True


def build(sd, artist, title, st, ja=False):
    lid = "none"
    env = dict(os.environ, PYTORCH_ENABLE_MPS_FALLBACK="1", **({"V3_LANG": "ja"} if ja else {}))
    r = sh(heavy(["arch", "-arm64", str(VPY), str(BUILDER), str(sd), artist, title, lid]), timeout=7200, env=env)
    (sd / "build.log").write_text(r.stdout[-20000:] + "\n--- stderr ---\n" + r.stderr[-20000:])
    if r.returncode != 0 or not (sd / "chart.txt").exists():
        raise RuntimeError("build failed: " + r.stderr.strip().splitlines()[-1][-200:] if r.stderr.strip() else "build failed")
    return json.loads((sd / "build.json").read_text())


def validate(sd, b, early_max=None):
    """structural + quality gates; returns list of problems (empty = ok)"""
    probs = []
    L = (sd / "chart.txt").read_text(encoding="utf-8").splitlines()
    hdr = {l[1:].split(":", 1)[0] for l in L if l.startswith("#")}
    for k in ("TITLE", "ARTIST", "BPM", "GAP", "MP3", "LANGUAGE"):
        if k not in hdr: probs.append(f"missing #{k}")
    prev = -1; n = 0
    for l in L:
        if l[:1] in ":*RFG":
            p = l.split(" ", 4); s, d = int(p[1]), int(p[2]); n += 1
            if s < prev or d < 1: probs.append(f"overlap at {l!r}"); break
            prev = s + d
    if L[-1].strip() != "E": probs.append("no E terminator")
    if n < 40: probs.append(f"only {n} notes")
    o = b.get("onset", {})
    em = early_max if early_max is not None else float(os.environ.get("AIQ_EARLY_MAX", "20"))  # operator-requested songs may run with a looser gate (marked in the ledger)
    if o.get("early_pct") is not None and o["early_pct"] > em: probs.append(f"early starts {o['early_pct']}% > {em:g}%")
    if b.get("anchored_pct", 100) < 5: probs.append(f"lyrics anchored only {b.get('anchored_pct')}%")
    return probs


# ---------------- 4. video (official only) ----------------
def official_video(sd, artist, title, st):
    # a network timeout in the video search never fails the song: it installs cover-only (2026-11-09, 1-800-FUCKOFF)
    try: return _official_video(sd, artist, title, st)
    except Exception as e:
        st.step("video", err=str(e)[-160:], result="none (cover only, video step error)"); return None


def _official_video(sd, artist, title, st):
    a1 = norm(artist.split(",")[0])
    r = sh(["yt-dlp", *YTARGS, "--flat-playlist", "--print", "%(id)s\t%(duration)s\t%(title)s",
            f"ytsearch8:{artist} {title} official music video"], timeout=180)
    tried = []
    for l in r.stdout.splitlines()[:8]:
        p = l.split("\t")
        if len(p) < 3 or norm(title) not in norm(p[2]): continue
        if re.search(r"\b(live|lyric|lyrics|audio|visualizer|cover|reaction|remix|sped|slowed|fan|awards?|bbmas?|billboard|grammys?|vmas?|amas|concert|unplugged|acoustic|performance|session|festival|tiny desk|snl)\b", p[2], re.I): continue
        info = sh(["yt-dlp", *YTARGS, "--print", "%(channel)s|%(uploader_id)s", f"https://www.youtube.com/watch?v={p[0]}"], timeout=180).stdout.strip()
        ch, _, upl = info.partition("|")
        chn, upn = norm(ch), norm(upl.lstrip("@"))
        ok = chn == a1 or chn == a1 + " vevo" or chn.replace(" ", "") in (a1.replace(" ", ""), a1.replace(" ", "") + "vevo") or upn.replace(" ", "") == a1.replace(" ", "")
        tried.append(dict(vid=p[0], channel=ch, uploader_id=upl, official=ok))
        if not ok: continue
        r2 = sh(heavy(["arch", "-arm64", str(VPY), str(PRIO / "video.py"), p[0], str(sd)]), timeout=1800)
        try: m = json.loads((sd / "video.json").read_text())
        except Exception: m = {}
        tried[-1].update(lock=m.get("lock"), videogap=m.get("videogap"), static=m.get("static"))
        if m.get("lock") and not m.get("static"):
            st.step("video", tried=tried, set=dict(video=p[0]))
            return dict(vid=p[0], channel=ch, uploader_id=upl, videogap=m["videogap"], file=m["src"])
    st.step("video", tried=tried, result="none (cover only)")
    return None


# ---------------- per song ----------------
def run_song(artist, title, source, ytid, dry, force, queue="", opts=None):
    opts = opts or {}
    sd = WORK / slug(artist, title); sd.mkdir(parents=True, exist_ok=True)
    dest = dest_for(queue, artist, title)
    st = Status(sd, artist, title); st.step("start", governor=gov_mode(), dry=dry, dest=("live" if dest == DEST else "staged"), opts=opts)
    if blocked(artist): st.done("blocked", block=blocked(artist)); return st.s
    base = safe(f"{artist} - {title}"); live = dest / f"{base} (AI)"
    if not force and (list(live.glob("*.txt")) or list((DEST / f"{base} (AI)").glob("*.txt")) or list((STAGED_DEST / f"{base} (AI)").glob("*.txt"))):
        st.done("exists", folder=str(live)); return st.s
    try:  # operator 2026-11-10: confirm we don't already have it (library by #ARTIST/#TITLE) or a GitHub human chart first
        import find_song
        fs = find_song.lookup(artist, title, usdb_ok=False)
        lib = [x for x in fs["library"] if not x.startswith(f"_NEW_AI/{base} (AI")]
        st.step("lookup", library=lib[:5], github=fs["github"][:5])
        if lib and not force and not opts.get("rebuild"): st.done("in_library", library=lib[:5]); return st.s
        gh_hit = fs["github"][:5] if not force and not opts.get("rebuild") else []
    except Exception as e_: st.step("lookup", err=str(e_)[-200:]); gh_hit = []
    try:
        u = usdb_check(artist, title, st, dry)
        # 2026-11-29 headless: a USDB hit whose audio fetch fails (yt format error) used to end the row; the on-demand backfill of
        # Ariana Grande - 7 rings stopped at usdb_no_audio_source. Fall through to the AI build instead (local/yt audio below).
        if u and usdb_falls_through(u): st.step("usdb_fallthrough", reason=u["status"]); u = None
        if u: st.done(u["status"], **{k: v for k, v in u.items() if k != "status"}); return st.s
        # 2026-11-15: USDB (full install: audio, cover, video) is checked before a GitHub txt-only hit stops the row
        # (Sugababes - About You Now stopped at github_hit although USDB #1817 has it)
        if gh_hit: st.done("github_hit", github=gh_hit); return st.s
        src, how = get_audio(sd, artist, title, source, ytid, st)
        r = sh(["python3", str(PRIO / "prep.py"), str(sd), str(src), artist, title], timeout=600)
        st.step("prep", audio=how, lrclib=(r.stdout.strip().splitlines() or ["?"])[-1])
        if r.returncode != 0: raise RuntimeError("prep failed: " + r.stderr[-200:])
        b = build(sd, artist, title, st, ja=japanese_prep(sd, st))
        st.step("build", notes=b["notes"], R=b["R"], language=b["language"], key=b.get("key", {}).get("name"),
                early_pct=b["onset"]["early_pct"], anchored_pct=b["anchored_pct"], lyrics=b["lyrics_source"])
        probs = validate(sd, b, opts.get("early_max"))
        st.step("validate", problems=probs)
        if probs: st.done("validate_fail", problems=probs); return st.s
        v = official_video(sd, artist, title, st)
        r = sh(["zsh", str(PRIO / "cover.sh"), str(sd), artist, title, str(sd / "src.mp3"), v["vid"] if v else ""], timeout=600)
        st.step("cover", out=r.stdout.strip()[-200:], ok=(sd / "cover.jpg").exists())
        if not (sd / "cover.jpg").exists(): raise RuntimeError("no cover")
        if dry:
            st.done("dry_run_ok", would_install=str(live), video=v); return st.s
        args = ["zsh", str(PRIO / "install_new.sh"), str(sd), base] + ([("%.3f" % v["videogap"]), v["file"]] if v else [])
        r = sh(args, timeout=600, env={**os.environ, "USDX_AI_DEST": str(dest)}); st.step("install", out=r.stdout.strip()[-300:], rc=r.returncode)
        if r.returncode != 0: raise RuntimeError("install failed: " + r.stderr[-200:])
        vdesc = f"MV official {v['channel']} {v['vid']} VIDEOGAP {v['videogap']:.3f}" if v else "no official MV (cover only)"
        if opts.get("early_max") is not None: vdesc += f"; per-row onset gate EARLY_MAX={opts['early_max']:g} (operator request)"
        if opts.get("rebuild"): vdesc += "; REBUILD row (replaces a wrong chart)"
        r = sh(["python3", str(PRIO / "log_change.py"), str(sd), artist, title, base, "new_ai", f"{vdesc}; source {how}; runner ai_queue.py"])
        st.step("ledger", line=r.stdout.strip()[-300:])
        if (sd / "chart_romaji.txt").exists():  # builder V3_ROMAJI sibling, installed by reinstall.sh
            import csv
            with open(HOME / ".local/share/usdx_ai/CHANGES.csv", "a", newline="") as f:
                csv.writer(f).writerow([time.strftime("%F"), artist, f"{title} (romaji)", f"_NEW_AI/{base} (AI romaji)", "new_ai_romaji",
                                        "romaji sibling: identical notes/timing, syllables romanized by romaji.py; media hardlinked", "", "same timing as AI chart", "no"])
            st.step("romaji", folder=f"{base} (AI romaji)")
        if (sd / "chart_kanji.txt").exists():  # builder V3_KANJI sibling (Japanese), installed by reinstall.sh
            import csv
            with open(HOME / ".local/share/usdx_ai/CHANGES.csv", "a", newline="") as f:
                csv.writer(f).writerow([time.strftime("%F"), artist, f"{title} (kanji)", f"_NEW_AI/{base} (AI kanji)", "new_ai_kanji",
                                        "kanji sibling: identical notes/timing, original kanji with readings on first kana (kanji.py); media hardlinked", "", "same timing as AI chart", "no"])
            st.step("kanji", folder=f"{base} (AI kanji)")
        try:  # disk (operator 2026-11-09, 62 GB free): instrumental stem is rebuild-only cache; vocals + f0/SOME/rms stay
            cd_ = Path(b.get("cache_dir", "")); nv = [x for x in cd_.glob("htdemucs_ft/*/no_vocals.wav")] if b.get("cache_dir") else []
            for x in nv: x.unlink()
            if nv: st.step("stems", dropped=[str(x) for x in nv])
        except Exception as e_: st.step("stems", err=str(e_)[-120:])
        try:  # bonus notes on every new song (operator #5953 "and bonus in AI lyrics"; 126 songs had none by 12-07)
            r = sh(["python3", "apply.py", "--ship", "--missing", "--nof0-ok", "--only", base], timeout=600, cwd=HOME / ".local/share/usdx_ai/golden")
            st.step("bonus", rc=r.returncode, out=(r.stdout if r.returncode == 0 else r.stderr).strip()[-200:])
        except Exception as e_: st.step("bonus", err=str(e_)[-120:])
        st.done("installed", folder=str(live), video=v)
    except Exception as e:
        st.done("error", err=str(e)[-400:], tb=traceback.format_exc()[-1500:])
    return st.s


def error_runs_24h(artist, title):
    f = WORK / "runs.jsonl"; n = 0; cut = time.time() - 86400
    if not f.exists(): return 0
    for l in f.read_text(encoding="utf-8", errors="replace").splitlines()[-5000:]:
        try: r = json.loads(l)
        except Exception: continue
        if r.get("artist") != artist or r.get("title") != title or not str(r.get("status", "")).startswith("error"): continue
        t = r.get("finished") or r.get("started")
        try: ts = time.mktime(time.strptime(str(t)[:19].replace("T", " "), "%Y-%m-%d %H:%M:%S"))
        except Exception: ts = time.time()
        if ts >= cut: n += 1
    return n


def dangling_songs():
    """coordinator 2026-12-11: songs live on the SSD; a symlink with a missing target means unplugged. Never build into an internal fallback."""
    return not (_U.songs_ok(Path(LIVE)) if _U else Path(LIVE).exists())


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("queue"); ap.add_argument("--limit", type=int, default=10**9)
    ap.add_argument("--dry-run", action="store_true"); ap.add_argument("--force", action="store_true")
    a = ap.parse_args()
    if dangling_songs():
        print("songs folder is a dangling symlink (SSD missing): not building", flush=True); return
    WORK.mkdir(parents=True, exist_ok=True)
    rows = []
    for l in Path(a.queue).read_text(encoding="utf-8").splitlines():
        if not l.strip() or l.startswith("#"): continue
        p = l.split("\t") + ["", ""]
        yid, opts = row_opts(p[3])
        rows.append((p[0].strip(), p[1].strip(), p[2].strip() or "yt", yid, opts))
    # operator 2026-11-12: "dont consider those sources above anymore unless i tell you explicitly" (his playlists:
    # kpop_i_acc_know, set4ever, ugset4ever, nostalgia, genz_bangers, A, Spotify/Apple imports). Only his explicit asks build.
    if not REQUEST_QUEUE.match(Path(a.queue).name) and os.environ.get("AIQ_ALLOW_PLAYLIST") != "1":
        n0 = len(rows); rows = [r for r in rows if requested(r[0], r[1])]
        print(f"request-only: {n0 - len(rows)} playlist rows skipped (operator 11-12)", flush=True)
    nb = [r for r in rows if blocked(r[0])]
    if nb: rows = [r for r in rows if not blocked(r[0])]; print(f"blocklist: {len(nb)} rows skipped ({', '.join(sorted({r[0] for r in nb}))})", flush=True)
    print(f"queue {len(rows)} rows; running {min(len(rows), a.limit)}; dry={a.dry_run}; governor={gov_mode()}", flush=True)
    for artist, title, source, ytid, opts in rows[:a.limit]:
        sh_ = os.environ.get("AIQ_STOP_HOUR")  # night-only extra workers: stop claiming new songs at this local hour
        if sh_ and time.localtime().tm_hour == int(sh_): print("stop hour reached", flush=True); break
        if (WORK / "STOP").exists(): print("STOP file", flush=True); break
        if dangling_songs(): print("songs folder dangling (SSD missing): stop", flush=True); break
        # parallel workers on one TSV (operator 2026-11-09: throughput): a song is claimed with an O_EXCL lock
        # holding the worker pid; a lock whose pid is dead is stale and taken over
        sd_ = WORK / slug(artist, title); sd_.mkdir(parents=True, exist_ok=True); lk = sd_ / ".claim"
        try: fd = os.open(lk, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
        except FileExistsError:
            try: os.kill(int(lk.read_text() or 0), 0); continue  # another live worker has it
            except (ProcessLookupError, ValueError): lk.unlink(missing_ok=True); fd = os.open(lk, os.O_CREAT | os.O_EXCL | os.O_WRONLY)
            except PermissionError: continue
        os.write(fd, str(os.getpid()).encode()); os.close(fd)
        try: done_ = json.loads((sd_ / "status.json").read_text()).get("status") if (sd_ / "status.json").exists() else None
        except Exception: done_ = None
        if done_ and done_ not in ("dry_run_ok",) and not done_.startswith("error") and not a.force: continue  # finished in an earlier run (lock kept)
        # lead-1112 2026-11-12: errors retried every 2 min forever (underscores - Innuendo: 286 full builds, ~0.5 GB/h of
        # stems, disk under floor). Cap: >= 3 error runs in the last 24 h -> skip until --force or a day passes.
        if done_ and done_.startswith("error") and not a.force and error_runs_24h(artist, title) >= 3:
            continue
        print(f"== {artist} - {title}", flush=True)
        s = run_song(artist, title, source, ytid, a.dry_run, a.force, a.queue, opts)
        print(f"   -> {s.get('status')} {s.get('err', '')}", flush=True)


if __name__ == "__main__":
    main()
