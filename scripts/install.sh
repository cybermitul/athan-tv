#!/usr/bin/env bash
# athan-tv installer for a fresh Debian 13 (Trixie) minimal install. Idempotent: safe to re-run.
#
#   KIOSK_USER=mitul ./scripts/install.sh                      # kitchen TV (default profile)
#   PROFILE=livingroom KIOSK_USER=putu ./scripts/install.sh    # living-room touch panel
#
# Optional environment variables:
#   KIOSK_USER      user that auto-logs in and runs the display (required unless run via sudo)
#   PROFILE         kitchen (default: X11/Openbox/LightDM, nginx in Docker, /etc/default/athan) or
#                   livingroom (labwc kiosk set up separately, local backend on 127.0.0.1:8080,
#                   /etc/athan-tv/athan.conf + secrets.env); see docs/LIVINGROOM.md
#   LATITUDE / LONGITUDE   written to /etc/default/athan on first install
#   DISABLE_IOMMU=yes      add intel_iommu=off to GRUB (fixes silent HDMI audio on some
#                          Haswell/4th-gen Intel boxes -- see docs/TROUBLESHOOTING.md)
set -euo pipefail
export PATH="/usr/local/sbin:/usr/sbin:/sbin:$PATH"   # works even after plain `su`

[ "$(id -u)" -eq 0 ] || { echo "Run as root (su -)"; exit 1; }
KIOSK_USER="${KIOSK_USER:-${SUDO_USER:-}}"
[ -n "$KIOSK_USER" ] || { echo "Set KIOSK_USER, e.g.  KIOSK_USER=mitul $0"; exit 1; }
id "$KIOSK_USER" >/dev/null 2>&1 || { echo "User $KIOSK_USER does not exist"; exit 1; }
KIOSK_HOME=$(getent passwd "$KIOSK_USER" | cut -d: -f6)

REPO="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
ATHAN=/opt/athan
PROFILE="${PROFILE:-kitchen}"
case "$PROFILE" in
  kitchen)    CONF=/etc/default/athan;       CONF_EXAMPLE="$REPO/athan.conf.example" ;;
  livingroom) CONF=/etc/athan-tv/athan.conf; CONF_EXAMPLE="$REPO/athan.livingroom.conf.example" ;;
  *) echo "PROFILE must be kitchen or livingroom"; exit 1 ;;
esac
step(){ echo; echo "==> $*"; }
echo "Profile: $PROFILE (config $CONF)"

step "1/8 Installing packages"
apt-get update -qq
COMMON_PKGS="mpg123 ffmpeg alsa-utils curl jq at cron file ca-certificates python3 python3-caldav
  fonts-noto-core fonts-hosny-amiri fonts-noto-color-emoji"
if [ "$PROFILE" = kitchen ]; then
  # shellcheck disable=SC2086
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
    xserver-xorg openbox lightdm chromium unclutter $COMMON_PKGS >/dev/null
else
  # labwc + Chromium come from the living-room kiosk setup; only the athan parts here
  # shellcheck disable=SC2086
  DEBIAN_FRONTEND=noninteractive apt-get install -y -qq $COMMON_PKGS >/dev/null
fi

step "2/8 Installing Docker (if missing)"
if [ "$PROFILE" = kitchen ]; then
  if ! command -v docker >/dev/null; then
    curl -fsSL https://get.docker.com | sh
  fi
  systemctl enable --now docker >/dev/null
else
  echo "  Skipped: the living-room profile serves the page with athan-local.py (no Docker)"
fi

step "3/8 Copying files to $ATHAN"
install -d "$ATHAN/web/bg"
install -m 644 "$REPO/web/index.html" "$ATHAN/web/index.html"
install -m 644 "$REPO/web/livingroom.html" "$ATHAN/web/livingroom.html"
install -m 644 "$REPO/docker-compose.yml" "$ATHAN/docker-compose.yml"
install -m 644 "$REPO/config/nginx-default.conf" "$ATHAN/nginx.conf"
for s in schedule-athan.sh play-adhan.sh apply-config.sh fetch-media.sh fetch-news.py fetch-weather.py fetch-family.py fetch-markets.py setup-audio.sh test-feeds.py yt-channel-id.sh apply-us-news-settings.sh test-symbols.py set-conf.sh; do
  install -m 755 "$REPO/scripts/$s" "$ATHAN/$s"
done
install -m 644 "$REPO/config/logrotate-athan" /etc/logrotate.d/athan
install -d "$(dirname "$CONF")"
if [ ! -f "$CONF" ]; then
  install -m 644 "$CONF_EXAMPLE" "$CONF"
  [ -n "${LATITUDE:-}" ]  && sed -i "s/^LATITUDE=.*/LATITUDE=${LATITUDE}/"   "$CONF"
  [ -n "${LONGITUDE:-}" ] && sed -i "s/^LONGITUDE=.*/LONGITUDE=${LONGITUDE}/" "$CONF"
  echo "  Created $CONF -- review your location settings there."
else
  echo "  Keeping existing $CONF"
  if [ "$PROFILE" = livingroom ]; then
    # add settings that are new in this version, keeping every value already set
    added=""
    while IFS= read -r line; do
      key=${line%%=*}
      grep -q "^${key}=" "$CONF" || { printf '%s\n' "$line" >> "$CONF"; added="$added $key"; }
    done < <(grep -E '^[A-Z_]+=' "$CONF_EXAMPLE")
    [ -n "$added" ] && echo "  Added missing settings:$added"
  fi
fi
if [ "$PROFILE" = kitchen ]; then
  chmod 600 "$CONF"    # may hold the CalDAV password
  "$ATHAN/apply-config.sh"
  "$ATHAN/setup-audio.sh"
else
  chmod 644 "$CONF"    # no secrets here; the kiosk user's screen timers read it
  sed -i "s/^PIPEWIRE_USER=.*/PIPEWIRE_USER=$KIOSK_USER/" "$CONF"
  if [ ! -f /etc/athan-tv/secrets.env ]; then
    install -m 600 /dev/null /etc/athan-tv/secrets.env
    printf '%s\n' "# Nextcloud CalDAV for the living-room page (root only). Fill in on the box, never in chat:" \
      "#NC_URL=https://cloud.example" "#NC_USER=family-display" "#NC_APP_PASSWORD=" > /etc/athan-tv/secrets.env
  fi
  chmod 600 /etc/athan-tv/secrets.env
  "$ATHAN/apply-config.sh"
fi

step "4/8 Downloading backgrounds and adhan"
"$ATHAN/fetch-media.sh"

if [ "$PROFILE" = kitchen ]; then
  step "5/8 Starting web container on :8080"
  docker rm -f athan-display >/dev/null 2>&1 || true   # replaces a container created by an older manual `docker run`
  docker compose -f "$ATHAN/docker-compose.yml" up -d

  step "6/8 Configuring kiosk autologin for $KIOSK_USER"
  install -d /etc/lightdm/lightdm.conf.d
  sed "s/KIOSK_USER/$KIOSK_USER/" "$REPO/config/50-autologin.conf" > /etc/lightdm/lightdm.conf.d/50-autologin.conf
  install -d -o "$KIOSK_USER" -g "$KIOSK_USER" "$KIOSK_HOME/.config" "$KIOSK_HOME/.config/openbox"
  install -m 644 -o "$KIOSK_USER" -g "$KIOSK_USER" "$REPO/config/openbox-autostart" "$KIOSK_HOME/.config/openbox/autostart"
  usermod -aG audio,video "$KIOSK_USER"
else
  step "5/8 Starting the local backend on 127.0.0.1:8080"
  install -m 755 "$REPO/server/athan-local.py" "$ATHAN/athan-local.py"
  install -m 644 "$REPO/config/athan-local.service" /etc/systemd/system/athan-local.service
  systemctl daemon-reload
  systemctl enable athan-local.service >/dev/null
  systemctl restart athan-local.service

  step "6/8 Kiosk display"
  echo "  Skipped: labwc + Chromium kiosk for $KIOSK_USER is set up by the living-room setup script"
fi

step "7/8 Scheduling adhan, news, weather and family data (root crontab)"
systemctl enable --now atd cron >/dev/null
( crontab -l 2>/dev/null | grep -vE 'schedule-athan.sh|fetch-news.py|fetch-weather.py|fetch-family.py|fetch-markets.py' || true
  echo "5 0 * * * $ATHAN/schedule-athan.sh"
  echo "@reboot sleep 60 && $ATHAN/schedule-athan.sh"
  echo "*/15 * * * * $ATHAN/fetch-news.py >/dev/null 2>&1"
  echo "@reboot sleep 90 && $ATHAN/fetch-news.py >/dev/null 2>&1"
  echo "*/10 * * * * $ATHAN/fetch-weather.py >/dev/null 2>&1"
  echo "@reboot sleep 75 && $ATHAN/fetch-weather.py >/dev/null 2>&1"
  if [ "$PROFILE" = kitchen ]; then     # the living-room backend reads CalDAV itself; no markets slide
    echo "*/5 * * * * $ATHAN/fetch-family.py >/dev/null 2>&1"
    echo "@reboot sleep 80 && $ATHAN/fetch-family.py >/dev/null 2>&1"
    echo "*/10 * * * * $ATHAN/fetch-markets.py >/dev/null 2>&1"
    echo "@reboot sleep 85 && $ATHAN/fetch-markets.py >/dev/null 2>&1"
  fi
) | crontab -
"$ATHAN/fetch-news.py" || echo "  (news feeds unreachable right now -- cron retries every 15 min)"
"$ATHAN/fetch-weather.py" || echo "  (weather unreachable right now -- cron retries every 10 min)"
if [ "$PROFILE" = kitchen ]; then
  "$ATHAN/fetch-family.py" || echo "  (family calendar not reachable yet -- see docs/FAMILY.md)"
  "$ATHAN/fetch-markets.py" --force || echo "  (market data unreachable right now -- cron retries every 10 min)"
fi
"$ATHAN/schedule-athan.sh" || echo "  (could not fetch times now -- cron will retry)"
atq || true

step "8/8 Boot options"
if [ "$PROFILE" = livingroom ]; then
  echo "  Skipped on the living-room profile"
elif [ "${DISABLE_IOMMU:-no}" = "yes" ]; then
  if ! grep -q 'intel_iommu=off' /etc/default/grub; then
    sed -i 's/^GRUB_CMDLINE_LINUX_DEFAULT="\(.*\)"/GRUB_CMDLINE_LINUX_DEFAULT="\1 intel_iommu=off"/' /etc/default/grub
    update-grub
    echo "  intel_iommu=off added -- takes effect after reboot"
  else
    echo "  intel_iommu=off already set"
  fi
else
  echo "  Skipped (set DISABLE_IOMMU=yes if HDMI audio fails with 'Input/output error')"
fi

cat <<MSG

Done. Next:
  1. Check $CONF (location, audio), then:  $ATHAN/apply-config.sh
  2. Test audio:   $ATHAN/play-adhan.sh test
  3. Reboot:       reboot
MSG
