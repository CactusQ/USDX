#!/bin/zsh
# apply order: worst-5 then 4 wrong-audio; replace_audio only applies when its own agreement check passes; stops if the game opens
PY=~/.local/share/usdx_ai/UltraSinger/.venv/bin/python
cd ~/.local/share/usdx_ai/lyrics_sync_1210
for x in "$@"; do
  pgrep -x ultrastardx >/dev/null && { echo "GAME OPEN, stop"; exit 3; }
  nice -n 10 arch -arm64 $PY -u replace_audio.py "${x%%|*}" "${x##*|}" --apply 2>&1 | grep -v Warning | tail -3
done
