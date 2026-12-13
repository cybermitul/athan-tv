#!/usr/bin/env bash
# Play the adhan. Usage: play-adhan.sh [Fajr|Dhuhr|Asr|Maghrib|Isha|test]
# cron and the `at` jobs it queues run with PATH=/usr/bin:/bin; runuser and friends live in /usr/sbin
export PATH="/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin"
# Living-room profile keeps its config in /etc/athan-tv/athan.conf; the kitchen box in /etc/default/athan
CONF="${ATHAN_CONF:-$( [ -f /etc/athan-tv/athan.conf ] && echo /etc/athan-tv/athan.conf || echo /etc/default/athan)}"
# shellcheck source=/dev/null
[ -f "$CONF" ] && . "$CONF"
ALSA_DEVICE="${ALSA_DEVICE:-hdmi:CARD=HDMI,DEV=0}"
# setup-audio.sh shares HDMI with the news video through the "athan" mixer; play through it
# so the adhan never finds the device busy.
grep -q "^pcm.athan " /etc/asound.conf 2>/dev/null && ALSA_DEVICE=athan
AUDIO="${AUDIO:-/opt/athan/adhan.mp3}"
SCALE="${SCALE:-}"
PRAYER="${1:-test}"

if [ "$PRAYER" = "Fajr" ]; then
  [ -n "${FAJR_AUDIO:-}" ] && [ -f "$FAJR_AUDIO" ] && AUDIO="$FAJR_AUDIO"
  [ -n "${FAJR_SCALE:-}" ] && SCALE="$FAJR_SCALE"
fi

ARGS=(-q)
[ -n "$SCALE" ] && ARGS+=(-f "$SCALE")

# AUDIO_OUTPUT=pipewire (living-room profile): the kiosk user's PipeWire session owns the
# sound card, so decode here and play into that session as that user. Default: ALSA direct.
if [ "${AUDIO_OUTPUT:-alsa}" = "pipewire" ]; then
  PW_USER="${PIPEWIRE_USER:-putu}"
  PW_UID=$(id -u "$PW_USER")
  echo "$(date '+%F %T') playing $PRAYER: $AUDIO via PipeWire ($PW_USER)${SCALE:+ (scale $SCALE)}" >> /var/log/athan-schedule.log
  mpg123 "${ARGS[@]}" -s -r 48000 -e s16 --stereo "$AUDIO" |
    runuser -u "$PW_USER" -- env XDG_RUNTIME_DIR="/run/user/$PW_UID" \
      pw-play --raw --format s16 --rate 48000 --channels 2 -
  exit "${PIPESTATUS[1]}"
fi

ARGS+=(-o alsa -a "$ALSA_DEVICE")
echo "$(date '+%F %T') playing $PRAYER: $AUDIO on $ALSA_DEVICE${SCALE:+ (scale $SCALE)}" >> /var/log/athan-schedule.log
exec mpg123 "${ARGS[@]}" "$AUDIO"
