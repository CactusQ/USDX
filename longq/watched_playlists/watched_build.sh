#!/bin/zsh
# ASK6765_113008 (ask #6859 "FETCH THEM DAILY ... ADD THOSE SONGS"): the 01:15 playlist watch only queued; the builder
# loop (requests_loop.sh) stopped with the 11-23 pause, so watched tracks never got built. One pass, watched rows only.
# Yields: waits for 1-min load < 30, gives up at 07:30 (next night retries). Done rows skip inside ai_queue.py.
G="$HOME/.local/share/usdx_ai/growth"; PY="$HOME/.local/share/usdx_ai/UltraSinger/.venv/bin/python"
exec 9>>"$G/work/aiq/.watched_build.lock"; zmodload zsh/system; zsystem flock -t 0 "$G/work/aiq/.watched_build.lock" || exit 0
while (( $(sysctl -n vm.loadavg | awk '{print int($2)}') >= 30 )); do
  h=$(date +%H%M); (( 10#$h >= 730 && 10#$h < 2000 )) && { echo "$(date '+%F %T') load never < 30, retry next night"; exit 0; }
  sleep 300
done
T="$G/work/aiq/queue_watched_pass.tsv"
{ head -1 "$G/work/aiq/queue_requests_live.tsv" | grep '^#'; grep 'watched Spotify playlist' "$G/work/aiq/queue_requests_live.tsv"; } > "$T"
[ -e "$G/work/aiq/STOP" ] && exit 0
AIQ_EARLY_MAX=26 nice -n 15 arch -arm64 "$PY" "$G/bin/ai_queue.py" "$T"
echo "$(date '+%F %T') watched pass done"
