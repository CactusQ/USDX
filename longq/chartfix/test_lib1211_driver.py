"""new_gb must count by AUDIO mtime: a library move/copy resets folder mtime+birthtime (2026-12-11: SSD move made 825 old folders look new = 31.6 GB)."""
import os, sys, tempfile, time, unittest
from pathlib import Path
sys.path.insert(0, str(Path.home() / ".local/share/usdx_ai/library1211"))
import driver
class T(unittest.TestCase):
    def test_old_audio_in_fresh_folder_not_counted(self):
        s = Path(tempfile.mkdtemp()); (s / "_NEW_AI").mkdir(); (s / "_NEW_USDB").mkdir()
        old = s / "_NEW_AI" / "old"; new = s / "_NEW_USDB" / "new"; old.mkdir(); new.mkdir()
        for d, ts in ((old, time.mktime((2026, 11, 20, 0, 0, 0, 0, 0, -1))), (new, time.time())):
            (d / "a.mp3").write_bytes(b"x" * 1000); os.utime(d / "a.mp3", (ts, ts))   # folders themselves are all "fresh"
        driver.SONGS = s
        self.assertAlmostEqual(driver.new_gb(), 1000 / 1e9)
if __name__ == "__main__": unittest.main()
