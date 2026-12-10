"""operator 12-10: Korean/Japanese reading line joins syllables of one word with '-'."""
import importlib.util, pathlib
spec = importlib.util.spec_from_file_location("rg", pathlib.Path(__file__).with_name("reading_gen.py")); rg = importlib.util.module_from_spec(spec); spec.loader.exec_module(rg)
lines = [": 0 1 1 하", ": 1 1 1 나", ": 2 1 1 ~", "- 4", ": 5 1 1 너", ": 6 1 1  내", ": 7 1 1 love", ": 8 1 1 ly"]
order = rg.note_texts(lines)
out = rg.syllable_hyphens(lines, order, ["ha", "na", "~", "neo", " nae", "love", "ly"])
assert out == ["ha", "-na", "~", "neo", " nae", "love", "ly"]   # Latin notes never get a hyphen, out
print("ok")
# whole Hangul word on one note (quick charts) is split per syllable, no liaison across syllables
rom, _ = rg.load_romanizer(rg.DEFAULT_ROMANIZER)
wl = [": 0 4 0 어쩜", ": 4 4 0  이렇게"]
got = rg.split_hangul_words(wl, rg.note_texts(wl), ["eojjeom", " ireotge"], rom)
assert got == ["eo-jjeom", " i-reot-ge"], got
print("ok split")
