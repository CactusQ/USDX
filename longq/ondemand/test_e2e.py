#!/usr/bin/env python3
"""End-to-end test of the on-demand download chain: no network, no GUI, no audio out loud.  ONE command:

    python3 ~/src/USDX/longq/ondemand/test_e2e.py

Fake lrclib (local HTTP), stub yt-dlp (silent wav), stub prep.py/censor.py, a temp HOME + config.ini whose SongDir1 is a temp dir.
Chain: request appended -> worker picks it up -> state queued/working/ready -> chart lands in <SongDir1>/_QUICK_LYRICS ->
retry of a failed row (widened search) -> ACK after played.tsv gets a row; plus orphan recovery, "already built" = ready,
state-path migration and a missing SongDir1 volume (skip + log, never the internal folder).  Findings: F15668 (this fix).
"""
import json, os, shutil, subprocess, sys, tempfile, threading, time, unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from pathlib import Path
from urllib.parse import parse_qs, urlparse

HERE = Path(__file__).resolve().parent
NEED = shutil.which("ffmpeg") and shutil.which("ffprobe")
DUR = 12                                   # seconds of the stub audio = lrclib duration

LRC = "\n".join(f"[00:{1 + i:02d}.00] Line number {i} goes here" for i in range(8))


def rec(rid, artist, title):
    return dict(id=rid, trackName=title, artistName=artist, albumName="x", duration=DUR, syncedLyrics=LRC)


# lowercase q -> results.  Only the exact strings below answer; everything else is [] (lrclib finds nothing for a long query).
LIB = {
    "ok artist good song": [rec(1, "Ok Artist", "Good Song")],
    "good song ok artist": [rec(1, "Ok Artist", "Good Song")],
    "retry band wide song": [rec(2, "Retry Band", "Wide Song")],      # only the bracket-stripped variant answers
    "electric band orphan song": [rec(3, "Electric Band", "Orphan Song")],
}

YT_STUB = f'''#!{sys.executable}
import sys, wave, time
a = sys.argv[1:]
time.sleep(0.4)
if "--print" in a:
    print("vid1\\t{DUR}\\tTopic - Topic\\tx")          # channel does not matter: duration matches
    sys.exit(0)
o = a[a.index("-o") + 1].replace("%(ext)s", "wav")
w = wave.open(o, "wb"); w.setnchannels(1); w.setsampwidth(2); w.setframerate(8000); w.writeframes(b"\\0\\0" * 8000 * {DUR}); w.close()
print("PCT 100.0%", flush=True)
'''

PREP_STUB = '''import sys, os, json, subprocess, urllib.request, urllib.parse, time
from pathlib import Path
sd, src, artist, title = Path(sys.argv[1]), Path(sys.argv[2]), sys.argv[3], sys.argv[4]
time.sleep(0.4)
sd.mkdir(parents=True, exist_ok=True)
subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-y", "-i", str(src), "-ar", "44100", "-c:a", "libmp3lame", str(sd / "audio.mp3")], check=True)
u = os.environ["USDX_LRCLIB_URL"] + "/api/search?" + urllib.parse.urlencode({"q": f"{artist} {title}"})
res = json.load(urllib.request.urlopen(u, timeout=10))
if res: (sd / "lrclib.json").write_text(json.dumps(res[0])); print("LRCLIB", res[0]["id"])
else: print("LRCLIB none")
'''


class FakeLrclib:
    def __init__(self):
        self.queries = []
        outer = self

        class H(BaseHTTPRequestHandler):
            def do_GET(self):
                q = parse_qs(urlparse(self.path).query).get("q", [""])[0]
                outer.queries.append(q.lower())
                body = json.dumps(LIB.get(q.lower(), [])).encode()
                self.send_response(200); self.send_header("Content-Length", str(len(body))); self.end_headers(); self.wfile.write(body)

            def log_message(self, *a):
                pass
        self.srv = ThreadingHTTPServer(("127.0.0.1", 0), H)
        self.url = f"http://127.0.0.1:{self.srv.server_address[1]}"
        threading.Thread(target=self.srv.serve_forever, daemon=True).start()


@unittest.skipUnless(NEED, "ffmpeg/ffprobe missing")
class E2E(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.fake = FakeLrclib()

    @classmethod
    def tearDownClass(cls):
        cls.fake.srv.shutdown(); cls.fake.srv.server_close()

    def setUp(self):
        self.t = Path(tempfile.mkdtemp(prefix="od-e2e-"))
        self.addCleanup(shutil.rmtree, self.t, True)
        self.home, self.data = self.t / "home", self.t / "data"
        self.ssd = self.t / "ssd" / "songs"
        self.ssd.mkdir(parents=True)
        (self.data / "songs").mkdir(parents=True)             # the internal default folder: must stay empty
        self.set_songdir1(str(self.ssd))
        prio = self.t / "prio"; prio.mkdir()
        (prio / "prep.py").write_text(PREP_STUB)
        (prio / "censor.py").write_text("def censor_lines(body):\n    return body, 0\n")
        yt = self.t / "yt-dlp"; yt.write_text(YT_STUB); yt.chmod(0o755)
        self.env = {**os.environ, "HOME": str(self.home), "USDX_DATA": str(self.data), "USDX_PRIO": str(prio), "USDX_YTDLP": str(yt),
                    "USDX_LRCLIB_URL": self.fake.url, "USDX_LOUDNESS_TSV": str(self.t / "loudness.tsv"), "USDX_OD_QUIET": "1"}
        self.od = self.home / ".local/share/usdx_ai/ondemand"
        (self.home / ".local/share/usdx_ai").mkdir(parents=True)

    # ---- helpers
    def set_songdir1(self, v):
        (self.data / "config.ini").write_text(f"[Sound]\nMic=1\n\n[Directories]\nSongDir1={v}\nWebScoresDir=\n\n[Jukebox]\nX=1\n")

    def run_py(self, *args, watch=None):
        p = subprocess.Popen([sys.executable, str(HERE / "ondemand.py"), *args], env=self.env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True)
        seen = {}

        def sample():
            for rid, row in self.state().items():
                if not seen.get(rid) or seen[rid][-1] != row[1]:
                    seen.setdefault(rid, []).append(row[1])
        while p.poll() is None:
            if watch is not None:
                sample()
            time.sleep(0.02)
        if watch is not None:
            sample()          # the last write can land between the final poll and the exit
        out = p.communicate()[0]
        self.assertEqual(p.returncode, 0, out)
        return (out, seen) if watch is not None else out

    def request(self, q):
        return self.run_py("--request", q).strip()

    def state(self):
        p, rows = self.od / "state.tsv", {}
        if p.exists():
            for ln in p.read_text(encoding="utf-8").splitlines():
                f = ln.split("\t")
                if len(f) >= 5:
                    rows[f[0]] = f
        return rows

    def quick(self, root=None):
        return (root or self.ssd) / "_QUICK_LYRICS"

    # ---- the chain
    def test_full_chain(self):
        # 1 request appended -> worker -> queued/working/ready, two requests so the second one is seen waiting
        ida = self.request("Ok Artist Good Song")
        idb = self.request("Retry Band Wide Song (Alt Name)")
        self.assertEqual(len((self.od / "requests.tsv").read_text().splitlines()), 2)
        out, seen = self.run_py("--once", watch=True)
        self.assertEqual(seen[ida][-1], "ready", out)
        self.assertIn("working", seen[ida])
        self.assertEqual(seen[idb][0], "queued")                    # waited in line while the first one built
        # 2 chart landed in SongDir1/_QUICK_LYRICS, never in the internal folder
        txt = self.quick() / "Ok Artist - Good Song (quick)" / "Ok Artist - Good Song.txt"
        self.assertTrue(txt.is_file(), out)
        body = txt.read_text()
        self.assertIn("#TITLE:Good Song", body)
        self.assertIn("\nF ", body)
        self.assertTrue((txt.parent / "Ok Artist - Good Song.mp3").is_file())
        self.assertTrue((txt.parent / "cover.jpg").is_file())
        self.assertFalse(list((self.data / "songs").rglob("*")), "internal songs folder must stay empty")
        st = self.state()
        self.assertEqual((st[ida][1], st[ida][3], st[ida][5], st[ida][6]), ("ready", str(txt), "done", "100"))
        self.assertEqual(json.loads((self.od / f"{ida}.json").read_text())["txt"], str(txt))
        self.assertIn("ready", (self.od / "events.tsv").read_text())
        # 3 the second request has no lyrics for the full query: failed, shown with the reason
        self.assertEqual(st[idb][1], "failed", out)
        self.assertIn("no synced lyrics", st[idb][3])
        # no new request = no new attempt (retry only on request)
        nq = len(self.fake.queries)
        self.run_py("--once")
        self.assertEqual(len(self.fake.queries), nq)
        # 4 RETRY: the game appends the same query again; the worker takes a fresh attempt with a widened lyrics search
        self.request("Retry Band Wide Song (Alt Name)")
        out = self.run_py("--once")
        st = self.state()
        self.assertEqual(st[idb][1], "ready", out)
        self.assertTrue((self.quick() / "Retry Band - Wide Song (quick)" / "Retry Band - Wide Song.txt").is_file())
        self.assertIn("retry band wide song", self.fake.queries)    # the bracket-stripped variant
        # 5 "already built" is ready, not a failure (a different wording of the same song)
        idc = self.request("Good Song Ok Artist")
        self.run_py("--once")
        self.assertEqual(self.state()[idc][1], "ready")
        self.assertEqual(self.state()[idc][3], str(txt))
        # 6 ACK: played.tsv gets a row (another songs root, same folder/file tail): the row leaves the list, the song stays
        (self.od / "played.tsv").write_text("junk line without a path\n/old/internal/songs/_QUICK_LYRICS/Ok Artist - Good Song (quick)/Ok Artist - Good Song.txt\n")
        self.run_py("--once")
        st = self.state()
        self.assertEqual(st[ida][1], "acked")
        self.assertEqual(st[idc][1], "acked")                     # same chart
        self.assertEqual(st[idb][1], "ready")                     # not played yet
        self.assertTrue(txt.is_file())
        self.run_py("--once")                                     # acked stays acked, nothing rebuilt
        self.assertEqual(self.state()[ida][1], "acked")
        # 7 a failed row can be dismissed by hand (dismissed.tsv: id TAB the row epoch the player saw)
        idf = self.request("Nobody Nothing Here")
        self.run_py("--once")
        f = self.state()[idf]
        self.assertEqual(f[1], "failed")
        (self.od / "dismissed.tsv").write_text(f"{idf}\t{f[4]}\nbad row\n")
        self.run_py("--once")
        self.assertEqual(self.state()[idf][1], "acked")
        # asking for it again after a dismiss is a fresh attempt
        self.request("Nobody Nothing Here")
        self.run_py("--once")
        self.assertEqual(self.state()[idf][1], "failed")
        self.assertEqual(json.loads((self.od / f"{idf}.json").read_text())["seen"], 2)

    def test_orphan_queued_row_is_built(self):
        # F15668: "Frost Children Electric" sat queued 12-01..12-11 because only rows with no state were ever picked up
        rid = self.request("Electric Band Orphan Song")
        (self.od / "state.tsv").write_text(f"{rid}\tqueued\tElectric Band Orphan Song\twaiting in line\t1796113617\tdownload\t0\t24\n"
                                           f"{rid[:3]}x\tworking\tstale\tx\t1796113617\tlyrics\t66\t5\nmalformed\n")
        self.run_py("--once")
        st = self.state()
        self.assertEqual(st[rid][1], "ready")
        self.assertTrue((self.quick() / "Electric Band - Orphan Song (quick)").is_dir())

    def test_state_path_moves_to_songdir1(self):
        # a ready row still pointing at the old internal folder is rewritten when the chart exists under SongDir1
        rid = self.request("Ok Artist Good Song")
        self.run_py("--once")
        new = self.state()[rid][3]
        old = self.data / "songs/_QUICK_LYRICS/Ok Artist - Good Song (quick)/Ok Artist - Good Song.txt"
        rows = self.state()
        rows[rid][3] = str(old)
        (self.od / "state.tsv").write_text("".join("\t".join(r) + "\n" for r in rows.values()))
        self.run_py("--once")
        self.assertEqual(self.state()[rid][3], new)
        self.assertFalse(old.parent.exists())

    def test_missing_songdir1_volume_skips_and_logs(self):
        gone = self.t / "Volumes" / "SSD_PLAIN" / "UltraStar" / "songs"          # volume not mounted
        self.set_songdir1(str(gone))
        rid = self.request("Ok Artist Good Song")
        out = self.run_py("--once")
        self.assertIn("SKIP", out)
        self.assertEqual(self.state()[rid][1], "queued")
        self.assertIn("song drive", self.state()[rid][3])
        self.assertFalse((self.t / "Volumes").exists())
        self.assertFalse(list((self.data / "songs").rglob("*")), "never falls back to the internal folder")
        # drive back: the queued request is built there
        gone.mkdir(parents=True)
        self.run_py("--once")
        self.assertEqual(self.state()[rid][1], "ready")
        self.assertTrue((self.quick(gone) / "Ok Artist - Good Song (quick)").is_dir())
        self.assertFalse(list((self.data / "songs").rglob("*")))

    def test_unset_songdir1_uses_default_songs_folder(self):
        self.set_songdir1("")
        (self.data / "songs" / "_NEW_AI").mkdir()                    # a non-empty default folder (an empty one = library moved away)
        rid = self.request("Ok Artist Good Song")
        self.run_py("--once")
        self.assertEqual(self.state()[rid][1], "ready")
        self.assertTrue((self.data / "songs/_QUICK_LYRICS/Ok Artist - Good Song (quick)").is_dir())

    def test_unset_songdir1_and_empty_internal_folder_skips(self):
        # the library moved away: an empty real default folder is never written into
        self.set_songdir1("")
        rid = self.request("Ok Artist Good Song")
        out = self.run_py("--once")
        self.assertIn("SKIP", out)
        self.assertEqual(self.state()[rid][1], "queued")
        self.assertFalse(list((self.data / "songs").rglob("*")))


if __name__ == "__main__":
    unittest.main(verbosity=2)
