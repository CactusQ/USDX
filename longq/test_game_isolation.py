"""Regression (2026-12-11, finding F15658): no optional part may stop the game. Static checks that the isolation points stay:
chart loader catch-all -> SongError, on-demand builder detached, FX game-volume poll exception-safe, builder state parse tolerant.
Run: python3 longq/test_game_isolation.py"""
import re, sys
from pathlib import Path
SRC = Path(__file__).resolve().parent.parent / "src"
def body(path, start, end=None):
    t = (SRC / path).read_text(); i = t.index(start); return t[i:i + 6000] if end is None else t[i:t.index(end, i)]
# 1 a malformed chart ends in a log line, never an unhandled exception: Analyse and LoadOpenedSong both catch everything
a = body("base/USong.pas", "function TSong.Analyse(")
assert re.search(r"except\s+Log\.LogError\('Reading headers from file failed", a), "TSong.Analyse must keep its catch-all"
l = body("base/USong.pas", "function TSong.LoadOpenedSong(", "function StrToFloatI18n")
assert re.search(r"except\s+on E: Exception do\s+begin\s+Log\.LogError\(Format\('Error loading file", l), "LoadOpenedSong must keep its catch-all"
assert "ERROR_CORRUPT_SONG_NO_NOTES" in l and "MIN_BPM" in (SRC / "base/USong.pas").read_text()
s = body("screens/controllers/UScreenSingController.pas", "success := false;")
assert re.search(r"if \(not success\) then\s+begin.*?SongError\(\);\s+Exit;", s, re.S), "failed load must go to SongError, not crash"
# 2 on-demand builder: detached shell job, game never waits; state files read exception-safe with Def conversions
o = (SRC / "base/ULongqOnDemand.pas").read_text()
assert ">/dev/null 2>&1 &'" in o, "builder must run detached"
assert "StrToIntDef(P[2], 0)" in o and re.search(r"function ReadAll.*?except\s+Result := '';", o, re.S)
# 3 FX failure: game volume is a polled file, bad/missing content is ignored (game keeps last volume)
v = body("base/ULongqVolume.pas", "function LqMasterPoll(const Path: UTF8String): boolean;\nvar", "function LqMasterAmp")
assert "TryStrToInt" in v and re.search(r"except\s+end;", v)
print("PASS test_game_isolation")
