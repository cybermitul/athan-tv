# athan-tv

A self-hosted prayer-times display for a living-room TV. An old mini PC runs Debian in kiosk mode, shows the day's prayer times over rotating masjid photography with an hourly Quran ayah and hadith, and plays the adhan through the TV speakers at each of the five prayers.

Everything runs locally except three free, keyless APIs: [Aladhan](https://aladhan.com/prayer-times-api) for prayer times, [alquran.cloud](https://alquran.cloud/api) for the Quran, and [fawazahmed0/hadith-api](https://github.com/fawazahmed0/hadith-api) for hadith. News headlines come from the publishers' public RSS feeds, weather from [Open-Meteo](https://open-meteo.com), and alerts from the [US National Weather Service](https://www.weather.gov/documentation/services-web-api). The page caches the last good data, so a network outage never leaves the TV blank.

## Features

- Live clock, Gregorian date, and Hijri date in Arabic and English
- Fajr, Sunrise, Dhuhr, Asr, Maghrib, Isha with the current prayer highlighted; Dhuhr becomes Jumu'ah on Fridays
- Next-prayer countdown that pulses gold in the final 10 minutes
- Ayah of the Hour and Hadith of the Hour (Sahih al-Bukhari / Sahih Muslim) in Arabic, with English, Urdu, and Bengali translations rotating underneath; text auto-sizes to fit
- Current weather in the header: temperature, feels-like, high/low, rain chance, wind, humidity (Open-Meteo)
- Alert bar for official National Weather Service watches and warnings, plus heads-ups for rain in the next 12 hours, freezing lows, and very hot days; colour-coded by severity
- Rotating right panel, one full-size slide at a time: **Ayah of the Hour** and **Hadith of the Hour** (Arabic with English, Urdu and Bengali translations, each language shown once per pass), a **7-Day Forecast**, **Breaking News** (the latest NBC, CBS and ABC headlines with their age; anything under an hour old is marked NEW), a **Markets** board (WTI and Brent crude in a large top row, then major indices, 10-year yield and gold, with intraday sparklines), then **This Week** (family calendar) and **Lists** (groceries, to-do) from a self-hosted CalDAV server so family iPhones use the built-in Calendar and Reminders apps (see [docs/FAMILY.md](docs/FAMILY.md))
- Two scrolling headline tickers: US markets news (MarketWatch, CNBC) and Bengali news (BBC বাংলা, DW বাংলা); any RSS, RDF or Atom feed works, refreshed every 15 minutes
- Background photos that crossfade every 10 minutes
- Adhan at all five prayers via `at` jobs queued nightly by cron, with an optional separate recording and volume for Fajr
- Survives reboots and power cuts: auto-login, auto-launch, Chromium crash-bar suppression, network retry

## How it works

```
cron 00:05 / @reboot ──► schedule-athan.sh ──► Aladhan API
                               │
                               ├─► web/timings.json (read by the page)
                               └─► at HH:MM ──► play-adhan.sh ──► mpg123 ──► ALSA ──► HDMI ──► TV speakers

LightDM autologin ──► Openbox ──► Chromium --kiosk ──► http://localhost:8080
                                                         │
                                          nginx (Docker) serves /opt/athan/web
                                                         │
                                  index.html ──► alquran.cloud / hadith-api (Aladhan only as a fallback)
                                                 ├─► timings.json ◄── schedule-athan.sh (cron 00:05)
                                                 ├─► news.json    ◄── fetch-news.py    (cron */15) ◄── RSS feeds
                                                 ├─► weather.json ◄── fetch-weather.py (cron */10) ◄── Open-Meteo + api.weather.gov
                                                 └─► family.json  ◄── fetch-family.py  (cron */5)  ◄── Radicale (CalDAV) on Unraid
```

News and weather are fetched by the box, not the browser: news sites don't send CORS headers, so a page can't read their feeds directly. `fetch-news.py` writes only headlines and source names to `web/news.json`, atomically, and keeps the previous file if every feed fails.

Audio is deliberately decoupled from the browser. The adhan is played by the OS scheduler rather than the web page, so it still plays if Chromium crashes, and browser autoplay rules never get in the way.

`/etc/default/athan` is the single source of truth for location, calculation method, languages, and audio device. `apply-config.sh` renders it into `web/config.js` for the page, and the scheduler reads it directly, so the displayed times and the adhan times always come from the same settings.

The page also shows the scheduler's actual times: `schedule-athan.sh` saves the Aladhan response it queued the adhan from to `web/timings.json`, tagged with the date and settings, and the page uses that file when it matches today and `config.js`. Only if it is missing or stale (for example in the minutes after midnight, or if the scheduler couldn't reach Aladhan) does the page call Aladhan itself, and it switches back to the shared file as soon as one appears.

## Living-room profile

The same code also drives a 1024×768 touch panel in the living room (`PROFILE=livingroom`): its own page with Home · Ramadan · Week · Lists · Photos tabs (Ramadan: Sehri and Iftar for the whole month), a US breaking-news ticker, a family calendar read live from Nextcloud by a small local backend, and a per-box choice of which prayers play the adhan. See [docs/LIVINGROOM.md](docs/LIVINGROOM.md).

## Hardware

Runs on a Dell OptiPlex 9020M micro (Core i3-4150T, 12 GB DDR3L, SATA SSD) on HDMI to a 32" Insignia TV, with a USB Wi-Fi dongle (MediaTek MT7601U, in-kernel driver). It previously ran on a Lenovo ThinkCentre Tiny and an i5 OptiPlex 9020M; the installed SSD moves between machines like these without reinstalling (see [Troubleshooting](docs/TROUBLESHOOTING.md#moving-the-ssd-to-another-pc)). Almost any x86-64 box with video out will work.

## Install

1. Install **Debian 13 (Trixie)** from the netinst ISO. At *Software selection*, untick every desktop environment and keep only **SSH server** and **standard system utilities**.
2. Log in as root (`su -`) and get the code:
   ```bash
   apt install -y git
   git clone https://github.com/<your-username>/athan-tv.git
   cd athan-tv
   ```
3. Run the installer with your kiosk user and coordinates:
   ```bash
   KIOSK_USER=youruser LATITUDE=40.7128 LONGITUDE=-74.0060 ./scripts/install.sh
   ```
   Add `DISABLE_IOMMU=yes` on 4th-gen Intel hardware if HDMI audio is silent (see [Troubleshooting](docs/TROUBLESHOOTING.md)).
4. Set your audio device in `/etc/default/athan` (see below), then test and reboot:
   ```bash
   /opt/athan/play-adhan.sh test
   reboot
   ```

The installer is idempotent. Re-running it after a `git pull` updates the page and scripts while keeping your `/etc/default/athan`, photos, and audio.

## Configuration

Edit `/etc/default/athan`, then apply:

```bash
/opt/athan/apply-config.sh && systemctl restart lightdm
```

| Setting | Meaning |
|---|---|
| `LATITUDE`, `LONGITUDE` | Your location |
| `METHOD` | Calculation method: 2 = ISNA, 3 = MWL, 4 = Umm al-Qura, 5 = Egyptian ([full list](https://aladhan.com/prayer-times-api)) |
| `SCHOOL` | 0 = standard Asr, 1 = Hanafi Asr |
| `TUNE` | Optional per-prayer minute offsets |
| `TRANSLATION_LANGS` | Any of `en ur bn`; Arabic is always shown |
| `FAMILY`, `CALDAV_URL`, `CALDAV_USER`, `CALDAV_PASS` | Family calendar and lists slides; see [docs/FAMILY.md](docs/FAMILY.md) |
| `FAMILY_DAYS`, `FAMILY_LISTS` | Days of calendar to show; which reminder lists, in order |
| `WEATHER` | `true`/`false` for the weather block and alert bar |
| `FORECAST`, `FORECAST_SECONDS` | `true`/`false` for the 7-day forecast slide; how long it stays up (default 45 s) |
| `BREAKING_NEWS`, `BREAKING_SECONDS`, `BREAKING_COUNT`, `TOP_NEWS_FEEDS` | Breaking News slide on/off, how long it stays up, how many headlines, and its feeds |
| `NEWS_VIDEO`, `NEWS_VIDEO_MUTED` | Live news video slide (off by default, replaced by Breaking News); keep it silent (captions on) |
| `MARKETS_SLIDE`, `MARKETS` | Markets slide on/off; `Label\|SYMBOL;...` list of Yahoo Finance symbols (up to 8) |
| `MARKETS_FEATURED` | Symbols shown large in their own top row; default `CL=F;BZ=F` (WTI and Brent crude) |
| `US_NEWS_TICKER`, `US_NEWS_LABEL`, `US_NEWS_FEEDS` | US markets news ticker: on/off, label, feeds |
| `NEWS_TICKER` | `true`/`false` to show the Bengali headline ticker |
| `NEWS_FEEDS` | `Name\|URL;Name\|URL` list of RSS/Atom feeds |
| `NEWS_SPEED` | Ticker scroll speed in screen-widths per second (default `0.055`) |
| `NEWS_LOOP_SECONDS` | If set, each ticker scrolls through all its headlines in this many seconds, overriding `NEWS_SPEED`. Speed stays between 0.025 and 0.08 screen-widths/s for readability, so the actual loop can be longer or shorter. Unset = use `NEWS_SPEED` |
| `PLAY_ADHAN` | Prayers this box plays the adhan for, e.g. `"Fajr Maghrib"`; default all five, empty = silent |
| `ALSA_DEVICE` | Audio output (see below) |
| `SCALE`, `FAJR_SCALE` | mpg123 volume scale, where 32768 = 100%. For example, `FAJR_SCALE=13000` makes Fajr about 40% volume |
| `FAJR_AUDIO` | Separate Fajr recording, used if the file exists |

**Finding the audio device.** The HDMI port connected to the TV reports the TV's model name:

```bash
grep -H "monitor_present\|monitor_name" /proc/asound/card*/eld*
aplay -L | grep -A1 '^hdmi'
```

Use the `hdmi:CARD=HDMI,DEV=N` entry that lists your TV, or `plughw:CARD=PCH,DEV=0` for the headphone jack. Address cards by name, not number, because card numbers can swap between boots.

**Background photos.** Drop any JPEGs into `/opt/athan/web/bg/` named `1.jpg` through `10.jpg`. Missing numbers are skipped. `fetch-media.sh` fills slots 1–5 with Wikimedia Commons photos and never overwrites an existing file.

## Useful commands

```bash
atq                                      # today's queued adhan jobs
tail -20 /var/log/athan-schedule.log     # scheduler and playback log
/opt/athan/play-adhan.sh test            # play the adhan now
/opt/athan/schedule-athan.sh             # re-queue today's prayers
/opt/athan/fetch-news.py                 # refresh news headlines now
/opt/athan/fetch-weather.py              # refresh weather and alerts now
/opt/athan/fetch-family.py               # refresh calendar and lists now
/opt/athan/fetch-markets.py              # refresh market prices now
docker compose -f /opt/athan/docker-compose.yml ps
systemctl restart lightdm                # restart the kiosk display
```

## Repository layout

```
web/index.html            the dashboard (single file, no build step)
web/livingroom.html       the living-room touch page (PROFILE=livingroom)
server/athan-local.py     living-room backend: page + /api/family on 127.0.0.1:8080
scripts/install.sh        end-to-end installer
scripts/schedule-athan.sh fetches times, queues at jobs, writes web/timings.json
scripts/play-adhan.sh     plays the adhan (per-prayer file and volume)
scripts/apply-config.sh   /etc/default/athan -> web/config.js
scripts/fetch-media.sh    downloads backgrounds and adhan
scripts/fetch-news.py     RSS/RDF/Atom headlines -> web/news.json
scripts/fetch-weather.py  Open-Meteo + NWS alerts -> web/weather.json
scripts/fetch-family.py   CalDAV calendar + reminder lists -> web/family.json
scripts/fetch-markets.py  Yahoo Finance chart data -> web/markets.json
server/radicale/          Radicale config, rights and compose file for Unraid
config/                   Openbox autostart, LightDM autologin, logrotate
athan.conf.example        template for /etc/default/athan
athan.livingroom.conf.example  template for /etc/athan-tv/athan.conf (living room)
docker-compose.yml        nginx:alpine serving web/ on :8080
docs/                     troubleshooting and media credits
```

## Credits

Prayer times: Aladhan. Quran text and translations: alquran.cloud (Uthmani script; Sahih International; Fateh Muhammad Jalandhry; Muhiuddin Khan). Hadith: fawazahmed0/hadith-api. Photos and adhan recording: Wikimedia Commons contributors; see [docs/CREDITS.md](docs/CREDITS.md).

## License

Code is MIT licensed (see [LICENSE](LICENSE)). Downloaded media keeps its own license, listed in [docs/CREDITS.md](docs/CREDITS.md).
