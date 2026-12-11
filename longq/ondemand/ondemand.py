#!/usr/bin/env python3
"""On-demand "lyrics-only" karaoke song builder for the longq UltraStar fork (operator 2026-11-29).

A song that is not in the library is asked for in the game's search screen (Enter on "Not in library").
The game appends "<epoch>\t<query>" to ~/.local/share/usdx_ai/ondemand/requests.tsv; this worker (LaunchAgent
com.longnguyen.usdx-ondemand, WatchPaths on that file) turns each request into a playable karaoke song:

  1 resolve  lrclib free-text search -> artist, title, duration, synced lyrics (must exist)
  2 audio    YouTube search (duration-matched to lrclib, official/Topic channel first) -> yt-dlp bestaudio
  3 lyrics   priority/prep.py (existing pipeline step: 44.1k mp3 + duration-matched lrclib.json + uncensor repair)
  4 chart    lyric lines -> USDX txt, ONE FREESTYLE ('F') note per word, timed inside each line by letter count.
             Freestyle notes are never scored: karaoke only, no pitch scoring. Only the n-word is masked by priority/censor.py
             (operator 12-10: only the n-word is censored; every other lyric word stays uncensored).
  5 cover    Deezer / iTunes official art (existing cover_*.py), else generated artwork from artist+title colours
  6 install  songs/_QUICK_LYRICS/<Artist - Title (quick)>/ (staged, then atomically renamed so the game never sees a half folder)

State the game polls (~1 s): ondemand/state.tsv, one row per request, tab separated:
  id, status(queued|working|ready|failed), query, info, epoch, step(download|lyrics|chart|cover|done), pct(0-100), eta_s
  info = absolute .txt path when ready, else the failure reason / "Artist - Title" while building.
  The same data per request as JSON: ondemand/<id>.json {id, query, artist, title, status, step, pct, eta_s, error, txt, updated}.  The full scored chart is a later upgrade: every ready song is also
  appended to ondemand/requests_ondemand_upgrade.tsv (ai_queue.py queue format, NOT run automatically).

usage:  ondemand.py --once                 process every pending request (LaunchAgent entry)
        ondemand.py --request "<query>"    append a request (same as pressing Enter in the game)
        ondemand.py --suggest "<q>"        write suggest.tsv (downloadable songs for the search box; spawned by the game)
        ondemand.py --build "<query>" [--out DIR]   build one song into DIR (default scratch), print per-step seconds; no state
Host notes: Mac-only today (needs the usdx_ai pipeline + arm64 venv python for yt-dlp deps); every path comes from $HOME.
Tests: ondemand/test_ondemand.py (pure functions, no network)."""
import argparse, errno, fcntl, hashlib, json, os, re, shutil, subprocess, sys, tempfile, threading, time, unicodedata, urllib.parse, urllib.request
from pathlib import Path
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import usdx_state

HOME = Path.home()
AI = HOME / ".local/share/usdx_ai"
OD = AI / "ondemand"
REQ, STATE = OD / "requests.tsv", OD / "state.tsv"
UPGRADE = OD / "requests_ondemand_upgrade.tsv"
PRIO = Path(os.environ.get("USDX_PRIO", AI / "growth/work/priority"))   # env seams (USDX_PRIO/USDX_YTDLP/USDX_LRCLIB_URL): test_e2e.py
DATA = Path(os.environ.get("USDX_DATA", HOME / "Library/Application Support/UltraStarDeluxe2026.2.0"))
SONGS = DATA / "songs"
LRCLIB = os.environ.get("USDX_LRCLIB_URL", "https://lrclib.net")


sys.path.insert(0, str(Path(__file__).resolve().parent.parent / "chartfix"))
import usdx_songs_dir as sd1          # the ONE songs-dir resolver (coordinator 2026-12-11), not a second copy


def songdir1(data=None):
    """config.ini [Directories] SongDir1 ('' when unset), via the shared resolver."""
    d = sd1.songs_dir(data or DATA)
    return "" if d == Path(data or DATA) / "songs" else str(d)


def quick_dir():
    """Where new on-demand charts go: <songs dir>/_QUICK_LYRICS, songs dir = SongDir1 else <data>/songs. None = skip and log:
    the volume/folder is missing, or the default folder is an empty real dir (the library moved away). NEVER falls back to the
    internal folder (operator 2026-12-11 F15668: the SSD is the only copy of the library)."""
    d = sd1.songs_dir(DATA)
    return d / "_QUICK_LYRICS" if sd1.songs_ok(d, DATA) else None


def songs_ready(p=None):
    """False when the songs folder is a symlink whose target is missing (SSD unplugged): writers skip and log, never create an
    internal fallback folder (coordinator 2026-12-11: the SSD is the only copy)."""
    p = Path(p) if p else SONGS
    return not (p.is_symlink() and not p.exists())
VPY = AI / "UltraSinger/.venv/bin/python"
YTPKG = AI / "audit1115/ytdlp_pkg"
BPM = 300.0                      # sec per beat = 15 / BPM = 0.05 s
SPB = 15.0 / BPM
DISK_FLOOR = 30 * 1024 ** 3
BAD_TITLE = re.compile(r"\b(live|remix|sped|slowed|reverb|instrumental|karaoke|cover|nightcore|8d|reaction|tutorial)\b", re.I)


def norm(s):
    # 12-10: keep Hangul/kana/CJK (the old ascii fold dropped them, so "IU 좋은 날" never matched "Good day (좋은 날)")
    s = "".join(c for c in unicodedata.normalize("NFKD", s) if not unicodedata.combining(c))
    s = unicodedata.normalize("NFC", s).lower()
    s = re.sub(r"\(.*?\)|\[.*?\]", " ", s)
    return re.sub(r"[\W_]+", " ", s).strip()


def alt_titles(title):
    """the title plus each bracketed alternate ("Good day (좋은 날)" -> {"good day", "좋은 날"})"""
    return [norm(title)] + [norm(a or b) for a, b in re.findall(r"\((.*?)\)|\[(.*?)\]", title)]


def clean_title(artist, title):
    """lrclib has records titled "Artist - Song": drop the artist prefix."""
    title = title.strip()
    for a in {artist.strip(), artist.split(",")[0].strip()}:
        m = re.match(rf"^{re.escape(a)}\s*[-\u2013\u2014:]\s*(.+)$", title, re.I)
        if m:
            return m[1].strip()
    return title


def req_id(query):
    return hashlib.sha1(norm(query).encode()).hexdigest()[:10]


def safe(s):
    return re.sub(r'[\\/:*?"<>|]+', "", s).strip()[:120]


# ---------------------------------------------------------------- state
def read_state():
    rows = {}
    if STATE.exists():
        for ln in STATE.read_text(encoding="utf-8").splitlines():
            p = ln.split("\t")
            if len(p) >= 5:
                rows[p[0]] = (p + ["", "0", "0"])[:8] if len(p) < 8 else p[:8]
    return rows


def write_state(rows):
    OD.mkdir(parents=True, exist_ok=True)
    tmp = STATE.with_suffix(".tmp")
    tmp.write_text("".join("\t".join(r) + "\n" for r in rows.values()), encoding="utf-8")
    tmp.replace(STATE)


EVENTS = OD / "events.tsv"


def record_event(rid, status, text):
    """Persistent 'unseen' queue the game drains at a calm moment (operator 2026-11-29: never miss a result because he was
    in the game, never distract him while singing). One row: epoch, id, status, text."""
    OD.mkdir(parents=True, exist_ok=True)
    with open(EVENTS, "a", encoding="utf-8") as f:
        f.write(f"{int(time.time())}\t{rid}\t{status}\t{' '.join(str(text).split())}\n")


def game_in_front():
    """True when UltraStar is the frontmost app (lsappinfo needs no automation permission, nothing can pop up)."""
    try:
        asn = subprocess.run(["lsappinfo", "front"], capture_output=True, text=True, timeout=5).stdout.strip()
        if not asn:
            return False
        out = subprocess.run(["lsappinfo", "info", "-only", "name", asn], capture_output=True, text=True, timeout=5).stdout
        return "ultrastar" in out.lower()
    except Exception:
        return False


def notify(title, text):
    """macOS notification (operator 2026-11-29: he must see the end of a request even outside the game). Never raises.
    Skipped while the game is frontmost: the game shows its own small toast at the next calm moment."""
    if os.environ.get("USDX_OD_QUIET") or not shutil.which("osascript") or game_in_front() or usdx_state.is_singing():
        return
    q = lambda x: str(x).replace("\\", " ").replace('"', "'")[:160]
    try:
        subprocess.run(["osascript", "-e", f'display notification "{q(text)}" with title "{q(title)}"'], timeout=10,
                       capture_output=True)
    except Exception:
        pass


def friendly_reason(err):
    e = str(err).lower()
    if "lyrics" in e:
        return "no synced lyrics"
    if "youtube" in e or "yt-dlp" in e:
        return "no matching audio"
    if "disk" in e:
        return "disk is full"
    if "already built" in e:
        return "it is already in your library"
    return "something went wrong"


def read_json(rid):
    try:
        return json.loads((OD / f"{rid}.json").read_text(encoding="utf-8"))
    except (OSError, ValueError):
        return {}


def set_state(rows, rid, status, query, info="", step="", pct=0, eta=0, **extra):
    """Update the row the game polls and the per-request JSON. info = reason or label; never contains tabs/newlines."""
    info = info.replace("\t", " ").replace("\n", " ")[:300]
    rows[rid] = [rid, status, query.replace("\t", " "), info, str(int(time.time())), step, str(int(pct)), str(int(eta))]
    write_state(rows)
    j = {**read_json(rid), **dict(id=rid, query=query, status=status, step=step, pct=int(pct), eta_s=int(eta),
         error=info if status == "failed" else "", txt=info if status == "ready" else "", updated=int(time.time()), **extra)}
    tmp = OD / f"{rid}.json.tmp"
    tmp.write_text(json.dumps(j, ensure_ascii=False), encoding="utf-8")
    tmp.replace(OD / f"{rid}.json")


# step -> (start pct, end pct, typical seconds from 7 measured builds)
STEPS = {"download": (0, 60, 8.0), "lyrics": (60, 88, 5.0), "chart": (88, 93, 1.0), "cover": (93, 99, 2.0)}


class Progress:
    """Publishes step + pct + eta for one request (throttled to 4 writes/s)."""
    def __init__(self, rows=None, rid=None, query="", label=""):
        self.rows, self.rid, self.query, self.label = rows, rid, query, label
        self.t0, self.last, self.step, self.pct = time.time(), 0.0, "download", 0

    def update(self, step, frac=0.0, force=False):
        lo, hi, _ = STEPS[step]
        self.step, self.pct = step, int(lo + (hi - lo) * max(0.0, min(1.0, frac)))
        now = time.time()
        if self.rows is None or (not force and now - self.last < 0.25):
            return
        self.last = now
        el = now - self.t0
        eta = el * (100 - self.pct) / self.pct if self.pct >= 15 and el > 2 else max(1.0, sum(v[2] for v in STEPS.values()) - el)
        set_state(self.rows, self.rid, "working", self.query, self.label, self.step, self.pct, eta)


def add_request(query):
    OD.mkdir(parents=True, exist_ok=True)
    query = " ".join(query.split())
    if not norm(query):
        return None
    with open(REQ, "a", encoding="utf-8") as f:
        f.write(f"{int(time.time())}\t{query}\n")
    return req_id(query)


# ---------------------------------------------------------------- resolve (lrclib)
def lrclib_search(query):
    u = LRCLIB + "/api/search?" + urllib.parse.urlencode({"q": query})
    return json.load(urllib.request.urlopen(urllib.request.Request(u, headers={"User-Agent": "usdx-ondemand/1.0"}), timeout=30))


def pick_candidate(query, results):
    """Best lrclib record for a free-text query: synced lyrics, title fully inside the query, artist inside the query when
    the query has one; remix/live/etc. only when the query asks for it. Returns record or None."""
    q = set(norm(query).split())
    want_tag = {m.lower() for m in BAD_TITLE.findall(query)}
    best = None
    for i, r in enumerate(results):
        if not r.get("syncedLyrics") or not r.get("duration"):
            continue
        art_, tit_ = clean_record(q, r)
        aa = set(norm(art_).split())
        tt = next((set(v.split()) for v in alt_titles(tit_) if v and set(v.split()) <= q), None)
        if not tt:
            continue
        if {m.lower() for m in BAD_TITLE.findall((r.get("trackName") or "") + " " + (r.get("albumName") or ""))} - want_tag:
            continue
        a_hit = len(aa & q) / len(aa) if aa else 0
        cover = len((tt | aa) & q) / max(1, len(q))
        if a_hit < 0.5 and cover < 0.6:
            continue
        score = (a_hit >= 0.5, cover, -i)
        if best is None or score > best[0]:
            best = (score, r)
    return best[1] if best else None


SUGGEST = OD / "suggest.tsv"


JUNK_TITLE = re.compile(r"\.(flac|mp3|wav|m4a)\b|/|\bside [ab]\b|\((?:mp3|explicit|clean|official|audio)[^)]*\)", re.I)


def clean_record(query_tokens, r):
    """(artist, title) of an lrclib record, undoing its common mislabels: artist 'X - Topic', title 'Artist - Song' under
    another artist name, '(MP3_160K)' / '(Explicit)' suffixes."""
    artist = re.sub(r"\s*-\s*topic$", "", (r.get("artistName") or "").strip(), flags=re.I)
    title = (r.get("trackName") or "").strip()
    m = re.match(r"^(.+?)\s+[-\u2013\u2014]\s+(.+)$", title)
    if m and (norm(m[1]) == norm(artist) or set(norm(m[1]).split()) <= query_tokens):
        artist, title = m[1].strip(), m[2].strip()
    title = re.sub(r"\s*\((?:mp3|explicit|clean|official|audio)[^)]*\)\s*$", "", title, flags=re.I).strip()
    return artist, title


def version_label(title, album=""):
    """'live', 'remix', ... when the record is not the studio version, else ''."""
    m = BAD_TITLE.search(title + " " + (album or ""))
    return m[1].lower() if m else ""


def sym(s):
    return sum(1 for c in s if not c.isalnum() and not c.isspace())


def suggestions(query, results, per_group=8):
    """Downloadable songs for a free-text query, grouped so the game can show what the words matched:
      A  the artist is named in the query  -> that artist's tracks
      T  the title is in the query         -> the different artists who have that title
      M  anything else lrclib returned     -> only when A and T hold fewer than 4 rows
    One row per (artist, title, version): duplicate records collapse whatever their lengths; live/remix style versions
    are kept only as labelled rows after the studio ones (max 2 per group). Only tracks WITH synced lyrics.
    Returns [(artist, title, seconds, group, label)]."""
    q = set(norm(query).split())
    seen, groups = set(), {"A": [], "T": [], "M": []}
    for i, r in enumerate(results):
        if not r.get("syncedLyrics") or not r.get("duration"):
            continue
        artist, title = clean_record(q, r)
        if not artist or not title or JUNK_TITLE.search(title):
            continue
        label = version_label(title, r.get("albumName") or "")
        if label:
            title = re.sub(r"\s*[(\[][^)\]]*\b%s\b[^)\]]*[)\]]" % re.escape(label), "", title, flags=re.I).strip() or title
        artist, title = " ".join(artist.split()), " ".join(title.split())
        key = (norm(artist), norm(title), label)
        if not key[1]:
            continue
        if key in seen:
            # the same song twice: keep the spelling that has more symbols ("Pink + White" over "Pink White")
            for grp in groups.values():
                for k, row in enumerate(grp):
                    if row[4] == artist and norm(row[5]) == key[1] and sym(title) > sym(row[5]):
                        grp[k] = row[:5] + (title,) + row[6:]
            continue
        seen.add(key)
        at, tt = set(key[0].split()), set(key[1].split())
        cover = len((at | tt) & q) / max(1, len(q))
        g = "A" if (at and at <= q) else "T" if (tt and tt <= q) else "M"
        topic = (r.get("artistName") or "").lower().endswith("- topic")
        groups[g].append((bool(label), -cover, not topic, i, artist, title, int(float(r["duration"])), g, label))
    out = []
    for g in "AT":
        rows = sorted(groups[g])
        # an artist query also matches a few songs literally titled with that name: keep those to a short block
        cap = 3 if (g == "T" and len(groups["A"]) >= 3) else per_group
        main = [x for x in rows if not x[0]][:cap]
        extra = [x for x in rows if x[0]][:2]
        out += main + extra
    if len(out) < 4:
        out += sorted(groups["M"])[:4]
    return [(x[4], x[5], x[6], x[7], x[8]) for x in out]


def search_many(query):
    """lrclib free-text search plus the same query asking for catalogue ('- Topic') uploads, in parallel (an artist-only
    query otherwise returns songs that merely mention the artist)."""
    from concurrent.futures import ThreadPoolExecutor
    qs = [query] if re.search(r"topic$", query, re.I) else [query, query + " - Topic"]
    with ThreadPoolExecutor(2) as ex:
        res = list(ex.map(lambda x: _safe_search(x), qs))
    return [r for part in res for r in part]


def _safe_search(q):
    try:
        return lrclib_search(q)
    except Exception:
        return []


def write_suggest(query, items=None, error=""):
    """suggest.tsv for the game: first line '#<epoch>\t<query>', then 'artist\ttitle\tseconds\tgroup(A|T|M)\tlabel' rows (or '!<error>')."""
    OD.mkdir(parents=True, exist_ok=True)
    lines = [f"#{int(time.time())}\t{' '.join(query.split())}"]
    lines += [f"!{error}"] if error else [f"{a.replace(chr(9), ' ')}\t{t.replace(chr(9), ' ')}\t{d}\t{g}\t{lab}" for a, t, d, g, lab in (items or [])]
    tmp = SUGGEST.with_suffix(f".{os.getpid()}.tmp")
    tmp.write_text("\n".join(lines) + "\n", encoding="utf-8")
    tmp.replace(SUGGEST)


def run_suggest(query):
    try:
        items = suggestions(query, search_many(query))
        words = query.split()
        if not items and len(words) > 1:
            # last word still being typed ("frank ocean nig"): search without it, keep titles that start with it
            last = norm(words[-1])
            items = [i for i in suggestions(" ".join(words[:-1]), search_many(" ".join(words[:-1])), 40)
                     if any(t.startswith(last) for t in norm(i[0] + " " + i[1]).split())][:8]
            items = [(a, t, d, "A", lab) for a, t, d, g, lab in items]
        write_suggest(query, items)
    except Exception as e:
        write_suggest(query, error=str(e)[:120])


# ---------------------------------------------------------------- chart
LRC = re.compile(r"^\[(\d+):(\d+(?:\.\d+)?)\]\s*(.*)$")


def parse_lrc(text):
    out = []
    for ln in text.splitlines():
        m = LRC.match(ln.strip())
        if not m:
            continue
        words = m[3].split()
        if not words or not re.search(r"\w", m[3]):          # blank / "♪" / instrumental markers
            continue
        out.append((int(m[1]) * 60 + float(m[2]), words))
    return out


def build_chart(artist, title, lrc, audio_dur, mp3, cover, language="English"):
    """USDX txt, one freestyle note per word. Returns the text."""
    lines = parse_lrc(lrc)
    if len(lines) < 6:
        raise ValueError(f"only {len(lines)} lyric lines")
    first = lines[0][0]
    gap = max(0, int(first * 1000))
    beat = lambda t: max(0, round((t - first) / SPB))
    body = []
    for i, (t0, words) in enumerate(lines):
        nxt = lines[i + 1][0] if i + 1 < len(lines) else audio_dur
        chars = sum(len(w) for w in words) + len(words)
        t1 = min(nxt - 0.12, t0 + max(1.0, chars * 0.075))
        if t1 <= t0 + 0.3:
            t1 = t0 + 0.3
        weights = [len(w) + 1 for w in words]
        tot = sum(weights)
        acc = 0.0
        prev_end = beat(t0)
        for k, (w, wt) in enumerate(zip(words, weights)):
            s = max(prev_end, beat(t0 + (t1 - t0) * acc / tot))
            acc += wt
            e = max(s + 2, beat(t0 + (t1 - t0) * acc / tot) - (1 if k < len(words) - 1 else 0))
            body.append(f"F {s} {e - s} 0 {'' if k == 0 else ' '}{w}")
            prev_end = e
        if i + 1 < len(lines):
            body.append(f"- {min(prev_end + 1, max(prev_end, beat(nxt) - 1))}")
    body.append("E")
    # slur masking (existing hard-slur rule); a freestyle note stays freestyle
    sys.path.insert(0, str(PRIO))
    import censor
    body, _ = censor.censor_lines(body)
    head = [f"#TITLE:{title}", f"#ARTIST:{artist}", f"#MP3:{mp3}", f"#COVER:{cover}", f"#BPM:{BPM:g}", f"#GAP:{gap}",
            f"#LANGUAGE:{language}", "#TAGS:quick lyrics-only (no scoring)"]
    return "\n".join(head + body) + "\n"


def language_of(text):
    if re.search(r"[぀-ヿ]", text):
        return "Japanese"
    if re.search(r"[가-힯]", text):
        return "Korean"
    if re.search(r"[一-鿿]", text):
        return "Chinese"
    return "English"


class creep:
    """Context manager: while one blocking call runs (lrclib search, YouTube search, prep.py) move the bar smoothly from
    frac `lo` to `hi` of `step` over `secs` seconds (operator 2026-11-29: 'download 1% after 15 s')."""
    def __init__(self, prog, step, lo, hi, secs):
        self.prog, self.step, self.lo, self.hi, self.secs = prog, step, lo, hi, secs
        self.stop = threading.Event()

    def _run(self):
        t0 = time.time()
        while not self.stop.wait(0.5):
            f = min(1.0, (time.time() - t0) / self.secs)
            self.prog.update(self.step, self.lo + (self.hi - self.lo) * (1 - (1 - f) ** 2))

    def __enter__(self):
        self.th = threading.Thread(target=self._run, daemon=True)
        self.th.start()
        return self

    def __exit__(self, *a):
        self.stop.set()
        self.th.join(2)


# ---------------------------------------------------------------- audio (yt-dlp)
def yt_cmd():
    if os.environ.get("USDX_YTDLP"):          # test seam: a stub yt-dlp (no network)
        return [os.environ["USDX_YTDLP"], "--ignore-config"], dict(os.environ)
    deno = VPY.with_name("deno")
    base = [str(VPY), "-m", "yt_dlp"] if (YTPKG / "yt_dlp/__main__.py").is_file() else ["yt-dlp"]
    args = ["--ignore-config", "--socket-timeout", "12", "--retries", "2", "--extractor-retries", "1"]
    if deno.is_file():
        args += ["--js-runtimes", f"deno:{deno}"]
    env = {**os.environ, "PYTHONPATH": str(YTPKG)} if base[0] != "yt-dlp" else dict(os.environ)
    return base + args, env


def pick_video(rows, artist, dur):
    """rows = (id, duration, channel, title). Duration within 3 s (then 6 s) of lrclib; official/Topic channel first."""
    a1 = norm(artist.split(",")[0])
    for tol in (3, 6):
        cands = []
        for i, (vid, d, ch, ti) in enumerate(rows):
            try:
                d = float(d)
            except (TypeError, ValueError):
                continue
            if abs(d - dur) > tol or BAD_TITLE.search(ti):
                continue
            chn = norm(ch)
            official = (ch.lower().endswith("- topic") and a1 in chn) or chn.replace(" ", "") in (a1.replace(" ", ""), a1.replace(" ", "") + "vevo")
            cands.append((not official, "official audio" not in ti.lower(), i, vid))
        if cands:
            return sorted(cands)[0][3]
    return None


def fetch_audio(artist, title, dur, work, prog=None):
    cmd, env = yt_cmd()
    with creep(prog or Progress(), "download", 0.06, 0.12, 12):
        r = subprocess.run(cmd + ["--flat-playlist", "--print", "%(id)s\t%(duration)s\t%(channel)s\t%(title)s",
                                  f"ytsearch10:{artist} {title} audio"], capture_output=True, text=True, timeout=180, env=env)
    rows = [l.split("\t") for l in r.stdout.splitlines() if l.count("\t") >= 3]
    vid = pick_video([tuple(x[:4]) for x in rows], artist, dur)
    if not vid:
        raise RuntimeError("no duration-matched YouTube audio")
    if prog:
        prog.update("download", 0.12, force=True)
    proc = subprocess.Popen(cmd + ["-f", "bestaudio[ext=m4a]/bestaudio", "--no-playlist", "--newline", "--progress",
                                   "--progress-template", "PCT %(progress._percent_str)s", "-o", str(work / "yt_src.%(ext)s"),
                                   f"https://www.youtube.com/watch?v={vid}"], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            text=True, env=env)
    t_end = time.time() + 600
    for ln in proc.stdout:
        m = re.match(r"PCT\s+([\d.]+)%", ln.strip())
        if m and prog:
            prog.update("download", 0.12 + 0.88 * float(m[1]) / 100)
        if time.time() > t_end:
            proc.kill()
            break
    err = proc.stderr.read()
    proc.wait()
    got = [p for p in work.glob("yt_src.*") if not p.name.endswith(".part")]
    if not got:
        raise RuntimeError("yt-dlp audio failed: " + err[-160:])
    return got[0], vid


# ---------------------------------------------------------------- cover
def make_cover(artist, title, out):
    for prov in ("deezer", "itunes"):
        try:
            r = subprocess.run([sys.executable, str(PRIO / f"cover_{prov}.py"), artist, title, str(out)], capture_output=True, timeout=60)
            if r.returncode == 0 and out.is_file() and out.stat().st_size > 5000:
                return prov
        except subprocess.SubprocessError:
            pass
    return generated_cover(artist, title, out)


def generated_cover(artist, title, out):
    """Deterministic 800x800 gradient from the artist+title hash with the names on it."""
    h = hashlib.sha256(f"{artist}\0{title}".encode()).digest()
    c1 = tuple(40 + h[i] % 170 for i in range(3))
    c2 = tuple(40 + h[3 + i] % 170 for i in range(3))
    try:
        from PIL import Image, ImageDraw, ImageFont
    except ImportError:
        subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-f", "lavfi", "-i",
                        "color=c=0x%02x%02x%02x:s=800x800" % c1, "-frames:v", "1", str(out)], check=True)
        return "generated-flat"
    n = 800
    img = Image.new("RGB", (n, n))
    px = img.load()
    for y in range(n):
        for x in range(n):
            t = (x + y) / (2 * n - 2)
            px[x, y] = tuple(int(c1[i] + (c2[i] - c1[i]) * t) for i in range(3))
    d = ImageDraw.Draw(img)
    try:
        big, small = (ImageFont.truetype("/System/Library/Fonts/Supplemental/Arial Bold.ttf", s) for s in (74, 46))
    except OSError:
        big = small = ImageFont.load_default()

    def wrap(text, font, width):
        lines, cur = [], ""
        for w in text.split():
            t = (cur + " " + w).strip()
            if d.textlength(t, font=font) <= width or not cur:
                cur = t
            else:
                lines.append(cur)
                cur = w
        return lines + ([cur] if cur else [])
    y = 140
    for ln in wrap(title, big, n - 120)[:4]:
        d.text((60, y), ln, font=big, fill=(255, 255, 255))
        y += 90
    y += 30
    for ln in wrap(artist, small, n - 120)[:3]:
        d.text((60, y), ln, font=small, fill=(255, 255, 255, 200))
        y += 58
    img.save(out, "JPEG", quality=90)
    return "generated"


# ---------------------------------------------------------------- one song
def install_stage(stage, final, base):
    """Move the staged folder to its place. SongDir1 is usually another volume (SSD) than the stage dir: rename fails with EXDEV
    ('Cross-device link', F15668: Frost Children Electric failed 12-11 right after the SSD move). Then copy everything, the chart
    LAST via a tmp name and an atomic replace, so the game never sees a chart without its audio."""
    try:
        stage.rename(final)
        return
    except OSError as e:
        if e.errno != errno.EXDEV:
            raise
    final.mkdir(parents=True)
    for f in sorted(stage.iterdir(), key=lambda x: x.name == f"{base}.txt"):
        if f.name == f"{base}.txt":
            shutil.copy2(f, final / f".{f.name}.tmp")
            os.replace(final / f".{f.name}.tmp", final / f.name)
        else:
            shutil.copy2(f, final / f.name)
    shutil.rmtree(stage, ignore_errors=True)


class AlreadyBuilt(RuntimeError):
    """The chart folder exists: that is a success for the request (F15668: it showed as a failure), not an error."""
    def __init__(self, txt):
        super().__init__(f"already built: {txt.parent.name}")
        self.txt = txt


def query_variants(query, attempt=0):
    """Queries to try against lrclib. First try = the query as typed. A retry (attempt >= 1) widens "no synced lyrics" with the
    bracket-stripped query, each bracketed alt title (Hangul/romanized: "Good day (좋은 날)"), the artist + that alt title, and
    the query without a "feat." tail (operator 2026-12-11, F15668)."""
    out = [" ".join(query.split())]
    if attempt >= 1:
        base = " ".join(re.sub(r"\([^)]*\)|\[[^\]]*\]", " ", query).split())
        alts = [" ".join((a or b).split()) for a, b in re.findall(r"\((.*?)\)|\[(.*?)\]", query)]
        head = re.split(r"\s+[-\u2013\u2014]\s+", base, 1)[0] if re.search(r"\s[-\u2013\u2014]\s", base) else ""
        feat = " ".join(re.sub(r"\b(feat|ft|featuring)\b\.?.*$", "", base, flags=re.I).split())
        out += [base, feat] + alts + ([f"{head} {a}" for a in alts] if head else [])
    seen, res = set(), []
    for v in out:
        if v and norm(v) and v not in seen:
            seen.add(v)
            res.append(v)
    return res


def resolve(query, attempt=0):
    """(record, query variant that matched) or (None, query)."""
    for v in query_variants(query, attempt):
        rec = pick_candidate(v, search_many(v))
        if rec:
            return rec, v
    return None, query


def build_song(query, dest_root, timings=None, prog=None, attempt=0):
    """Build one song folder under dest_root. Returns (folder, info dict). Raises on failure."""
    timings = timings if timings is not None else {}
    prog = prog or Progress()
    t_all = time.time()

    def step(name, fn):
        usdx_state.wait_until_not_singing(max_wait_s=900)   # transport aware: no heavy step while someone sings
        t = time.time()
        v = fn()
        timings[name] = round(time.time() - t, 1)
        return v
    if shutil.disk_usage(AI).free < DISK_FLOOR:
        raise RuntimeError("disk under 30 GB")
    prog.update("download", 0.02, force=True)
    with creep(prog, "download", 0.02, 0.06, 15):
        rec, matched = step("resolve", lambda: resolve(query, attempt))
    if not rec:
        raise RuntimeError("no synced lyrics found for this request" + (" (widened search too)" if attempt else ""))
    artist, title = clean_record(set(norm(matched).split()), rec)
    dur = float(rec["duration"])
    base = safe(f"{artist} - {title}")
    prog.label = f"{artist} - {title}"
    final = dest_root / f"{base} (quick)"
    if final.exists() and list(final.glob("*.txt")):
        raise AlreadyBuilt(sorted(final.glob("*.txt"))[0])
    prog.update("download", 0.06, force=True)
    OD.mkdir(parents=True, exist_ok=True)
    work = Path(tempfile.mkdtemp(prefix="work-", dir=str(OD)))
    try:
        src, vid = step("audio_download", lambda: fetch_audio(artist, title, dur, work, prog))
        prog.update("lyrics", 0.0, force=True)
        with creep(prog, "lyrics", 0.0, 0.95, 20):
          r = step("lyrics_prep", lambda: subprocess.run([sys.executable, str(PRIO / "prep.py"), str(work), str(src), artist, title],
                                                       capture_output=True, text=True, timeout=600))
        if r.returncode or not (work / "lrclib.json").exists():
            raise RuntimeError("no duration-matched synced lyrics: " + (r.stdout.strip().splitlines() or ["?"])[-1])
        lr = json.loads((work / "lrclib.json").read_text())
        audio_dur = float(subprocess.run(["ffprobe", "-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", str(work / "audio.mp3")],
                                         capture_output=True, text=True).stdout)
        prog.update("chart", 0.0, force=True)
        txt = step("chart", lambda: build_chart(artist, title, lr["syncedLyrics"], audio_dur, f"{base}.mp3", "cover.jpg",
                                                language_of(lr["syncedLyrics"])))
        prog.update("cover", 0.0, force=True)
        cover_src = step("cover", lambda: make_cover(artist, title, work / "cover.jpg"))
        stage = OD / f"stage-{base}"          # outside the song dirs: the game never sees a half folder
        shutil.rmtree(stage, ignore_errors=True)
        stage.mkdir(parents=True)
        shutil.copy2(work / "audio.mp3", stage / f"{base}.mp3")
        shutil.copy2(work / "cover.jpg", stage / "cover.jpg")
        (stage / f"{base}.txt").write_text(txt, encoding="utf-8")
        (stage / ".ondemand.json").write_text(json.dumps(dict(query=query, artist=artist, title=title, lrclib=lr.get("id"), yt=vid,
                                                              cover=cover_src, level="lyrics-only", built=time.strftime("%F %T")), indent=1))
        dest_root.mkdir(parents=True, exist_ok=True)
        shutil.rmtree(final, ignore_errors=True)
        install_stage(stage, final, base)
        try:   # loudness row for the in-game normaliser (read-only on the audio, operator 2026-11-29); never fails a build
            import loudness_scan
            rows = loudness_scan.load()
            loudness_scan.scan_file(final / f"{base}.mp3", rows)
            loudness_scan.save(rows)
        except Exception as e:
            print("loudness scan skipped:", e, flush=True)
        try:   # 12-10: Korean/Japanese romanization line (syllables joined by '-'); no-op for Latin lyrics; never fails a build
            subprocess.run([sys.executable, str(Path(__file__).resolve().parent.parent / "reading_gen.py"), str(final / f"{base}.txt")],
                           capture_output=True, text=True, timeout=120)
        except Exception as e:
            print("reading line skipped:", e, flush=True)
    finally:
        shutil.rmtree(work, ignore_errors=True)
    timings["total"] = round(time.time() - t_all, 1)
    return final, dict(artist=artist, title=title, base=base, cover=cover_src, timings=timings)


# ---------------------------------------------------------------- worker
def read_requests():
    """[(rid, query, latest request epoch, number of request lines)] in first-seen order."""
    out = {}
    if REQ.exists():
        for ln in REQ.read_text(encoding="utf-8", errors="replace").splitlines():
            p = ln.split("\t", 1)
            if len(p) == 2 and norm(p[1]):
                try:
                    ep = int(p[0])
                except ValueError:
                    ep = 0
                rid = req_id(p[1])
                old = out.get(rid, (0, 0, 0, 0))
                out[rid] = (rid, " ".join(p[1].split()), max(ep, old[2]), old[3] + 1)
    return list(out.values())


def is_pending(row, req_epoch, count=1, seen=None):
    """What the worker still has to do for one request (F15668, operator 2026-12-11 "downloads section doesnt work"):
      - no row yet                        -> new request
      - queued/working                    -> ORPHAN: this runs under the worker lock, so nobody is building it (a killed run left
                                             "Frost Children Electric" queued from 12-01 to 12-11); build it again
      - failed / acked / ready-but-gone   -> only when asked again after the last attempt (RETRY: the game appends a request line).
        'seen' = request lines the last attempt had seen (clock-free); rows from before it existed fall back to the epoch."""
    if row is None or row[1] in ("queued", "working"):
        return True
    again = count > seen if seen is not None else req_epoch > int(row[4] or 0)
    if row[1] in ("failed", "acked"):
        return again
    return row[1] == "ready" and again and not Path(row[3]).is_file()


def tail(path):
    """folder/file of a chart path: the same song under another songs root (internal -> SSD) still matches."""
    p = Path(str(path).strip())
    return "/".join(p.parts[-2:])


def migrate_paths(rows, qd):
    """ready rows whose chart moved (internal songs -> SongDir1): rewrite the path when the file is found under quick_dir."""
    n = 0
    for r in rows.values():
        if r[1] == "ready" and r[3] and not Path(r[3]).is_file():
            cand = qd / Path(r[3]).parent.name / Path(r[3]).name
            if cand.is_file():
                r[3] = str(cand)
                j = read_json(r[0])
                if j:
                    j["txt"] = str(cand)
                    (OD / f"{r[0]}.json").write_text(json.dumps(j, ensure_ascii=False), encoding="utf-8")
                n += 1
    return n


def prune_acked(rows):
    """ACK (operator 2026-12-11): a ready row whose chart is in played.tsv (the game writes it when the song reaches the singing
    screen) leaves the downloads list; so does a row the player dismissed (dismissed.tsv: 'id TAB state-epoch'). The song folder is
    never touched. Row becomes status 'acked' (the game's list ignores it) so requests.tsv does not queue it again."""
    played, gone = set(), {}
    for name, fn in (("played.tsv", lambda ln: played.add(tail(ln))),
                     ("dismissed.tsv", lambda ln: gone.__setitem__(ln.split("\t")[0], int(ln.split("\t")[1])))):
        try:
            for ln in (OD / name).read_text(encoding="utf-8", errors="replace").splitlines():
                try:
                    if ln.strip():
                        fn(ln)
                except (ValueError, IndexError):
                    pass          # malformed row: skipped
        except OSError:
            pass
    n = 0
    for r in rows.values():
        if (r[1] == "ready" and r[3] and tail(r[3]) in played) or (r[1] in ("ready", "failed") and int(r[4] or 0) <= gone.get(r[0], -1)):
            r[1] = "acked"
            j = read_json(r[0])
            if j:
                j["status"] = "acked"
                (OD / f"{r[0]}.json").write_text(json.dumps(j, ensure_ascii=False), encoding="utf-8")
            n += 1
    return n


def process_pending():
    OD.mkdir(parents=True, exist_ok=True)
    lock = open(OD / ".lock", "w")
    try:
        fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except OSError:
        print("another worker is running"); return 0
    qd = quick_dir()
    rows = read_state()
    if qd is None:
        print(f"SKIP: song folder unavailable (SongDir1={songdir1() or '<unset>'} volume missing or songs link dangling); "
              "no internal fallback, requests stay queued", flush=True)
        for rid, q, ep, cnt in read_requests():
            if rid not in rows:
                set_state(rows, rid, "queued", q, "waiting for the song drive", "download", 0, 0, seen=0)
        return 0
    if migrate_paths(rows, qd) | prune_acked(rows):
        write_state(rows)
    done = 0
    while True:
        rows = read_state()
        pending = [(rid, q, cnt) for rid, q, ep, cnt in read_requests() if is_pending(rows.get(rid), ep, cnt, read_json(rid).get("seen"))]
        fresh = {rid for rid, q, cnt in pending if rid not in rows}
        for k, (rid, q, cnt) in enumerate(pending):  # show every queued request to the game at once
            if rid not in rows or rows[rid][1] != "queued":
                set_state(rows, rid, "queued", q, "waiting in line", "download", 0, 12 * (k + 1))
        if not pending:
            return done
        rid, q, cnt = pending[0]
        attempt = 0 if rid in fresh else max(0, cnt - 1)    # asked again = a fresh attempt with a widened lyrics search
        prog = Progress(rows, rid, q, "starting")
        prog.update("download", 0.0, force=True)
        try:
            folder, info = build_song(q, qd, prog=prog, attempt=attempt)
            txt = next(folder.glob("*.txt"))
            set_state(rows, rid, "ready", q, str(txt), "done", 100, 0, artist=info["artist"], title=info["title"], seen=cnt)
            with open(UPGRADE, "a", encoding="utf-8") as f:
                f.write(f"{info['artist']}\t{info['title']}\tyt\t\n")
            with open(OD / "timings.jsonl", "a") as f:
                f.write(json.dumps(dict(query=q, **info["timings"], ts=time.strftime("%F %T"))) + "\n")
            print(f"READY {folder.name} {info['timings']}", flush=True)
            record_event(rid, "ready", f"{info['artist']} - {info['title']}")
            notify("Ready to sing", f"{info['artist']} - {info['title']}")
        except AlreadyBuilt as e:                    # success: show it as ready, the game jumps to it
            set_state(rows, rid, "ready", q, str(e.txt), "done", 100, 0, seen=cnt)
            print(f"READY (already built) {e.txt.parent.name}", flush=True)
            record_event(rid, "ready", e.txt.parent.name.removesuffix(" (quick)"))
        except Exception as e:
            set_state(rows, rid, "failed", q, str(e), prog.step, prog.pct, 0, seen=cnt)
            print(f"FAILED {q}: {e}", flush=True)
            record_event(rid, "failed", q)
            notify("Could not get a song", f"{q}: {friendly_reason(e)}")
        done += 1


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("--once", action="store_true")
    ap.add_argument("--request")
    ap.add_argument("--suggest", help="write ondemand/suggest.tsv for a search query (the game spawns this, never blocks)")
    ap.add_argument("--build")
    ap.add_argument("--out")
    a = ap.parse_args()
    if a.suggest:
        run_suggest(a.suggest)
    elif a.request:
        print(add_request(a.request))
    elif a.build:
        out = Path(a.out or tempfile.mkdtemp(prefix="ondemand-out-"))
        out.mkdir(parents=True, exist_ok=True)
        folder, info = build_song(a.build, out)  # no Progress rows: prints per-step seconds only
        print(json.dumps(info, indent=1)); print(folder)
    else:
        process_pending()


if __name__ == "__main__":
    main()
