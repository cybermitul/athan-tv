# Living-room profile

One codebase drives two boxes. `PROFILE` picks how a box is built and which page it shows:

| | `kitchen` (default) | `livingroom` |
|---|---|---|
| Screen | 1080p TV, no touch | 15" 1024×768 touch panel (Posiflex XT-3815, Celeron J1900) |
| Display stack | X11 + Openbox + LightDM | labwc (Wayland) + Chromium kiosk, set up separately |
| Page | `web/index.html` | `web/livingroom.html` |
| Served by | nginx in Docker, `127.0.0.1:8080` | `server/athan-local.py` (systemd `athan-local`), `127.0.0.1:8080` |
| Config | `/etc/default/athan` (600) | `/etc/athan-tv/athan.conf` (644, no secrets) |
| Calendar/lists | `fetch-family.py` cron → `family.json` (Radicale, read-only `tv` user) | backend reads CalDAV live (Nextcloud), creds in `/etc/athan-tv/secrets.env` (600) |
| Adhan audio | ALSA direct (HDMI) | PipeWire, played into the kiosk user's session |

Scripts find their config the same way on both boxes: `$ATHAN_CONF` if set, else
`/etc/athan-tv/athan.conf` if it exists, else `/etc/default/athan`.

## Install / update

On the box, from a checkout of this repo:

```bash
sudo PROFILE=livingroom KIOSK_USER=putu ./scripts/install.sh
```

It installs only what the athan parts need (`python3-caldav at cron mpg123` and fonts), copies the
page and scripts to `/opt/athan`, creates `/etc/athan-tv/athan.conf` from
`athan.livingroom.conf.example` (or adds settings that are new, keeping your values), creates an
empty root-only `/etc/athan-tv/secrets.env`, starts `athan-local`, and sets root's cron for prayer
times, news and weather. It does not touch the display stack, GRUB or Docker.

## The page

- **Top bar:** clock, Gregorian + Hijri date, next prayer with countdown (amber in the last 10 min).
  In Ramadan (Hijri month 9) a line shows sehri end (Aladhan's Imsak) and iftar (Maghrib) with a countdown.
- **Tabs (bottom left):** Home · Week · Lists · Photos. Other tabs return to Home after 90 s without a touch.
  `http://localhost:8080/#week` (or `#lists`, `#photos`) opens a tab directly.
- **Home:** today's prayer times (Jumu'ah on Fridays) and the family calendar for today + 3 days
  (`LR_CALENDAR_DAYS`).
- **Bottom:** weather + alerts (`weather.json`), one ticker mixing the Bengali feeds (`NEWS_FEEDS`) and
  NYC local news (`US_NEWS_FEEDS`, labelled `NYC` on this box).
- Light on purpose for the J1900: no background photos, no blur, one CSS-transform ticker.

## Family calendar (Nextcloud)

`/etc/athan-tv/secrets.env`, root only, filled in on the box console (never in chat or git):

```
NC_URL=https://cloud.example
NC_USER=family-display
NC_APP_PASSWORD=...
```

then `sudo systemctl restart athan-local`. Any other CalDAV server works with
`CALDAV_URL` / `CALDAV_USER` / `CALDAV_PASS` instead. systemd hands the file to the unprivileged
service as a credential, so it can stay mode 600. The browser only ever sees `/api/family`:

```bash
curl -s localhost:8080/api/family | jq '{configured, online, error, updated}'
```

The backend refreshes every 90 s and keeps the last good copy on disk
(`/var/lib/athan-local/family.json`); when Nextcloud is unreachable the page keeps showing it with an
"offline" badge.

## Adhan per box

`PLAY_ADHAN` lists the prayers this box plays the adhan for (default: all five; empty = silent box).
The page always shows all five times. On the living-room box `AUDIO_OUTPUT=pipewire` plays the
adhan into `PIPEWIRE_USER`'s PipeWire session; test with `sudo /opt/athan/play-adhan.sh test`.
