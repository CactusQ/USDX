"""lib1211 regression: a usdb outage (login max retries) must fall through to the AI build, not fail the row.
Run: ~/.local/share/usdx_ai/UltraSinger/.venv/bin/python -m unittest test_aiq_usdb_fallback"""
import sys, os, unittest, types
from pathlib import Path
BIN = Path.home() / ".local/share/usdx_ai/growth/bin"
sys.path.insert(0, str(BIN))
import ai_queue as q


class St:
    def __init__(self): self.log = []
    def step(self, name, **kw): self.log.append((name, kw))


class T(unittest.TestCase):
    def test_falls_through_pure(self):
        for s in ("usdb_unreachable", "usdb_no_audio_source", "usdb_error", "usdb_txt_fetch_failed"):
            self.assertTrue(q.usdb_falls_through({"status": s}), s)
        self.assertTrue(q.usdb_falls_through(None))
        for s in ("usdb_ok", "usdb_exists", "usdb_hit_dry"):
            self.assertFalse(q.usdb_falls_through({"status": s}), s)

    def test_login_failure_returns_unreachable(self):
        import usdb, step2_match
        o = (usdb.search, usdb.login, step2_match.pick)
        try:
            usdb.search = lambda a="", t="", limit=50: ([{"id": 1, "title": "X"}], 0)
            step2_match.pick = lambda rows, arts, t: {"id": 1, "title": "X", "artist": "A"}
            def boom(): raise ConnectionError("Max retries exceeded")
            usdb.login = boom
            u = q.usdb_check("A", "X", St(), False)
            self.assertEqual(u["status"], "usdb_unreachable")
            self.assertTrue(q.usdb_falls_through(u))
        finally:
            usdb.search, usdb.login, step2_match.pick = o

class D(unittest.TestCase):
    def test_dangling_symlink_guard(self):
        import tempfile
        d = Path(tempfile.mkdtemp()); os.symlink(d / "gone", d / "songs")
        old = q.LIVE
        try:
            q.LIVE = str(d / "songs"); self.assertTrue(q.dangling_songs())
            os.unlink(d / "songs"); os.mkdir(d / "songs"); self.assertFalse(q.dangling_songs())
        finally: q.LIVE = old
if __name__ == "__main__": unittest.main()
