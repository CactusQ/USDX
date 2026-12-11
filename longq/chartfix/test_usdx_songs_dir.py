import os, sys, tempfile, unittest
from pathlib import Path
sys.path.insert(0, os.path.dirname(os.path.abspath(__file__)))
import usdx_songs_dir as U
def data(ini=None):
    d = Path(tempfile.mkdtemp())
    if ini is not None: (d / "config.ini").write_text(ini)
    return d
class T(unittest.TestCase):
    def test_default_and_config(self):
        d = data("[Directories]\nSongDir1=\n"); self.assertEqual(U.songs_dir(d), d / "songs")
        d = data("[Game]\nSongDir1=zzz\n[Directories]\nSongDir1=/Volumes/X/songs\n"); self.assertEqual(U.songs_dir(d), Path("/Volumes/X/songs"))
        d = data(); self.assertEqual(U.songs_dir(d), d / "songs")   # no config.ini at all
    def test_missing_volume_not_ok(self):
        d = data("[Directories]\nSongDir1=/Volumes/not-mounted/songs\n"); self.assertFalse(U.songs_ok(data=d))
    def test_empty_internal_dir_not_ok_but_populated_or_symlink_ok(self):
        d = data(); (d / "songs").mkdir(); self.assertFalse(U.songs_ok(data=d))
        (d / "songs" / "_NEW_AI").mkdir(); self.assertTrue(U.songs_ok(data=d))
        d2 = data(); real = Path(tempfile.mkdtemp()); os.symlink(real, d2 / "songs"); self.assertTrue(U.songs_ok(data=d2))
        d3 = data(); os.symlink(d3 / "gone", d3 / "songs"); self.assertFalse(U.songs_ok(data=d3))
    def test_ssd_dir_ok(self):
        ssd = Path(tempfile.mkdtemp()); d = data("[Directories]\nSongDir1=%s\n" % ssd); self.assertTrue(U.songs_ok(data=d))
    def test_rekey(self):
        t = Path(tempfile.mkdtemp()) / "l.tsv"; t.write_text("/old/songs/a/a.mp3\t-9\t1\t5\n/other/x.mp3\t-1\t1\t5\n")
        self.assertEqual(U.rekey_table(t, "/old/songs/", "/new/songs/"), 1)
        self.assertEqual(t.read_text(), "/new/songs/a/a.mp3\t-9\t1\t5\n/other/x.mp3\t-1\t1\t5\n")
        self.assertEqual(U.rekey_table(t, "/old/songs/", "/new/songs/"), 0)
if __name__ == "__main__": unittest.main()
