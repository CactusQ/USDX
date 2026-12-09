#!/bin/bash
# selftest.sh [song-folder] : run the longq app's scripted self-test (ULongqAutotest) on one song.
#   Windowed, background (no focus grab), game volume 0, Mac output muted first, scratch config,
#   scratch score DB, song library untouched. Prints the AUTOTEST log lines and screenshot paths.
# LONGQ_AUTOTEST_SCORE_TRANSITION=1 uses the hidden runner and checks the score exit.
# default song: _NEW_AI/f5ve - UFO (AI) from the stock app's library
set -uo pipefail
APP="${APP:-$HOME/.local/state/ultrastar_dev/UltraStar Deluxe longq.app}"
LIVE_SONGS="${LIVE_SONGS:-$HOME/Library/Application Support/UltraStarDeluxe2026.2.0/songs}"
SONG_DIR="${1:-$LIVE_SONGS/_NEW_AI/f5ve - UFO (AI)}"
if [ -n "${LONGQ_AUTOTEST_SCORE_TRANSITION:-}" ]; then
  APP="$APP" exec "$(dirname "$0")/hidden_test.sh" "$SONG_DIR"
fi
# The regular runner can affect the live GPU and output volume.
if pgrep -x ultrastardx >/dev/null; then echo "selftest: UltraStar is running (live session), not starting"; exit 3; fi
NAME="UltraStar Deluxe longq"   # data dir name: the promoted install reads it from longq_datadir
[ -s "$APP/Contents/MacOS/longq_datadir" ] && NAME="$(head -1 "$APP/Contents/MacOS/longq_datadir")"
DATA_DIR="$HOME/Library/Application Support/$NAME"
WORK="$(mktemp -d -t usdx-selftest)"
TEST_NAME="UltraStarDeluxe-${WORK##*/}"
LOG_DIR="$HOME/Library/Logs/$TEST_NAME"
# a COPY of the real score DB (highscores show, the real one is never written)
[ -f "$DATA_DIR/Ultrastar.db" ] && cp -p "$DATA_DIR/Ultrastar.db" "$WORK/scores.db"

osascript -e 'set volume output muted true' >/dev/null 2>&1 || true   # never unmuted here

mkdir -p "$WORK/songs" && ln -s "$SONG_DIR" "$WORK/songs/$(basename "$SONG_DIR")"
python3 - "${CONFIG_SRC:-$DATA_DIR/config.ini}" "$WORK/config.ini" <<'PY'
import sys, re
src, dst = sys.argv[1:]
try: t = open(src, encoding="utf-8", errors="replace").read()
except FileNotFoundError: t = ""
def put(t, sec, key, val):
    if re.search(rf"(?m)^\[{sec}\]", t) is None: t += f"\n[{sec}]\n"
    if re.search(rf"(?m)^{key}=", t): return re.sub(rf"(?m)^{key}=.*$", f"{key}={val}", t)
    return re.sub(rf"(?m)^\[{sec}\]\s*$", f"[{sec}]\n{key}={val}", t, count=1)
t = re.sub(r"(?ms)^\[Record\].*?(?=^\[|\Z)", "", t)          # no mic channels assigned
for sec, k, v in [("Directories", "SongDir1", ""), ("Sound", "BackgroundMusic", "Off"),
                  ("Sound", "PreviewVolume", "0"), ("Lyrics", "ReadingLine", "Above"),
                  ("Game", "Tabs", "Off")]:
    t = put(t, sec, k, v)
import os
# MODE=borderless reproduces the operator's live setup (Borderless at the desktop size)
t = put(t, "Graphics", "FullScreen", "Borderless" if os.environ.get("MODE") == "borderless" else "Off")
if os.environ.get("VIS"): t = put(t, "Graphics", "Visualization", os.environ["VIS"])   # Off/WhenNoVideo/On
open(dst, "w", encoding="utf-8").write(t)
PY
SHOTS="$HOME/Library/Application Support/$TEST_NAME/screenshots"

WINARGS="-window -resolution ${RES:-1280x720}"; [ "${MODE:-}" = borderless ] && WINARGS=""
SDL_MAC_BACKGROUND_APP=1 USDX_DATA_NAME="$TEST_NAME" LONGQ_AUTOTEST=1 LONGQ_AUTOTEST_SONG="${LONGQ_AUTOTEST_SONG:-}" \
  "$APP/Contents/MacOS/ultrastardx" $WINARGS \
  -songpath "$WORK/songs" -configfile "$WORK/config.ini" -scorefile "$WORK/scores.db" \
  > "$WORK/stdout.log" 2>&1 &
PID=$!
for _ in $(seq 1 180); do kill -0 $PID 2>/dev/null || break; sleep 1; done
if kill -0 $PID 2>/dev/null; then echo "selftest: TIMEOUT, killing"; kill $PID; RC=124; else wait $PID; RC=$?; fi

echo "selftest: exit=$RC  work=$WORK"
grep -h 'AUTOTEST\|reading\|Reading' "$LOG_DIR/Error.log" "$WORK/stdout.log" 2>/dev/null | sed 's/^/  /'
echo "screenshots:"; find "$SHOTS" -type f | sort | sed 's/^/  /'
exit $RC
