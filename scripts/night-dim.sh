#!/usr/bin/env bash
# Dim the kitchen TV at night by lowering the X output brightness (software dimming via xrandr;
# the TV's own backlight is not reachable over HDMI on this box).
#
#   night-dim.sh [FROM] [TO] [LEVEL]      defaults: 23:00 04:00 0.4
#
# Idempotent: it sets the brightness the current time calls for, so run it from the kiosk user's
# crontab every few minutes (and @reboot). A reboot or an X restart during the night is then
# re-dimmed within one cron interval. Needs no sudo: the kiosk user owns the X session.
#   */5 * * * * /home/putu/.local/bin/night-dim.sh 23:00 04:00 0.4 >/dev/null 2>&1
#   @reboot sleep 90 && /home/putu/.local/bin/night-dim.sh 23:00 04:00 0.4 >/dev/null 2>&1
set -euo pipefail

FROM="${1:-23:00}"
TO="${2:-04:00}"
LEVEL="${3:-0.4}"
export DISPLAY="${DISPLAY:-:0}"

to_min() { local h m; IFS=: read -r h m <<<"$1"; echo $((10#$h * 60 + 10#$m)); }

now=$(( 10#$(date +%H) * 60 + 10#$(date +%M) ))
from=$(to_min "$FROM")
to=$(to_min "$TO")

if [ "$from" -gt "$to" ]; then                  # window crosses midnight (23:00-04:00)
  { [ "$now" -ge "$from" ] || [ "$now" -lt "$to" ]; } && night=1 || night=0
else
  { [ "$now" -ge "$from" ] && [ "$now" -lt "$to" ]; } && night=1 || night=0
fi
want=$([ "$night" -eq 1 ] && echo "$LEVEL" || echo 1.0)

# Every connected output (the TV is HDMI-1 today; this survives a port change).
mapfile -t outputs < <(xrandr --query | awk '/ connected/ {print $1}')
[ "${#outputs[@]}" -gt 0 ] || { echo "night-dim: no connected output on $DISPLAY" >&2; exit 1; }

verbose=$(xrandr --verbose)
for out in "${outputs[@]}"; do
  cur=$(awk -v o="$out" '$1==o {f=1} f && /Brightness:/ {print $2; exit}' <<<"$verbose")
  if ! awk -v a="${cur:-0}" -v b="$want" 'BEGIN{d=a-b; exit !(d<0.001 && d>-0.001)}'; then
    xrandr --output "$out" --brightness "$want"
    echo "night-dim: $out brightness ${cur:-?} -> $want ($(date +%H:%M))"
  fi
done
