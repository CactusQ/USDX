"""lyrics-sync-1210 structural chart fixes, ONE chart or the whole library. Only note TEXT / DURATION change, never pitch/start/type (except slur-unmask F->dominant type).
 1 unmask   asterisk-masked non-n-word (chink, faggot, fags) -> real word (operator 12-10: only the n-word is censored)
 2 zero_len duration 0 note -> 1 beat when the next note starts >= 1 beat later (a 0-beat note scores nothing, shows nothing)
 3 overlap  note overlapping the next note of the same player -> previous note trimmed to end where the next starts (double-counted beats made full score unreachable)
 4 junk     "[?]" placeholder notes removed (plus the pure '~' hold directly after), "on[?]" -> "on"
 5 tilde    '~' glued to letters ("~r,", "love~") stripped; lone '~' hold notes stay
usage: fix_struct.py --dry|--apply [--only SUBSTR] [--min-age SEC] [--list FILE]. Backup: ~/.local/state/ultrastar_backup/lyrics_sync_1210/<rel> (first version kept)."""
import sys, re, os, time, shutil, json, subprocess, collections
sys.path.insert(0, str(__import__("pathlib").Path(__file__).parent)); from common import *
from unmask import fix as unmask_fix
PFX = re.compile(r"^([:*FRG]\s+-?\d+\s+)(-?\d+)(\s+-?\d+)")
def fix_chart(txt):
    """-> (new_txt, counts). line endings kept (splitlines keepends)."""
    lines = txt.splitlines(keepends=True); cnt = collections.Counter()
    new, n = unmask_fix(lines); cnt["unmask"] = n; lines = new
    rel = False; player = 1; keep = [True] * len(lines)
    for l in lines:
        if l.upper().startswith("#RELATIVE:") and l.split(":", 1)[1].strip().lower() == "yes": rel = True
    info = []  # (line idx, type, b, d, p, text, player)
    for i, l in enumerate(lines):
        s = l.rstrip("\r\n")
        if re.fullmatch(r"P\s*\d", s.strip()): player = int(s.strip()[1:]); continue
        m = NOTE.match(s)
        if m: info.append([i, m[1], int(m[2]), int(m[3]), int(m[4]), m[5], player])
    # 4 junk placeholders
    drop = set()
    for k, x in enumerate(info):
        t = x[5]
        if t.strip() == "[?]": drop.add(x[0]); cnt["junk"] += 1; 
        elif "[?]" in t:
            lines[x[0]] = lines[x[0]].replace("[?]", ""); x[5] = t.replace("[?]", ""); cnt["junk"] += 1
    for k, x in enumerate(info):
        if x[0] in drop and k + 1 < len(info) and info[k + 1][5].strip() == "~" and info[k + 1][6] == x[6]: drop.add(info[k + 1][0])
    # 5 tilde
    for x in info:
        t = x[5]
        if x[0] in drop or t.strip() == "~" or "~" not in t: continue
        if not re.sub(r"[~\s]", "", t): continue
        nt = t.replace("~", "")
        if t.startswith(" ") is False and nt[:1] == " ": nt = nt.lstrip(" ")   # glued continuation must stay glued
        s = lines[x[0]]; eol = s[len(s.rstrip("\r\n")):]; body = s.rstrip("\r\n")
        cut = len(body) - len(t) if t else len(body)
        lines[x[0]] = body[:cut] + nt + eol; x[5] = nt; cnt["tilde"] += 1
    # 6 (fix_1211) exact duplicate / "~"-or-empty twin on the same beat of the same player -> drop the twin (double-counted, overlap leftovers)
    prev = {}
    for x in info:
        if x[0] in drop: continue
        q = prev.get(x[6])
        if q is not None and q[2] == x[2] and q[1] == x[1] and (q[3:6] == x[3:6] or x[5].strip() in ("", "~") or q[5].strip() in ("", "~")):
            dx = x if (x[5].strip() in ("", "~") or q[3:6] == x[3:6]) else q
            drop.add(dx[0]); cnt["dup_note"] += 1
            if dx is q: prev[x[6]] = x
            continue
        prev[x[6]] = x
    # 7 (fix_1211) empty-text scored note continuing a line -> "~" hold; empty zero-length note -> dropped
    for x in info:
        if x[0] in drop or x[1] == "F" or x[5].strip() != "": continue
        if x[3] <= 0: drop.add(x[0]); cnt["empty_zero"] += 1; continue
        s_ = lines[x[0]]; eol = s_[len(s_.rstrip("\r\n")):]; body = s_.rstrip("\r\n")
        lines[x[0]] = body.rstrip(" ") + " ~" + eol; x[5] = "~"; cnt["empty_tilde"] += 1
    # 8 (fix_1211) bracket / brace junk inside a syllable ("{lie", "there]") and "~~" -> stripped
    for x in info:
        t = x[5]
        if x[0] in drop or t.strip() in ("", "~"): continue
        nt = re.sub(r"[\[\]{}]", "", t) if re.search(r"[\[\]{}]", t) else t
        if nt.strip() and set(nt.strip()) == {"~"} and len(nt.strip()) > 1: nt = nt.replace("~~", "~").replace("~~", "~")
        if nt != t and nt.strip():
            s_ = lines[x[0]]; eol = s_[len(s_.rstrip("\r\n")):]; body = s_.rstrip("\r\n")
            lines[x[0]] = body[:len(body) - len(t)] + nt + eol; x[5] = nt; cnt["junk"] += 1
    # 2 + 3 per player in file order
    live = [x for x in info if x[0] not in drop]
    byp = collections.defaultdict(list)
    for x in live: byp[x[6]].append(x)
    for pl, ns in byp.items():
        for k, x in enumerate(ns):
            nxt = ns[k + 1] if k + 1 < len(ns) else None
            if x[3] <= 0 and (nxt is None or nxt[2] - x[2] >= 1):
                x[3] = 1; cnt["zero_len"] += 1; lines[x[0]] = PFX.sub(lambda m: m[1] + "1" + m[3], lines[x[0]], 1)
            if nxt is not None and not rel and x[2] < nxt[2] < x[2] + x[3]:
                x[3] = nxt[2] - x[2]; cnt["overlap"] += 1; lines[x[0]] = PFX.sub(lambda m: m[1] + str(x[3]) + m[3], lines[x[0]], 1)
    out = "".join(l for i, l in enumerate(lines) if i not in drop)
    return out, cnt
def snapshot(msg):
    subprocess.run([str(H / ".local/share/usdx_ai/bin/chart_history_snapshot.sh"), "usdx-lyrics-sync", msg], capture_output=True)
def process(p, apply, min_age=0):
    if time.time() - p.stat().st_mtime < min_age: return None
    txt, enc = read(p); new, cnt = fix_chart(txt)
    if new == txt or not sum(cnt.values()): return cnt if sum(cnt.values()) else None
    if apply:
        b = BK / p.relative_to(SONGS); b.parent.mkdir(parents=True, exist_ok=True)
        if not b.exists(): shutil.copy2(p, b)
        tmp = p.with_name(p.name + ".lsfixtmp"); tmp.write_bytes(new.encode(enc)); os.replace(tmp, p)
        if p.with_suffix(".reading").exists():
            subprocess.run([sys.executable, str(Path.home() / "src/USDX/longq/reading_gen.py"), str(p), "--force"], capture_output=True)
    return cnt
if __name__ == "__main__":
    a = sys.argv; apply = "--apply" in a
    only = a[a.index("--only") + 1] if "--only" in a else None
    min_age = int(a[a.index("--min-age") + 1]) if "--min-age" in a else 0
    tot = collections.Counter(); files = 0; rows = []
    for p in charts():
        if only and only.lower() not in str(p).lower(): continue
        if "_QUICK_LYRICS" in str(p): continue
        try: c = process(p, apply, min_age)
        except Exception as e: print("ERR", p, e); continue
        if c: files += 1; tot.update(c); rows.append((str(p.relative_to(SONGS)), dict(c)))
    json.dump(rows, open(Path(__file__).parent / ("fix_struct_applied.json" if apply else "fix_struct_dry.json"), "w"), ensure_ascii=False)
    print("APPLIED" if apply else "DRY", files, "charts", dict(tot))
