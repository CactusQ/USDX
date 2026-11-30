"""ASK6765_113008 / ask #6859 regression: Frank Ocean's official channel is "Blonded"."""
import types, ai_queue as q

def fake(lines):
    q.sh = lambda *a, **k: types.SimpleNamespace(stdout="\n".join(lines), returncode=0, stderr="")

def test_blonded_is_official():
    fake(["r4l9bFqgMaQ\t308\tBlonded\tFrank Ocean - Nights"])
    assert q.yt_official_audio("Frank Ocean", "Nights")[0] == "r4l9bFqgMaQ"

def test_fan_upload_still_rejected():
    fake(["vlaQu_rmIQo\t308\tnever blush\tNights (Lyric Video) - Frank Ocean"])
    assert q.yt_official_audio("Frank Ocean", "Nights") is None

def test_blonded_not_official_for_others():
    assert not q.is_official_channel(q.norm("Drake"), "Blonded")

if __name__ == "__main__":
    for n, f in list(globals().items()):
        if n.startswith("test_"): f(); print("ok", n)
