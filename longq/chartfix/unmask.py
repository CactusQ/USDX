"""operator 12-10: only the n-word is censored. Restore asterisk-masked faggot/chink/fags (older censor.py masks) in charts.
usage: unmask.py --dry|--apply. Backup to ~/.local/state/ultrastar_backup/lyrics_sync_1210/<rel>. Only note TEXT + F->dominant type change."""
import sys, re, shutil, os, json, collections
sys.path.insert(0, str(Path := __import__("pathlib").Path(__file__).parent)); from common import *
MASK = re.compile(r"(?<![A-Za-z*])([A-Za-z])(\*{1,})([A-Za-z]{0,2})(s?)(?![A-Za-z*])")
def target(m):
    f, st, tail, s = m[1], m[2], m[3], m[4]; L = 1 + len(st) + len(tail) + len(s)
    if f.lower() == "n": return None
    key = (f.lower(), (tail + s).lower(), L)
    return {("c", "k", 5): "chink", ("c", "ks", 6): "chinks", ("f", "t", 6): "faggot", ("f", "ts", 7): "faggots", ("f", "s", 4): "fags", ("f", "", 3): None}.get(key)
def fix(lines):
    out = list(lines); n = 0; ph = []
    def flush():
        nonlocal n
        if not ph: return
        chars = []; txt = ""
        for i in ph:
            m = NOTE.match(lines[i].rstrip("\r\n"))
            # position of text start within the line
            ts = len(lines[i].rstrip("\r\n")) - len(m[5])
            for p, ch in enumerate(m[5]):
                if ch == "~": continue
                chars.append((i, ts + p)); txt += ch
        types = collections.Counter(NOTE.match(lines[i].rstrip("\r\n"))[1] for i in ph)
        types.pop("F", None)
        dom = types.most_common(1)[0][0] if types else ":"
        edits = {}; touched = set()
        for m in MASK.finditer(txt):
            w = target(m)
            if not w: continue
            w = (m[1].upper() if m[1].isupper() else m[1]) + w[1:]
            for k, ch in zip(range(m.start(), m.end()), w): edits[chars[k]] = ch; touched.add(chars[k][0])
            n += 1
        for (i, p), ch in edits.items(): out[i] = out[i][:p] + ch + out[i][p + 1:]
        for i in touched:
            if out[i][:1] == "F": out[i] = dom + out[i][1:]
    for i, l in enumerate(lines):
        if NOTE.match(l.rstrip("\r\n")): ph.append(i)
        else:
            flush(); ph = []
    flush()
    return out, n
if __name__ == "__main__":
    apply = "--apply" in sys.argv; tot = 0; files = []
    for rel, f in json.load(open(Path(__file__).parent / "mask_scan.json")):
        p = SONGS / rel; txt, enc = read(p); lines = txt.splitlines(keepends=True)
        new, n = fix(lines)
        if not n: continue
        tot += n; files.append(rel); print(n, rel)
        if apply:
            b = BK / rel; b.parent.mkdir(parents=True, exist_ok=True)
            if not b.exists(): shutil.copy2(p, b)
            tmp = p.with_name(p.name + ".unmasktmp"); tmp.write_bytes("".join(new).encode(enc)); os.replace(tmp, p)
    print(("APPLIED" if apply else "DRY"), len(files), "charts", tot, "words")
