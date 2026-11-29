#!/usr/bin/env python3
"""Feed verified karaoke charts into new folders using the installed AI queue pipeline."""
import argparse
from collections import Counter, defaultdict
from dataclasses import asdict
from datetime import datetime, timedelta, timezone
from difflib import SequenceMatcher
import fcntl
from functools import lru_cache
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import signal
import sqlite3
import subprocess
import sys
import unicodedata

from sources import BANNED, CORE, REGIONS, Pick, goldies, karafun, karafun_links, readonly, scene, sing_king

HOME = Path.home()
AI = HOME / ".local/share/usdx_ai"
GROWTH = AI / "growth"
DATA = Path(os.environ.get("USDX_DATA", HOME / "Library/Application Support/UltraStarDeluxe2026.2.0"))
SONGS = DATA / "songs"
LIVE = SONGS / "_HOT_FEEDER"
PARKED = DATA / "_PARKED"
WORK = AI / "growth/work/hot_feeder"
REQUESTS = GROWTH / "work/aiq/queue_requests_live.tsv"
SCENE_DB = HOME / "Desktop/COD/chaotic_evil/data/chaotic_evil.droplet.db"
GOLDIES = GROWTH / "work/bangers/candidates.json"
MANIFEST = ".hot-feeder.json"
CAP = 50
RUN_FLOOR = 10
DISK_FLOOR = 30 * 1024**3
sys.path.insert(0, str(GROWTH / "bin"))


@lru_cache(maxsize=8192)
def key(text):
    return "".join(c for c in unicodedata.normalize("NFKD", text).casefold() if c.isalnum())


@lru_cache(maxsize=8192)
def title_key(title):
    title = re.sub(r"\s*[([](?:feat\.?|ft\.?|ai\b|romaji\b|kanji\b|duet\b|fixed\b|remaster\w*|radio edit\b|explicit\b|clean\b)[^])]*[])]", "", title, flags=re.I)
    return key(title)


@lru_cache(maxsize=8192)
def artist_keys(artist):
    parts = re.split(r"\s+(?:feat\.?|ft\.?|with|x|&|and)\s+|[,/]", artist, flags=re.I)
    return frozenset(key(part) for part in [artist, *parts] if key(part))


def same(a, t, other_a, other_t):
    x, y = title_key(t), title_key(other_t)
    if not x or not y or not (x == y or min(len(x), len(y)) >= 7 and SequenceMatcher(None, x, y).ratio() >= .9):
        return False
    return any(p == q or min(len(p), len(q)) >= 7 and SequenceMatcher(None, p, q).ratio() >= .91
               for p in artist_keys(a) for q in artist_keys(other_a))


def eligible(pick, blocked):
    a, t = pick.artist, pick.title
    if not key(a) or not key(t) or len(a) > 180 or len(t) > 180:
        return False
    if any(ord(c) < 32 or ord(c) == 127 for c in a + t):
        return False
    banned_artist = any(key(name) in artist_keys(a) for name in BANNED)
    return not (banned_artist or blocked(a) or re.search(
        r"\b(instrumental|backing track|medley|compilation|no vocals|type beat)\b|[([]live\b", t, re.I))


def charts(root):
    for path in root.rglob("*.txt"):
        tags = {}
        try:
            with path.open(encoding="utf-8-sig", errors="replace") as chart:
                for line in chart:
                    if not line.startswith("#"):
                        break
                    tag, _, value = line[1:].partition(":")
                    tags[tag.upper()] = value.strip()
        except FileNotFoundError:
            continue
        if tags.get("ARTIST") and tags.get("TITLE"):
            yield tags["ARTIST"], tags["TITLE"]


def queue_rows():
    for path, columns in ((REQUESTS, (0, 1)), (AI / "requests.tsv", (1, 2)),
                          (REQUESTS.with_name("watched_tracks.tsv"), (0, 1))):
        if path.exists():
            for row in path.read_text(encoding="utf-8").splitlines():
                if row.startswith("#"):
                    continue
                parts = row.split("\t")
                if len(parts) > columns[1]:
                    yield parts[columns[0]], parts[columns[1]]


def score_rows():
    with readonly(DATA / "Ultrastar.db") as conn:
        return conn.execute("""
            SELECT Artist, Title, TimesPlayed,
                   EXISTS(SELECT 1 FROM us_scores WHERE SongID=us_songs.ID)
            FROM us_songs
        """).fetchall()


def affinity_for(scores):
    plays = Counter()
    for artist, _, times, scored in scores:
        for name in artist_keys(artist):
            plays[name] += max(times, scored)
    return dict(plays.most_common(40))


def known_song(pick, known):
    return any(same(pick.artist, pick.title, a, t) for a, t in known)


def select(pool, known, blocked):
    lanes = defaultdict(list)
    for pick in pool:
        lanes[pick.lane].append(pick)
    for lane, picks in lanes.items():
        picks.sort(key=lambda p: (p.rank * (1 if "youtube.com" in p.source else 2)
                                  if lane == "karaoke" else p.rank, p.source, p.artist, p.title))
    # Give Goldies and chart-ranked karaoke most slots, with room for both discovery lanes.
    order = ("goldies", "karaoke", "karaoke", "goldies", "karaoke", "scene", "karaoke", "niche")
    chosen = []
    seen = list(known)
    offsets = Counter()
    while len(chosen) < CAP:
        before = len(chosen)
        for lane in order:
            picks = lanes[lane]
            while offsets[lane] < len(picks):
                pick = picks[offsets[lane]]
                offsets[lane] += 1
                if eligible(pick, blocked) and not known_song(pick, seen):
                    chosen.append(pick)
                    seen.append((pick.artist, pick.title))
                    break
            if len(chosen) == CAP:
                break
        if len(chosen) == before:
            break
    return chosen


def load_source(label, operation, fallback):
    try:
        result = operation()
        print(f"SOURCE {label} rows={len(result)}", flush=True)
        return result
    except (OSError, ValueError, KeyError, IndexError, subprocess.SubprocessError, sqlite3.Error) as error:
        print(f"SOURCE ERROR {label} {str(error)[:200]}", flush=True)
        return fallback


def discover(scores, known, blocked):
    pool = load_source("Sing King", sing_king, [])
    pool += load_source("Goldies", lambda: goldies(GOLDIES), [])
    pool += load_source("scene and niche", lambda: scene(SCENE_DB, affinity_for(scores), key), [])
    links = load_source("KaraFun index", karafun_links, {})
    current = tuple(label for label in links if label == f"Top {datetime.now().year}")
    for labels in ((*CORE, *current), REGIONS):
        for label in labels:
            if label in links:
                pool += load_source(f"KaraFun {label}", lambda: karafun(label, links[label]), [])
        ranked = select(pool, known, blocked)
        if len(ranked) >= RUN_FLOOR:
            break
    print(f"DISCOVERY eligible={len(ranked)} sampled={len(pool)} cap={CAP}", flush=True)
    return ranked


def park(scores, protected, dry):
    cutoff = datetime.now(timezone.utc) - timedelta(days=60)
    if not dry and game_open():
        print("DEFER parking: UltraStar is open", flush=True)
        return 0
    count = 0
    for record in sorted(LIVE.glob(f"*/{MANIFEST}")):
        manifest = json.loads(record.read_text())
        pick = Pick(**manifest["pick"])
        if pick.lane == "goldies" or known_song(pick, protected) or datetime.fromisoformat(manifest["added"]) > cutoff:
            continue
        identities = list(charts(record.parent))
        if not identities:
            continue
        matching = [(times, scored) for a, t, times, scored in scores
                    if any(same(a, t, x, y) for x, y in identities)]
        if not matching or any(times != 0 or scored for times, scored in matching):
            continue
        target = PARKED / record.parent.name
        if target.exists():
            print(f"PARK COLLISION {target.name}", flush=True)
            continue
        print(f"{'WOULD PARK' if dry else 'PARK'} {pick.artist} - {pick.title} (0 recorded plays, 60+ days)", flush=True)
        if not dry:
            if game_open():
                break
            PARKED.mkdir(exist_ok=True)
            record.parent.rename(target)
        count += 1
    return count


def game_open():
    return any(subprocess.run(["pgrep", "-ix", name], stdout=subprocess.DEVNULL).returncode == 0
               for name in ("ultrastardx", "ultrastardeluxe"))


def atomic_json(path, value):
    temporary = path.with_suffix(".tmp")
    temporary.write_text(json.dumps(value, ensure_ascii=False, indent=2) + "\n")
    temporary.replace(path)


def record_key(pick):
    return hashlib.sha256(f"{key(pick.artist)}\0{title_key(pick.title)}".encode()).hexdigest()[:20]


def command(args, **kwargs):
    return subprocess.run(args, check=True, **kwargs)


def build_one(pick, folder):
    """Use the queue's public audio, chart, quality, cover and official video steps."""
    import ai_queue as aiq
    folder.mkdir(parents=True, exist_ok=True)
    staged = DATA / ".hot-feeder-stage" / folder.name
    staged.mkdir(parents=True, exist_ok=True)
    if shutil.disk_usage(DATA).free < DISK_FLOOR:
        raise ValueError("30 GiB disk floor")
    status = aiq.Status(folder, pick.artist, pick.title)
    aiq.YTARGS = ["--ignore-config", "--socket-timeout", "12", "--retries", "1", "--extractor-retries", "1"]
    # Reuse the installed native runtime. The 11-14 USDX caveat records
    # Rosetta hangs in the default yt-dlp/Deno command chain.
    deno = aiq.VPY.with_name("deno")
    if deno.is_file():
        aiq.YTARGS.extend(["--js-runtimes", f"deno:{deno}"])
    yt_package = AI / "audit1115/ytdlp_pkg"
    yt_command = [str(aiq.VPY), "-m", "yt_dlp"] if (yt_package / "yt_dlp/__main__.py").is_file() else ["yt-dlp"]
    queue_shell = aiq.sh

    def public_queue_shell(args, **kwargs):
        entry = str(aiq.PRIO / "video.py")
        if args[0] == "yt-dlp" and yt_command[0] != "yt-dlp":
            args = [*yt_command, *args[1:]]
            kwargs["env"] = {**os.environ, "PYTHONPATH": str(yt_package)}
        elif entry in args:
            # Supply public flags before the video downloader imports its defaults.
            env = {**os.environ, "PYTHONPATH": os.pathsep.join(map(str, (GROWTH / "bin", yt_package)))}
            at = args.index(entry)
            args = [*args[:at], "-c",
                    "import common, json, runpy, sys; "
                    "common.YTARGS = json.loads(sys.argv.pop(1)); "
                    "runpy.run_path(sys.argv.pop(1), run_name='__main__')",
                    json.dumps(aiq.YTARGS), entry, *args[at + 1:]]
            kwargs["env"] = env
        return queue_shell(args, **kwargs)

    aiq.sh = public_queue_shell
    a, t = pick.artist, pick.title
    base = aiq.safe(f"{a} - {t}")
    # The existing prep helper only writes lrclib.json on a successful current match.
    (folder / "lrclib.json").unlink(missing_ok=True)
    # Topic uploads and official audio share the same chart pipeline. Keep the
    # feed isolated from manual request work directories.
    source, _ = aiq.get_audio(folder, a, t, "yt", "", status)
    command([sys.executable, str(aiq.PRIO / "prep.py"), str(folder), str(source), a, t], timeout=600)
    if not (folder / "lrclib.json").exists():
        raise ValueError("no duration-matched synced lyrics")
    # Keep original-script CJK lyrics and generate the fork's reading sidecar below.
    os.environ.update(V3_RAPMEL="1", V3_ROMAJI="0", MV_PASS="1")
    bench = aiq.build(folder, a, t, status)
    problems = aiq.validate(folder, bench)
    if bench["lyrics_source"] != "lrclib":
        problems.append("no online lyric alignment")
    if not bench["onset"].get("den"):
        problems.append("no measurable vocal onsets")
    if problems:
        raise ValueError("; ".join(problems))
    video = aiq.official_video(folder, a, t, status)
    cover = folder / "cover.jpg"
    cover.unlink(missing_ok=True)
    for provider in ("deezer", "itunes"):
        lookup = subprocess.run(
            [sys.executable, str(aiq.PRIO / f"cover_{provider}.py"), a, t, str(cover)], timeout=90,
        )
        if lookup.returncode == 0 and cover.is_file() and cover.stat().st_size:
            break
    else:
        raise ValueError("no official cover")
    if video:
        probe = command(["ffprobe", "-v", "error", "-select_streams", "v:0",
                         "-show_entries", "stream=codec_name,height", "-of", "json", video["file"]],
                        capture_output=True, text=True, timeout=30)
        streams = json.loads(probe.stdout)["streams"]
        if not streams or streams[0].get("codec_name") != "h264" or streams[0].get("height", 0) < 1080:
            print("Using game visualizer: no aligned full-HD H.264 official video", flush=True)
            video = None
    args = ["zsh", str(aiq.PRIO / "install_new.sh"), str(folder), base]
    if video:
        args.extend([f"{video['videogap']:.3f}", str(video["file"])])
    command(args, env={**os.environ, "USDX_AI_DEST": str(staged)}, timeout=120)
    song = staged / f"{base} (AI)"
    chart = song / f"{base}.txt"
    if (not list(charts(song)) or chart.read_text().splitlines()[-1].strip() != "E"
            or not (song / f"{base}.mp3").stat().st_size
            or not (song / f"{base} [CO].jpg").stat().st_size
            or video and not (song / f"{base}.mp4").stat().st_size):
        raise ValueError("incomplete staged folder")
    if re.search(r"[\u3040-\u30ff\u3400-\u9fff\uac00-\ud7af]", chart.read_text()):
        reading_script = Path(__file__).resolve().parent.parent / "reading_gen.py"
        command([sys.executable, str(reading_script), str(chart)], timeout=120)
        if not chart.with_suffix(".reading").is_file():
            raise ValueError("missing reading sidecar")
    return song


def seconds_left():
    now = datetime.now()
    end = now.replace(hour=8, minute=0, second=0, microsecond=0)
    return (end - now).total_seconds() if 1 <= now.hour < 8 else 0


def run_worker(pick, folder, budget):
    process = subprocess.Popen(
        [sys.executable, str(Path(__file__).resolve()), "--build-one", json.dumps(asdict(pick)), str(folder)],
        start_new_session=True,
    )
    try:
        return process.wait(timeout=budget)
    except (subprocess.TimeoutExpired, KeyboardInterrupt):
        try:
            os.killpg(process.pid, signal.SIGKILL)
        except ProcessLookupError:
            pass
        process.wait()
        return 124


def execute(dry):
    import ai_queue as aiq
    if not SONGS.is_dir():
        raise FileNotFoundError(SONGS)
    scores = score_rows()
    known = list(charts(SONGS)) + list(charts(PARKED)) + list(queue_rows())
    plan_path = WORK / (datetime.now().date() - timedelta(days=datetime.now().weekday())).isoformat()
    plan_path = plan_path.with_suffix(".json")
    if plan_path.exists() and not dry:
        plan = json.loads(plan_path.read_text())
    else:
        plan = [{"pick": asdict(p), "status": "queued"} for p in discover(scores, known, aiq.blocked)]
        if not dry:
            atomic_json(plan_path, plan)
    protected = [(p.artist, p.title) for p in goldies(GOLDIES)] if GOLDIES.is_file() else []
    parked = park(scores, protected, dry)
    added = 0
    for row in plan:
        pick = Pick(**row["pick"])
        print(f"{'WOULD QUEUE' if dry else 'PICK'} {pick.lane} {pick.artist} - {pick.title} | {pick.source} | {pick.metric}", flush=True)
        if dry or row["status"] != "queued":
            continue
        budget = min(75 * 60, seconds_left() - 30)
        if budget < 180 or shutil.disk_usage(DATA).free < DISK_FLOOR:
            print("DEFER remaining work: time window or 30 GiB disk floor", flush=True)
            break
        if known_song(pick, known):
            row["status"] = "already present or requested"
        else:
            folder = WORK / record_key(pick)
            rc = run_worker(pick, folder, budget)
            if rc:
                row["status"] = f"build rejected or failed ({rc})" if rc != 124 else "queued"
            else:
                result = Path((folder / "built-path").read_text())
                target = LIVE / f"{result.name} [{folder.name[:8]}]"
                # Recheck concurrent requests and live additions immediately before publishing.
                if target.exists() or known_song(pick, [*charts(SONGS), *queue_rows()]):
                    row["status"] = "already present or requested"
                elif seconds_left() <= 0:
                    break
                else:
                    atomic_json(result / MANIFEST, {"pick": asdict(pick), "added": datetime.now(timezone.utc).isoformat()})
                    LIVE.mkdir(exist_ok=True)
                    result.rename(target)
                    row["status"] = "installed"
                    added += 1
                    print(f"INSTALLED {target.name}", flush=True)
        atomic_json(plan_path, plan)
    print(f"SUMMARY selected={len(plan)}/{CAP} published={added} {'would_park' if dry else 'parked'}={parked}", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--dry-run", action="store_true")
    parser.add_argument("--build-one", nargs=2, help=argparse.SUPPRESS)
    args = parser.parse_args()
    if args.build_one:
        if seconds_left() <= 0:
            return 2
        raw, work = args.build_one
        folder = Path(work)
        result = build_one(Pick(**json.loads(raw)), folder)
        (folder / "built-path").write_text(str(result))
    elif args.dry_run:
        execute(True)
    elif seconds_left():
        WORK.mkdir(parents=True, exist_ok=True)
        with (WORK / "lock").open("a") as lock:
            try:
                fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            except BlockingIOError:
                return 0
            execute(False)
    else:
        print("SKIP outside 01:00–08:00 local", flush=True)
    return 0


if __name__ == "__main__":
    sys.exit(main())
