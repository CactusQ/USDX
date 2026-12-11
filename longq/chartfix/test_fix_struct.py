"""fix_1211 regression: leftovers of the 12-10 pass (dup notes, empty text, bracket junk, ~~). python3 test_fix_struct.py"""
import sys, unittest; sys.path.insert(0, __import__("pathlib").Path(__file__).parent.as_posix())
from fix_struct import fix_chart
H = "#TITLE:t\n#ARTIST:a\n#BPM:100\n#GAP:0\n"
def fx(body): return fix_chart(H + body)
class T(unittest.TestCase):
    def test_exact_dup_dropped(self):
        o, c = fx(": 10 4 5 la\n: 10 4 5 la\n: 20 2 5 x\nE\n"); self.assertEqual(o.count(": 10 4 5 la"), 1); self.assertEqual(c["dup_note"], 1)
    def test_tilde_twin_dropped_keeps_real(self):
        o, c = fx(": 97 1 67 ~\n: 97 2 72 lea\nE\n"); self.assertIn("lea", o); self.assertNotIn("67 ~", o)
    def test_empty_text_becomes_tilde(self):
        o, c = fx(": 10 4 5 la\n: 14 4 5\n- 30\nE\n"); self.assertIn(": 14 4 5 ~", o); self.assertEqual(c["empty_tilde"], 1)
    def test_empty_zero_len_dropped(self):
        o, c = fx(": 0 0 0\n: 10 4 5 la\nE\n"); self.assertNotIn(": 0 0 0", o)
    def test_junk_brackets(self):
        o, c = fx(": 10 4 5  {lie\n: 14 4 5 lie}\nE\n"); self.assertIn(": 10 4 5  lie", o); self.assertIn(": 14 4 5 lie\n", o)
    def test_double_tilde(self):
        o, c = fx(": 10 4 5 ~~\nE\n"); self.assertIn(": 10 4 5 ~\n", o)
    def test_distinct_notes_untouched(self):
        b = ": 10 4 5 la\n: 14 4 6 la\nE\n"; self.assertEqual(fx(b)[0], H + b)
class G(unittest.TestCase):
    def test_dangling_songs_symlink_skips(self):
        import common, tempfile, os
        d = tempfile.mkdtemp(); old = common.SONGS
        try:
            common.SONGS = __import__("pathlib").Path(d) / "songs"; os.symlink(d + "/gone", common.SONGS)
            self.assertFalse(common.songs_ok()); self.assertEqual(list(common.charts()), [])
            os.unlink(common.SONGS); os.mkdir(common.SONGS); self.assertTrue(common.songs_ok())
        finally: common.SONGS = old
if __name__ == "__main__": unittest.main()
