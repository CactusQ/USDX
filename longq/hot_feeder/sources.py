"""Public karaoke rankings and read-only scene evidence."""
import html
import json
import re
import sqlite3
import subprocess
import sys
import urllib.request
from dataclasses import dataclass
from pathlib import Path
from urllib.parse import urljoin


@dataclass(frozen=True)
class Pick:
    artist: str
    title: str
    lane: str
    source: str
    metric: str
    rank: int


KING = "https://www.youtube.com/@singkingkaraoke/videos"
KARAFUN = "https://www.karafun.com"
HUB = KARAFUN + "/karaoke/best-karaoke/"
CORE = ("Global Top", "Top US", "Top UK", "Viral US")
REGIONS = ("Top Spain", "Top France", "Top Italia", "Top 2010's", "Top 2000's")
CIRCLE = {
    "riri", "r!r!riot", "sebii", "kimj", "effie", "the deep", "tonser", "westwood",
    "onlywoke", "nomu", "billinhappy", "underscores", "ninajirachi", "pryme!", "f5ve", "kegøn",
}
BANNED = (
    "amava", "hyperpopstarxxx", "higvyn", "highvyn", "highervyn", "offvanna",
    "hmuonetime", "gleame", "gleameworld1", "lowpass51", "iheartniche",
    "orangeipodnano", "fawn", "burke", "fawnburke", "alice longyu gao", "user116",
    "tiffany day", "tiff day",
)


def readonly(path):
    return sqlite3.connect(path.resolve().as_uri() + "?mode=ro", uri=True, timeout=5)


def fetch(url):
    request = urllib.request.Request(url, headers={
        "User-Agent": "Mozilla/5.0", "Accept-Language": "en-US,en;q=0.9",
    })
    with urllib.request.urlopen(request, timeout=12) as response:
        return response.read(5_000_000).decode("utf-8", "replace")


def validate_public(rows, source):
    # Check extracted text, which is the only external text passed downstream.
    guard = Path.home() / "Desktop/COD/scripts/prompt_injection_guard.py"
    if guard.is_file():
        result = subprocess.run(
            [sys.executable, str(guard), "--source", source, "\n".join(f"{a} - {t}" for a, t in rows)],
            capture_output=True, text=True, timeout=15,
        )
        if result.returncode or "Result: clean" not in result.stdout:
            raise ValueError("public text failed prompt-injection scan")


def walk(value):
    if isinstance(value, dict):
        if "lockupViewModel" in value:
            yield value["lockupViewModel"]
            return
        for item in value.values():
            yield from walk(item)
    elif isinstance(value, list):
        for item in value:
            yield from walk(item)


def sing_king():
    page = fetch(KING)
    start = re.search(r"var ytInitialData\s*=\s*", page)
    if not start:
        raise ValueError("upload listing unavailable")
    data, _ = json.JSONDecoder().raw_decode(page[start.end():])
    rows = []
    for video in walk(data):
        model = video.get("metadata", {}).get("lockupMetadataViewModel", {})
        title = model.get("title", {}).get("content", "")
        track = re.fullmatch(r"(.+?)\s+[-–]\s+(.+?)\s+\(Karaoke(?: Version)?\)(?:\s+-\s+Sing King)?", title, re.I)
        if not track:
            continue
        metadata = model.get("metadata", {}).get("contentMetadataViewModel", {}).get("metadataRows", [])
        parts = [p["text"]["content"] for row in metadata for p in row["metadataParts"] if "text" in p]
        if len(parts) < 2:
            continue
        views = re.fullmatch(r"([\d.,]+)([KMB]?)", parts[0])
        age = re.fullmatch(r"(\d+)\s*(min|[hdwmy])\s+ago", parts[1])
        if not views or not age:
            continue
        days = int(age[1]) * {"min": 1/1440, "h": 1/24, "d": 1, "w": 7, "m": 30, "y": 365}[age[2]]
        view_count = int(float(views[1].replace(",", "")) * {"": 1, "K": 1000, "M": 10**6, "B": 10**9}[views[2]])
        if days <= 45:
            rows.append((*track.groups(), days, view_count))
    if not rows:
        raise ValueError("no recent single-song uploads parsed")
    validate_public([(a, t) for a, t, _, _ in rows], KING)
    newest = {row: i for i, row in enumerate(sorted(rows, key=lambda row: row[2]), 1)}
    popular = {row: i for i, row in enumerate(sorted(rows, key=lambda row: -row[3]), 1)}
    ranked = sorted(newest, key=lambda row: (2 * popular[row] + newest[row], -row[3]))
    return [
        Pick(a, t, "karaoke", KING, f"views≈{v}; age={d:.2g}d; views rank={popular[row]}; newest rank={newest[row]}/{len(rows)}", rank)
        for rank, row in enumerate(ranked, 1) for a, t, d, v in [row]
    ]


def karafun_links():
    page = fetch(HUB)
    return {
        html.unescape(label): urljoin(KARAFUN, link)
        for link, label in re.findall(r'<a href="(/karaoke/playlist/[a-z0-9-]+/)"[^>]* title="([^"]+)"', page)
    }


def karafun(label, url):
    page = fetch(url)
    rows = []
    for row in re.split(r'<div class="song flex ', page)[1:]:
        title = re.search(r'class="text4 text-label-title[^"]*">([^<]+)</a>', row)
        artist = re.search(r'class="text5 text-label-subtitle[^"]*">([^<]+)</a>', row)
        if title and artist:
            name = html.unescape(artist[1]).strip()
            # Soundtrack labels often end with the actual credited vocalist(s).
            film = re.search(r"\(\d{4} (?:film|musical)\) \(([^)]+)\)$", name, re.I)
            rows.append((film[1] if film else name, html.unescape(title[1]).strip()))
    if not rows:
        raise ValueError("no ranked songs parsed")
    validate_public(rows, url)
    return [Pick(a, t, "karaoke", url, f"KaraFun {label} rank={rank}/{len(rows)}", rank)
            for rank, (a, t) in enumerate(rows[:35], 1)]


def goldies(path):
    rows = sorted(json.loads(path.read_text()), key=lambda row: row["rank"])
    chart_ranked = [r for r in rows if any("canon" not in s["src"].lower() for s in r["sources"])]
    return [
        Pick(r["artist"], r["title"], "goldies", "Karaoke Goldies 2026-11-10",
             f"all-time rank={r['rank']}/{len(rows)}; {r['why']}", r["rank"])
        for r in chart_ranked if r["rank"] <= 200
    ]


def scene(path, affinity, artist_key):
    with readonly(path) as db:
        rows = db.execute("""
            SELECT sound_author, sound_name, count(*), sum(views),
                   sum(coalesce(shares,0) + coalesce(saves,0)), max(views), max(posted_date),
                   sum(CASE WHEN team_owned=1 THEN 1 ELSE 0 END)
            FROM tmt_post
            WHERE posted_date >= date('now','-60 days')
              AND coalesce(competitor_flag,'') NOT IN ('1','TRUE','true')
              AND trim(sound_author) <> '' AND trim(sound_name) <> ''
            GROUP BY lower(trim(sound_author)), lower(trim(sound_name))
            HAVING sum(views)>=5000 AND (count(*)>=2 OR max(views)>=10000)
        """).fetchall()
        edges = db.execute("""
            SELECT a_name,b_name FROM artist_edge
            WHERE refreshed_at >= date('now','-90 days') AND (tmt_co>=2 OR kind IN ('collab','lineup'))
        """).fetchall()
    anchors = {artist_key(a) for a in CIRCLE}
    neighbors = set(anchors)
    adjacent_plays = dict(affinity)
    for a, b in edges:
        a, b = artist_key(a), artist_key(b)
        if a in anchors:
            neighbors.add(b)
        if b in anchors:
            neighbors.add(a)
        adjacent_plays[a] = max(adjacent_plays.get(a, 0), affinity.get(b, 0))
        adjacent_plays[b] = max(adjacent_plays.get(b, 0), affinity.get(a, 0))
    niche, ug = [], []
    for row in rows:
        a, t, posts, views, engagement, peak, latest, own = row
        key = artist_key(a)
        if key in neighbors:
            ug.append(row)
        if adjacent_plays.get(key, 0) and engagement >= 20 and engagement / views >= .003:
            niche.append(row)
    result = []
    for lane, ranked in (
        ("scene", sorted(ug, key=lambda r: (-r[5], -r[4], r[0], r[1]))),
        ("niche", sorted(niche, key=lambda r: (-adjacent_plays[artist_key(r[0])], -r[4]/r[3], -r[3], r[0], r[1]))),
    ):
        for rank, (a, t, posts, views, engagement, peak, latest, own) in enumerate(ranked, 1):
            metric = f"rank={rank}/{len(ranked)}; {posts} posts/{views} views/60d; peak={peak}; shares+saves={engagement}; owned posts={own}/{posts}; latest={latest}"
            if lane == "niche":
                metric += f"; play affinity={adjacent_plays[artist_key(a)]}"
            result.append(Pick(a, t, lane, "local scene metrics", metric, rank))
    return result
