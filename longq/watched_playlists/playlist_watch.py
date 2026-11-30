#!/usr/bin/env python3
"""Watched Spotify playlists -> UltraStar request queue (usdx-requests-1115, operator 2026-11-15:
"THOSE SONGS FETCH THEM DAILY AND SEE (NIGHTJOB) ADD THOSE SONGS").

usage: playlist_watch.py [--dry-run]
Reads growth/work/aiq/watched_playlists.txt (one row per approved playlist: spotify_playlist_id <TAB> label <TAB> approval),
fetches each playlist from the PUBLIC Spotify embed page (no login, no API key), and per track:
  - blocklist.tsv artist          -> skip (never built)
  - chart in the live library     -> nothing to do
  - chart staged out of the game  -> staged pick appended to report/picks.jsonl (stage_songs.py picks moves it back
                                     into the game when UltraStar is closed)
  - row already in queue_requests_live.tsv -> nothing to do
  - else                          -> appended to queue_requests_live.tsv (built by requests_loop.sh) + requests.tsv
Every track is also kept in growth/work/aiq/watched_tracks.tsv, which ai_queue.requested() treats as an explicit ask.
Log: growth/logs/playlist_watch.log (one JSON line per run). Host-portable: all paths from $HOME.
"""
import os, re, sys, json, time, html, urllib.request
from pathlib import Path

HOME = Path.home()
U = HOME / ".local/share/usdx_ai"
G = U / "growth"
AIQ = G / "work/aiq"
WATCH = AIQ / "watched_playlists.txt"
TRACKS = AIQ / "watched_tracks.tsv"
QUEUE = AIQ / "queue_requests_live.tsv"
REQS = U / "requests.tsv"
PICKS = U / "report/picks.jsonl"
STAGED = U / "staged_songs"
LOG = G / "logs/playlist_watch.log"
sys.path.insert(0, str(G / "bin"))
import find_song  # noqa: E402
norm, tnorm, artist_tokens = find_song.norm, find_song.tnorm, find_song.artist_tokens
UA = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/120 Safari/537.36"


def fetch_playlist(pid):
    req = urllib.request.Request(f"https://open.spotify.com/embed/playlist/{pid}", headers={"User-Agent": UA})
    h = urllib.request.urlopen(req, timeout=30).read().decode("utf-8", "replace")
    m = re.search(r'<script id="__NEXT_DATA__"[^>]*>(.*?)</script>', h, re.S)
    if not m: raise RuntimeError("no __NEXT_DATA__ in embed page")
    e = json.loads(m.group(1))["props"]["pageProps"]["state"]["data"]["entity"]
    out = []
    for t in e.get("trackList", []):
        title = html.unescape(t.get("title", "")).strip()
        # "Song - Remastered 2009" / "Song - Radio Edit": the karaoke chart is the song itself
        title = re.sub(r"\s+-\s+.*\b(remaster(ed)?|radio edit|single version|album version|mono|stereo)\b.*$", "", title, flags=re.I)
        artist = html.unescape(t.get("subtitle", "")).replace(" ", " ").strip()
        if title and artist: out.append(dict(artist=artist, title=title, uri=t.get("uri", ""), ms=t.get("duration")))
    return e.get("name", pid), out


def blocklist():
    try: return [l.split("\t")[0].strip().lower() for l in open(AIQ / "blocklist.tsv", encoding="utf-8") if l.strip() and not l.startswith("#")]
    except OSError: return []


def match(artist, title, a2, t2):
    t, x = tnorm(title), tnorm(t2)
    if not t or not x or not (t == x if len(t) < 4 else t in x or x in t): return False
    return any(a[:5] in norm(a2) for a in artist_tokens(artist)) or any(a[:5] in norm(artist) for a in artist_tokens(a2))


def staged_charts():
    """staged human/AI charts (out of the game): (artist, title, rel) from #ARTIST/#TITLE"""
    out = []
    for p in STAGED.glob("_NEW_*/*/*.txt"):
        a = t = ""
        try:
            with open(p, encoding="utf-8-sig", errors="ignore") as f:
                for ln in f:
                    if ln.startswith("#ARTIST:"): a = ln[8:].strip()
                    elif ln.startswith("#TITLE:"): t = ln[7:].strip()
                    elif not ln.startswith("#"): break
        except OSError: continue
        out.append((a, t, str(p.parent.relative_to(STAGED))))
    return out


def main():
    dry = "--dry-run" in sys.argv
    LOG.parent.mkdir(parents=True, exist_ok=True)
    watched = [l.rstrip("\n").split("\t") for l in open(WATCH, encoding="utf-8") if l.strip() and not l.startswith("#")]
    queue = [l.rstrip("\n").split("\t") for l in open(QUEUE, encoding="utf-8") if l.strip() and not l.startswith("#")]
    known = {}
    if TRACKS.exists():
        for l in open(TRACKS, encoding="utf-8"):
            p = l.rstrip("\n").split("\t")
            if len(p) >= 4 and not l.startswith("#"): known[p[3] or f"{p[0]}\t{p[1]}"] = p
    picked = set()
    if PICKS.exists():
        for l in open(PICKS, encoding="utf-8"):
            try: picked.add(json.loads(l).get("key"))
            except Exception: pass
    blk, stg = blocklist(), staged_charts()
    res = dict(ts=time.strftime("%F %T %Z"), dry=dry, playlists=[])
    q_add, r_add, p_add, t_add = [], [], [], []
    for row in watched:
        pid, label = row[0].strip(), (row[1] if len(row) > 1 else row[0]).strip()
        try: name, tracks = fetch_playlist(pid)
        except Exception as e:
            res["playlists"].append(dict(id=pid, error=str(e)[-200:])); continue
        pl = dict(id=pid, name=name, tracks=len(tracks), rows=[])
        if len(tracks) >= 100: pl["warn"] = "embed lists at most 100 tracks: playlist may be longer"
        for t in tracks:
            a, ti, uri = t["artist"], t["title"], t["uri"]
            if (uri or f"{a}\t{ti}") not in known:
                t_add.append(f"{a}\t{ti}\t{pid}\t{uri}\t{time.strftime('%F')}"); known[uri or f"{a}\t{ti}"] = [a, ti, pid, uri]
            r = dict(artist=a, title=ti)
            if any(a.lower().startswith(b) for b in blk if b): r["state"] = "blocked"
            else:
                lib = [x for x in find_song.lookup(a, ti, usdb_ok=False)["library"]]
                stg_hit = [rel for (a2, t2, rel) in stg if match(a, ti, a2, t2)]
                qhit = [q for q in queue if len(q) >= 2 and match(a, ti, q[0], q[1])]
                if lib: r.update(state="in_library", where=lib[0])
                elif stg_hit:
                    k = "staged:" + stg_hit[0]
                    r.update(state="staged_pick" if k not in picked else "staged_pick_pending", where=stg_hit[0])
                    if k not in picked:
                        p_add.append(json.dumps(dict(kind="staged", key=k, rels=[stg_hit[0]], ts=time.strftime("%F %T"),
                                                     src=f"watched Spotify playlist {label} ({pid})"), ensure_ascii=False)); picked.add(k)
                elif qhit: r.update(state="already_queued", where=f"{qhit[0][0]} - {qhit[0][1]}")
                else:
                    r["state"] = "queued"
                    q_add.append(f"{a}\t{ti}\tyt\twatched Spotify playlist {label} ({pid}) {uri}")
                    r_add.append(f"{time.strftime('%F')}\t{a}\t{ti}\twatched Spotify playlist {label} (playlist_watch.py)")
                    queue.append([a, ti])
            pl["rows"].append(r)
        res["playlists"].append(pl)
    res.update(queued=len(q_add), staged_picks=len(p_add), new_tracks=len(t_add))
    if not dry:
        for f, rows in ((QUEUE, q_add), (REQS, r_add), (PICKS, p_add)):
            if rows:
                with open(f, "a", encoding="utf-8") as fh: fh.write("".join(x + "\n" for x in rows))
        if t_add:
            new = not TRACKS.exists()
            with open(TRACKS, "a", encoding="utf-8") as fh:
                if new: fh.write("#artist\ttitle\tplaylist_id\tspotify_uri\tfirst_seen\n")
                fh.write("".join(x + "\n" for x in t_add))
    with open(LOG, "a", encoding="utf-8") as fh: fh.write(json.dumps(res, ensure_ascii=False) + "\n")
    for pl in res["playlists"]:
        print(f"{pl.get('name', pl['id'])}: {pl.get('tracks', 0)} tracks {pl.get('error', '')}{pl.get('warn', '')}")
        for r in pl.get("rows", []): print(f"  {r['state']:<20} {r['artist']} - {r['title']}  {r.get('where', '')}")
    print(f"{'would queue' if dry else 'queued'} {len(q_add)}; {'would pick' if dry else 'picked'} {len(p_add)} staged; new tracks {len(t_add)}")
    return 0 if all("error" not in p for p in res["playlists"]) else 1


if __name__ == "__main__":
    sys.exit(main())
