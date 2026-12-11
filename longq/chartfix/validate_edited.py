"""fix_1211: every chart edited this session must still parse cleanly (operator 12-11: stability > features). usage: validate_edited.py [--rollback]
Checks: headers TITLE/ARTIST/BPM, audio file exists, ends with E, >=1 note, every line is a header/note/break/P-marker/E/blank, no negative durations
(a rollback restores the first backup under ultrastar_backup/fix_1211)."""
import sys, re, shutil
sys.path.insert(0, __import__("pathlib").Path(__file__).parent.as_posix()); from common import *
LINE = re.compile(r"^([:*FRG]\s+-?\d+\s+-?\d+\s+-?\d+(\s.*)?|\s*-\s*-?\d+(\s+-?\d+)?\s*|P\s*\d\s*|E\s*|#.*|\s*)$")
def check(p):
    txt, enc = read(p); h, notes, lines = parse(txt); bad = []
    for k in ("TITLE", "ARTIST", "BPM"):
        if not h.get(k): bad.append("no #" + k)
    try:
        if float(h.get("BPM", "x").replace(",", ".")) <= 0: bad.append("bpm<=0")
        float(h.get("GAP", "0").replace(",", "."))
    except ValueError: bad.append("bad BPM/GAP")
    a = h.get("MP3") or h.get("AUDIO")
    if not a or not (p.parent / a).is_file(): bad.append("audio missing")
    if not txt.rstrip().endswith("E"): bad.append("no E")
    if not notes: bad.append("no notes")
    if any(n["d"] < 0 for n in notes): bad.append("negative duration")
    for i, l in enumerate(txt.splitlines()):
        if not LINE.match(l): bad.append("line %d: %r" % (i + 1, l[:40])); break
    return bad
if __name__ == "__main__":
    if not songs_ok(): sys.exit("songs folder dangling (SSD missing)")
    n = badn = 0
    for b in sorted(BK.rglob("*.txt")):
        rel = b.relative_to(BK); p = SONGS / rel
        if not p.exists(): print("MISSING", rel); badn += 1; continue
        n += 1; bad = check(p)
        if bad:
            badn += 1; print("BAD", rel, bad)
            if "--rollback" in sys.argv and not bad == ["audio missing"]: shutil.copy2(b, p); print("  rolled back")
    print("checked", n, "bad", badn)
