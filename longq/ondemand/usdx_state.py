#!/usr/bin/env python3
"""Reader for the game's transport state (operator 2026-11-29 17:10).

The game rewrites ~/.local/share/usdx_ai/game_state.json about once per second:
{"screen": menu|songselect|sing|score, "playing": bool, "song": txt path, "pos_s": float,
 "ts": epoch, "last_input_ts": epoch, "pid": int}. A file older than 5 s (or missing) = game closed.
Import this from any job that must not disturb singing: is_singing(), idle_minutes(), quiet_prefix().
"""
import json
import os
import time

PATH = os.path.join(os.environ.get("HOME", ""), ".local/share/usdx_ai/game_state.json")
STALE_S = 5.0


def read(path=None, now=None):
    """The state dict, or None when the game is closed (missing, unreadable or older than 5 s)."""
    try:
        with open(path or PATH) as f:
            st = json.load(f)
        if (now if now is not None else time.time()) - float(st.get("ts", 0)) > STALE_S:
            return None
        return st
    except Exception:
        return None


def is_open(path=None, now=None):
    return read(path, now) is not None


def is_singing(path=None, now=None):
    st = read(path, now)
    return bool(st) and st.get("screen") == "sing"


def idle_minutes(path=None, now=None):
    """Minutes since the last key/mouse/pad input; None when the game is closed."""
    st = read(path, now)
    if not st:
        return None
    t = now if now is not None else time.time()
    return max(0.0, (t - float(st.get("last_input_ts", st.get("ts", t)))) / 60.0)


def may_install(path=None, now=None, hour=None):
    """Install / quit rule: game closed, or not singing and idle 10+ min, or 01:00-07:59 local and not singing."""
    st = read(path, now)
    if st is None:
        return True
    if st.get("screen") == "sing":
        return False
    h = time.localtime(now).tm_hour if hour is None and now is not None else (hour if hour is not None else time.localtime().tm_hour)
    if 1 <= h < 8:
        return True
    return (idle_minutes(path, now) or 0) >= 10


def quiet_prefix(path=None, now=None):
    """Command prefix that runs a heavy job at background priority while the game is singing."""
    return ["taskpolicy", "-b"] if is_singing(path, now) else []


def wait_until_not_singing(poll_s=5, max_wait_s=3600):
    """Pause a job (between steps) while someone is singing."""
    waited = 0
    while is_singing() and waited < max_wait_s:
        time.sleep(poll_s)
        waited += poll_s
    return waited


def run_pausable(cmd, timeout=3 * 3600, poll_s=2, **kw):
    """subprocess.run that freezes the whole child process group (SIGSTOP) while the game is singing and resumes it
    (SIGCONT) afterwards, so ffmpeg / whisper / demucs never cause audio dropouts. Returns the exit code."""
    import signal
    import subprocess
    p = subprocess.Popen(cmd, start_new_session=True, **kw)
    t0 = time.time()
    stopped = False
    try:
        while True:
            try:
                return p.wait(timeout=poll_s)
            except subprocess.TimeoutExpired:
                pass
            sing = is_singing()
            if sing and not stopped:
                os.killpg(p.pid, signal.SIGSTOP)
                stopped = True
            elif not sing and stopped:
                os.killpg(p.pid, signal.SIGCONT)
                stopped = False
            if not stopped and time.time() - t0 > timeout:
                os.killpg(p.pid, signal.SIGKILL)
                raise subprocess.TimeoutExpired(cmd, timeout)
    finally:
        if stopped:
            try:
                os.killpg(p.pid, signal.SIGCONT)
            except Exception:
                pass


if __name__ == "__main__":
    print(json.dumps({"open": is_open(), "singing": is_singing(), "idle_minutes": idle_minutes(), "may_install": may_install()}))
