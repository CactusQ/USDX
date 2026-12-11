#!/usr/bin/env python3
"""No-network regression tests for ondemand.py. Run: python3 longq/ondemand/test_ondemand.py"""
import os, re, sys, unittest
from pathlib import Path
sys.path.insert(0, str(Path(__file__).resolve().parent))
import ondemand as od

LRC = "\n".join(f"[00:{10 + 4 * i:02d}.00] Line number {i} goes here" for i in range(8)) + "\n[00:50.00] \n[00:52.00] ♪\n"


class T(unittest.TestCase):
    def test_songs_ready_dangling_symlink(self):
        import tempfile
        d = Path(tempfile.mkdtemp()); (d / "real").mkdir(); os.symlink(d / "real", d / "ok"); os.symlink(d / "gone", d / "bad")
        self.assertTrue(od.songs_ready(d / "real")); self.assertTrue(od.songs_ready(d / "ok")); self.assertFalse(od.songs_ready(d / "bad"))

    def test_parse_skips_blank_and_symbol_lines(self):
        self.assertEqual(len(od.parse_lrc(LRC)), 8)

    def test_chart_is_valid_and_freestyle_only(self):
        txt = od.build_chart("A", "T", LRC, 80.0, "a.mp3", "a [CO].jpg")
        lines = txt.splitlines()
        self.assertEqual(lines[-1], "E")
        prev = -1
        for ln in lines:
            if ln[:2] == "F ":
                _, s, d, p, _t = ln.split(" ", 4)
                self.assertGreaterEqual(int(s), prev); self.assertGreaterEqual(int(d), 1); prev = int(s) + int(d)
            elif ln[:2] == "- ":
                self.assertGreaterEqual(int(ln.split()[1]), prev - 1)
        self.assertFalse(any(l[:2] in (": ", "* ", "R ", "G ") for l in lines), "scored notes must not appear")
        self.assertIn("#BPM:300", txt); self.assertIn("#GAP:10000", txt)
        self.assertEqual(sum(l[:2] == "F " for l in lines), 8 * 5)

    def test_words_keep_leading_space_except_line_start(self):
        txt = od.build_chart("A", "T", LRC, 80.0, "a.mp3", "a [CO].jpg")
        self.assertIn(" 0 Line\n", txt); self.assertIn(" 0  number\n", txt)

    def test_hard_slur_masked_other_swears_kept(self):
        lrc = LRC.replace("goes here", "fuck that nigga", 1)
        txt = od.build_chart("A", "T", lrc, 80.0, "a.mp3", "a [CO].jpg")
        self.assertIn("fuck", txt); self.assertNotIn("nigga", txt)   # operator 11-09 slur mask, 11-29 no other censoring

    def test_only_n_word_censored(self):
        # operator 12-10: only the n-word is censored; faggot, chink etc. are shown in full
        lrc = LRC.replace("goes here", "faggot chink spic nigga", 1)
        txt = od.build_chart("A", "T", lrc, 80.0, "a.mp3", "a [CO].jpg")
        for w in ("faggot", "chink", "spic"): self.assertIn(w, txt)
        self.assertNotIn("nigga", txt)

    def test_too_few_lines_rejected(self):
        with self.assertRaises(ValueError):
            od.build_chart("A", "T", "[00:01.00] one\n[00:03.00] two", 30.0, "a", "b")

    def test_clean_title(self):
        self.assertEqual(od.clean_title("Bruno Mars", "Bruno Mars - Locked Out Of Heaven"), "Locked Out Of Heaven")
        self.assertEqual(od.clean_title("Bruno Mars", "Just The Way You Are"), "Just The Way You Are")

    def test_pick_candidate(self):
        rs = [dict(artistName="Bruno Mars", trackName="Locked Out Of Heaven (Live)", duration=230, syncedLyrics="x"),
              dict(artistName="Other", trackName="Locked Out Of Heaven", duration=230, syncedLyrics="x"),
              dict(artistName="Bruno Mars", trackName="Locked Out Of Heaven", duration=233, syncedLyrics="x", id=7)]
        self.assertEqual(od.pick_candidate("bruno mars locked out of heaven", rs)["id"], 7)
        self.assertIsNone(od.pick_candidate("bruno mars grenade", rs))
        self.assertIsNone(od.pick_candidate("bruno mars locked out of heaven", [dict(rs[2], syncedLyrics="")]))

    def test_pick_video_prefers_duration_and_official(self):
        rows = [("a", "300", "Random", "Song"), ("b", "232", "Random", "Song"), ("c", "233", "Bruno Mars - Topic", "Song"),
                ("d", "233", "X", "Song (Live)")]
        self.assertEqual(od.pick_video(rows, "Bruno Mars", 233), "c")
        self.assertIsNone(od.pick_video([("a", "300", "x", "y")], "Bruno Mars", 233))

    def test_request_id_stable(self):
        self.assertEqual(od.req_id("Bruno  Mars - Grenade"), od.req_id("bruno mars grenade"))

    def test_retry_only_failed_and_newer_request(self):
        self.assertTrue(od.is_pending(None, 5))
        self.assertFalse(od.is_pending(["i", "ready", "q", __file__, "10"], 99))   # chart exists: nothing to do
        self.assertTrue(od.is_pending(["i", "ready", "q", "/gone/x.txt", "10"], 99))   # asked again and the chart is gone: rebuild
        self.assertFalse(od.is_pending(["i", "ready", "q", "/gone/x.txt", "10"], 5))
        # F15668: a queued/working row at worker start is an orphan of a killed run (Frost Children Electric sat queued 12-01..12-11)
        self.assertTrue(od.is_pending(["i", "working", "q", "", "10"], 5))
        self.assertTrue(od.is_pending(["i", "queued", "q", "waiting in line", "10"], 5))
        # retry is clock-free via the request-line count the last attempt saw
        self.assertTrue(od.is_pending(["i", "failed", "q", "x", "10"], 5, 2, 1))
        self.assertFalse(od.is_pending(["i", "failed", "q", "x", "10"], 99, 1, 1))
        self.assertTrue(od.is_pending(["i", "acked", "q", "x", "10"], 5, 3, 2))
        self.assertTrue(od.is_pending(["i", "failed", "q", "x", "10"], 11))
        self.assertFalse(od.is_pending(["i", "failed", "q", "x", "10"], 10))

    def test_progress_json_and_state_row(self):
        import json, tempfile
        d = Path(tempfile.mkdtemp())
        od.OD, od.STATE = d, d / "state.tsv"
        rows = {}
        pr = od.Progress(rows, "abc", "q one", "A - B")
        pr.update("lyrics", 0.5, force=True)
        j = json.loads((d / "abc.json").read_text())
        self.assertEqual((j["status"], j["step"], j["pct"]), ("working", "lyrics", 74))
        row = od.STATE.read_text().split("\t")
        self.assertEqual(len(row), 8); self.assertEqual(row[5], "lyrics")
        od.set_state(rows, "abc", "failed", "q one", "no synced lyrics\tfound", "lyrics", 74, 0)
        self.assertEqual(json.loads((d / "abc.json").read_text())["error"], "no synced lyrics found")
        self.assertEqual(len(od.read_state()["abc"]), 8)

    def test_suggestions_groups_and_versions(self):
        rs = [dict(artistName="Frank Ocean", trackName="Nights", duration=307.4, syncedLyrics="x"),
              dict(artistName="Frank Ocean", trackName="Frank Ocean - Nights", duration=470, syncedLyrics="x"),
              dict(artistName="Frank Ocean", trackName="Nights (Live)", duration=300, syncedLyrics="x"),
              dict(artistName="Frank Ocean", trackName="Ivy", duration=249, syncedLyrics=None),
              dict(artistName="Frank Ocean", trackName="Pyramids", duration=591, syncedLyrics="x"),
              dict(artistName="Other", trackName="Nights Remix", duration=200, syncedLyrics="x")]
        got = od.suggestions("frank ocean", rs)
        self.assertEqual([(a, t, g, l) for a, t, _, g, l in got],
                         [("Frank Ocean", "Nights", "A", ""), ("Frank Ocean", "Pyramids", "A", ""), ("Frank Ocean", "Nights", "A", "live"),
                          ("Other", "Nights Remix", "M", "remix")])  # M rows only appear when A+T hold fewer than 4
        self.assertEqual(got[0][2], 307)   # duplicate record (470 s) collapsed into the first one

    def test_suggestions_title_query_lists_artists(self):
        rs = [dict(artistName="Frank Ocean", trackName="Pyramids", duration=591, syncedLyrics="x"),
              dict(artistName="Cleopatra", trackName="Pyramids", duration=200, syncedLyrics="x"),
              dict(artistName="Ice Spice", trackName="Pyramids", duration=180, syncedLyrics="x")]
        got = od.suggestions("pyramids", rs)
        self.assertEqual({g for *_, g, _l in got}, {"T"})
        self.assertEqual({a for a, *_ in got}, {"Frank Ocean", "Cleopatra", "Ice Spice"})

    def test_suggestions_both_artist_and_title_blocks(self):
        rs = [dict(artistName="Frank Ocean", trackName="Nights", duration=307, syncedLyrics="x"),
              dict(artistName="Kaash Paige", trackName="Frank Ocean", duration=165, syncedLyrics="x"),
              dict(artistName="Someone", trackName="Frank Ocean", duration=170, syncedLyrics="x")]
        got = od.suggestions("frank ocean", rs)
        self.assertEqual([g for *_, g, _l in got][:1], ["A"])
        self.assertIn("T", [g for *_, g, _l in got])

    def test_write_suggest_format(self):
        import tempfile
        d = Path(tempfile.mkdtemp())
        od.OD, od.SUGGEST = d, d / "suggest.tsv"
        od.write_suggest("frank  ocean", [("Frank Ocean", "Nights", 307, "A", "")])
        l = od.SUGGEST.read_text().splitlines()
        self.assertTrue(l[0].startswith("#") and l[0].endswith("\tfrank ocean"))
        self.assertEqual(l[1], "Frank Ocean\tNights\t307\tA\t")
        od.write_suggest("x", error="boom")
        self.assertEqual(od.SUGGEST.read_text().splitlines()[1], "!boom")

    def test_suggestions_keep_symbols_and_squeeze_spaces(self):
        rs = [dict(artistName="Frank Ocean - Topic", trackName="Pink   White", duration=185, syncedLyrics="x"),
              dict(artistName="Frank Ocean", trackName="Pink + White", duration=185, syncedLyrics="x"),
              dict(artistName="Frank Ocean", trackName="Don't  Wanna Be", duration=100, syncedLyrics="x")]
        got = od.suggestions("frank ocean", rs)
        self.assertEqual([t for _, t, *_ in got], ["Pink + White", "Don't Wanna Be"])

    def test_notify_never_raises_and_escapes(self):
        calls = []
        real, real_front = od.subprocess.run, od.game_in_front
        od.subprocess.run = lambda cmd, **kw: calls.append(cmd)
        od.game_in_front = lambda: False
        try:
            od.notify('x"y', 'a\\b "quoted"')
        finally:
            od.subprocess.run, od.game_in_front = real, real_front
        self.assertEqual(len(calls), 1)
        self.assertNotIn('"quoted"', calls[0][2])

    def test_record_event_row(self):
        import tempfile
        od.EVENTS = Path(tempfile.mkdtemp()) / "events.tsv"
        od.OD = od.EVENTS.parent
        od.record_event("abc", "ready", "Frank Ocean \t Nights\n")
        row = od.EVENTS.read_text().splitlines()
        self.assertEqual(len(row), 1)
        p = row[0].split("\t")
        self.assertEqual(p[1:], ["abc", "ready", "Frank Ocean Nights"])

    def test_notify_skipped_when_game_in_front(self):
        calls = []
        real_run, real_front = od.subprocess.run, od.game_in_front
        od.subprocess.run = lambda cmd, **kw: calls.append(cmd)
        od.game_in_front = lambda: True
        try:
            od.notify("t", "x")
        finally:
            od.subprocess.run, od.game_in_front = real_run, real_front
        self.assertEqual(calls, [])

    def test_friendly_reason_hides_internals(self):
        self.assertEqual(od.friendly_reason("no synced lyrics found for this request"), "no synced lyrics")
        self.assertEqual(od.friendly_reason("Traceback boom"), "something went wrong")

    def test_backfill_replaces_in_place_keeping_names(self):
        import tempfile, json
        import backfill as bf
        root = Path(tempfile.mkdtemp())
        q = root / "A - B (quick)"; a = root / "A - B (AI)"; q.mkdir(); a.mkdir()
        (q / "A - B.mp3").write_bytes(b"old"); (q / "cover.jpg").write_bytes(b"c")
        (q / "A - B.txt").write_text("#TITLE:B\n#ARTIST:A\n#MP3:A - B.mp3\n#COVER:cover.jpg\n#BPM:300\n: 0 1 5 x\nE\n")
        (q / ".ondemand.json").write_text(json.dumps(dict(artist="A", title="B")))
        (a / "A - B (AI).mp3").write_bytes(b"new"); (a / "mv.mp4").write_bytes(b"v")
        (a / "A - B (AI).txt").write_text("#TITLE:B\n#ARTIST:A\n#MP3:A - B (AI).mp3\n#COVER:A - B (AI).jpg\n#VIDEO:mv.mp4\n#BPM:123\n: 0 4 7 la\nE\n")
        txt = bf.apply_scored(q, a)
        self.assertEqual(txt.name, "A - B.txt")                      # file name kept: the running game still finds it
        body = txt.read_text()
        self.assertIn("#MP3:A - B.mp3", body); self.assertIn("#COVER:cover.jpg", body); self.assertIn("#BPM:123", body)
        self.assertIn(": 0 4 7 la", body); self.assertEqual((q / "A - B.mp3").read_bytes(), b"new")
        self.assertTrue((q / "mv.mp4").exists())
        self.assertEqual([d.name for d, _ in bf.pending(root)], ["A - B (quick)"])
        bf.mark(q, {"artist": "A"}, scored="2026-11-29")
        self.assertEqual(bf.pending(root), [])
        bf.mark(q, {"artist": "A"}, scored="error:timed out")           # 12-07: one timeout is retried, the second is final
        self.assertEqual(len(bf.pending(root)), 1)
        bf.mark(q, {"artist": "A"}, scored="error:timed out", tries=bf.MAX_TRIES)
        self.assertEqual(bf.pending(root), [])



class DownloadsFixTests(unittest.TestCase):
    """F15668 (operator 2026-12-11 "the downloads section doesnt work"): SongDir1, retry widening, orphans, ACK. One test per step;
    the whole chain runs in test_e2e.py."""
    def setUp(self):
        import tempfile
        self.t = Path(tempfile.mkdtemp())
        self.keep = (od.DATA, od.OD, od.SONGS, od.REQ, od.STATE)
        od.DATA, od.OD, od.SONGS = self.t / "data", self.t / "od", self.t / "data/songs"
        od.REQ, od.STATE = od.OD / "requests.tsv", od.OD / "state.tsv"
        od.DATA.mkdir(); od.OD.mkdir()

    def tearDown(self):
        import shutil
        od.DATA, od.OD, od.SONGS, od.REQ, od.STATE = self.keep
        shutil.rmtree(self.t, True)

    def cfg(self, text):
        (od.DATA / "config.ini").write_text(text, encoding="utf-8")

    def test_songdir1_parsing(self):
        self.assertEqual(od.songdir1(), "")                                        # no config.ini
        self.cfg("[Sound]\nSongDir1=/wrong\n[Directories]\nsongdir1= /Volumes/X/songs \nWebScoresDir=\n")
        self.assertEqual(od.songdir1(), "/Volumes/X/songs")                          # right section, trimmed, key case-insensitive
        self.cfg("[Directories]\nSongDir1=\n")
        self.assertEqual(od.songdir1(), "")

    def test_quick_dir_never_falls_back_to_internal(self):
        ok = self.t / "ssd"; ok.mkdir()
        self.cfg(f"[Directories]\nSongDir1={ok}\n")
        self.assertEqual(od.quick_dir(), ok / "_QUICK_LYRICS")
        self.cfg(f"[Directories]\nSongDir1={self.t}/Volumes/gone/songs\n")
        od.SONGS.mkdir(); (od.SONGS / "_NEW_AI").mkdir()                           # a perfectly usable internal folder exists
        self.assertIsNone(od.quick_dir())                                          # volume missing: skip, not internal
        self.cfg("[Directories]\nSongDir1=\n")
        self.assertEqual(od.quick_dir(), od.SONGS / "_QUICK_LYRICS")               # unset: the default folder
        (od.SONGS / "_NEW_AI").rmdir()
        self.assertIsNone(od.quick_dir())                                          # EMPTY real default folder = library moved away
        od.SONGS.rmdir(); os.symlink(self.t / "nowhere", od.SONGS)
        self.assertIsNone(od.quick_dir())                                          # dangling default link
        os.unlink(od.SONGS); (self.t / "ssd2").mkdir(); os.symlink(self.t / "ssd2", od.SONGS)
        self.assertEqual(od.quick_dir(), od.SONGS / "_QUICK_LYRICS")               # default folder is a link to the SSD: fine

    def test_query_variants_widen_only_on_retry(self):
        q = "IU - Good day (좋은 날)"
        self.assertEqual(od.query_variants(q, 0), [q])
        v = od.query_variants(q, 1)
        self.assertEqual(v[0], q)
        for want in ("IU - Good day", "좋은 날", "IU 좋은 날"):
            self.assertIn(want, v)
        self.assertEqual(len(v), len(set(v)))
        self.assertIn("Some Song", od.query_variants("Some Song feat. Other Guy", 1))
        self.assertEqual(od.query_variants("Plain Song", 1), ["Plain Song"])

    def test_resolve_tries_variants_in_order(self):
        calls = []
        keep = (od.search_many, od.pick_candidate)
        od.search_many = lambda v: calls.append(v) or [v]
        od.pick_candidate = lambda v, res: {"hit": v} if v == "Wide Song" else None
        try:
            self.assertEqual(od.resolve("Wide Song (Alt)", 0), (None, "Wide Song (Alt)"))
            self.assertEqual(calls, ["Wide Song (Alt)"])
            self.assertEqual(od.resolve("Wide Song (Alt)", 1), ({"hit": "Wide Song"}, "Wide Song"))
        finally:
            od.search_many, od.pick_candidate = keep

    def test_install_stage_across_volumes_puts_chart_last(self):
        # F15668: SongDir1 on the SSD, stage dir on the internal disk: rename raised EXDEV and the build failed
        import errno
        stage, final = self.t / "stage", self.t / "ssd" / "X - Y (quick)"
        stage.mkdir(); final.parent.mkdir()
        for n in ("X - Y.mp3", "cover.jpg", ".ondemand.json", "X - Y.txt"):
            (stage / n).write_text(n)
        real, orig = Path.rename, []
        def boom(self_, tgt):
            raise OSError(errno.EXDEV, "Cross-device link")
        Path.rename = boom
        try:
            od.install_stage(stage, final, "X - Y")
        finally:
            Path.rename = real
        self.assertEqual(sorted(p.name for p in final.iterdir()), [".ondemand.json", "X - Y.mp3", "X - Y.txt", "cover.jpg"])
        self.assertEqual((final / "X - Y.txt").read_text(), "X - Y.txt")
        self.assertFalse(stage.exists())
        # any other OSError still surfaces
        stage.mkdir()
        Path.rename = lambda s_, t: (_ for _ in ()).throw(OSError(errno.EACCES, "no"))
        try:
            with self.assertRaises(OSError):
                od.install_stage(stage, self.t / "ssd" / "Z", "Z")
        finally:
            Path.rename = real

    def test_tail_matches_same_song_under_another_root(self):
        self.assertEqual(od.tail("/a/b/_QUICK_LYRICS/X - Y (quick)/X - Y.txt"), "X - Y (quick)/X - Y.txt")
        self.assertEqual(od.tail("/Volumes/SSD/songs/_QUICK_LYRICS/X - Y (quick)/X - Y.txt\n"), "X - Y (quick)/X - Y.txt")

    def test_migrate_paths_rewrites_only_when_file_found(self):
        qd = self.t / "ssd/_QUICK_LYRICS"
        (qd / "A - B (quick)").mkdir(parents=True)
        (qd / "A - B (quick)/A - B.txt").write_text("x")
        old = "/old/songs/_QUICK_LYRICS/A - B (quick)/A - B.txt"
        rows = {"r1": ["r1", "ready", "q", old, "1", "done", "100", "0"], "r2": ["r2", "ready", "q", "/old/Z (quick)/Z.txt", "1", "done", "100", "0"]}
        self.assertEqual(od.migrate_paths(rows, qd), 1)
        self.assertEqual(rows["r1"][3], str(qd / "A - B (quick)/A - B.txt"))
        self.assertEqual(rows["r2"][3], "/old/Z (quick)/Z.txt")                       # not found anywhere: untouched

    def test_prune_acked_played_and_dismissed_only(self):
        (od.OD / "played.tsv").write_text("garbage\n/x/songs/_QUICK_LYRICS/A - B (quick)/A - B.txt\n")
        (od.OD / "dismissed.tsv").write_text("f1\t100\nbad\nf2\tnotanumber\n")
        mk = lambda i, st, info, ep="100": [i, st, "q", info, ep, "done", "100", "0"]
        rows = {"r1": mk("r1", "ready", "/y/_QUICK_LYRICS/A - B (quick)/A - B.txt"), "r2": mk("r2", "ready", "/y/C (quick)/C.txt"),
                "f1": mk("f1", "failed", "no lyrics"), "f2": mk("f2", "failed", "no lyrics"), "f3": mk("f3", "failed", "no lyrics"),
                "f4": mk("f4", "queued", "waiting", "100")}
        self.assertEqual(od.prune_acked(rows), 2)
        self.assertEqual({k: v[1] for k, v in rows.items()}, {"r1": "acked", "r2": "ready", "f1": "acked", "f2": "failed", "f3": "failed", "f4": "queued"})
        rows["f1"][1], rows["f1"][4] = "failed", "101"                                # failed again after the dismiss: visible again
        self.assertEqual(od.prune_acked(rows), 0)

    def test_set_state_keeps_seen_across_updates(self):
        rows = {}
        od.set_state(rows, "r1", "queued", "q", "w", "download", 0, 0, seen=3)
        od.set_state(rows, "r1", "working", "q", "w", "download", 10, 5)
        self.assertEqual(od.read_json("r1")["seen"], 3)

    def test_read_requests_counts_lines_and_skips_junk(self):
        (od.OD / "requests.tsv").write_text("5\tA B\nnotab\nx\tA  B\n7\t\n9\tC D\n")
        got = {r[0]: r for r in od.read_requests()}
        self.assertEqual(got[od.req_id("A B")][3], 2)
        self.assertEqual(len(got), 2)


class KoreanQuery(unittest.TestCase):
    """12-10: a Hangul query matches an lrclib title whose Hangul sits in brackets"""
    def test_hangul_alt_title(self):
        r = [{"trackName": "Good day (좋은 날)", "artistName": "IU", "syncedLyrics": "x", "duration": 235}]
        self.assertIs(od.pick_candidate("IU 좋은 날", r), r[0])
        self.assertEqual(od.norm("IU 좋은 날"), "iu 좋은 날")

if __name__ == "__main__":
    unittest.main(verbosity=1)


class UsdxStateTests(unittest.TestCase):
    def _write(self, d, **kw):
        import json, os
        st = {"screen": "menu", "playing": False, "song": "", "pos_s": 0, "ts": 1000, "last_input_ts": 1000}
        st.update(kw)
        p = os.path.join(d, "g.json")
        open(p, "w").write(json.dumps(st))
        return p

    def test_state(self):
        import tempfile, usdx_state as u
        with tempfile.TemporaryDirectory() as d:
            p = self._write(d, screen="sing", last_input_ts=400)
            self.assertTrue(u.is_singing(p, now=1002))
            self.assertIsNone(u.read(p, now=1006))          # older than 5 s = game closed
            self.assertFalse(u.is_singing(p, now=1006))
            self.assertAlmostEqual(u.idle_minutes(p, now=1002), 10.0, places=1)
            self.assertEqual(u.quiet_prefix(p, now=1002), ["taskpolicy", "-b"])
            self.assertFalse(u.may_install(p, now=1002, hour=14))      # singing
            p = self._write(d, screen="songselect", last_input_ts=300)
            self.assertTrue(u.may_install(p, now=1002, hour=14))       # idle 11+ min
            p = self._write(d, screen="songselect", last_input_ts=990)
            self.assertFalse(u.may_install(p, now=1002, hour=14))      # active
            self.assertTrue(u.may_install(p, now=1002, hour=2))        # 01:00+
            self.assertTrue(u.may_install(d + "/none.json", now=1002)) # closed

    def test_pausable_runs(self):
        import usdx_state as u
        self.assertEqual(u.run_pausable(["true"], timeout=20), 0)


class LoudnessScanTests(unittest.TestCase):
    def test_parse(self):
        import loudness_scan as ls
        txt = "  Integrated loudness:\n    I:         -11.8 LUFS\n    Threshold: -22.0 LUFS\n  True peak:\n    Peak:       -0.4 dBFS\n"
        self.assertEqual(ls.parse_ebur128(txt), (-11.8, -0.4))
        self.assertIsNone(ls.parse_ebur128("I: -inf LUFS\nPeak: -inf dBFS"))
        self.assertIsNone(ls.parse_ebur128("nothing"))

    def test_scan_file_and_cache(self):
        import loudness_scan as ls, tempfile, subprocess, shutil
        if not shutil.which("ffmpeg"):
            self.skipTest("no ffmpeg")
        with tempfile.TemporaryDirectory() as d:
            mp3 = os.path.join(d, "t.mp3")
            subprocess.run(["ffmpeg", "-nostdin", "-v", "error", "-f", "lavfi", "-i", "sine=f=440:d=2", mp3], check=True)
            ls.TABLE = Path(d) / "l.tsv"
            rows = {}
            self.assertEqual(ls.scan_file(mp3, rows), "measured")
            self.assertEqual(ls.scan_file(mp3, rows), "same")
            ls.save(rows)
            self.assertIn(mp3, ls.load())

    def test_todo_skips_fresh_and_dedupes(self):
        import loudness_scan as ls, tempfile
        with tempfile.TemporaryDirectory() as d:
            sd = Path(d) / "A - B"; sd.mkdir()
            (sd / "a.mp3").write_bytes(b"x")
            (sd / "A - B.txt").write_text("#TITLE:B\n#MP3:a.mp3\n")
            (sd / "A - B [DUET].txt").write_text("#TITLE:B\n#MP3:a.mp3\n")
            self.assertEqual(len(ls.todo([Path(d)], {})), 1)
            m = str(int((sd / "a.mp3").stat().st_mtime))
            self.assertEqual(ls.todo([Path(d)], {str(sd / "a.mp3"): ("-11", "-1", m)}), [])
            self.assertEqual(len(ls.todo([Path(d)], {str(sd / "a.mp3"): ("-11", "-1", "0")})), 1)


class BackfillPickTests(unittest.TestCase):
    """2026-11-29: backfill skips songs already scored in the library and reuses the quick folder's audio"""
    def test_library_copy_ignores_quick_and_requested(self):
        import backfill as b, types
        fake = types.SimpleNamespace(lookup=lambda a, t, usdb_ok=True: {"library": ["_QUICK_LYRICS/X - Y (quick)/X - Y.txt", "_REQUESTED/X - Y/X - Y.txt"]})
        sys.modules["find_song"] = fake
        try:
            self.assertIsNone(b.library_copy("X", "Y"))
            fake.lookup = lambda a, t, usdb_ok=True: {"library": ["_QUICK_LYRICS/X - Y (quick)/X - Y.txt", "X - Y/X - Y.txt"]}
            self.assertEqual(b.library_copy("X", "Y"), "X - Y/X - Y.txt")
        finally:
            del sys.modules["find_song"]

    def test_local_audio(self):
        import backfill as b, tempfile
        with tempfile.TemporaryDirectory() as d:
            q = Path(d) / "X - Y (quick)"; q.mkdir()
            (q / "X - Y.txt").write_text("#TITLE:Y\n#MP3:X - Y.mp3\n")
            self.assertIsNone(b.local_audio(q))
            (q / "X - Y.mp3").write_bytes(b"x")
            self.assertEqual(b.local_audio(q), q / "X - Y.mp3")
