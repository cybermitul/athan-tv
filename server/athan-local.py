#!/usr/bin/env python3
"""athan-tv living-room backend: serves the page and the family calendar/lists on 127.0.0.1 only.

  GET /               -> livingroom.html (the living-room profile's page)
  GET /<file>         -> static files from the web directory (timings.json, news.json, ...)
  GET /api/family     -> {"configured", "online", "error", "updated", "days": [...], "lists": [...]}

The CalDAV credentials never reach the browser: they are read here from secrets.env, which
systemd passes in as a credential (LoadCredential=), so the file can stay root-only (600).

secrets.env (Nextcloud):  NC_URL=https://cloud.example   NC_USER=family-display   NC_APP_PASSWORD=...
       or (any CalDAV):   CALDAV_URL=https://host/dav/calendars/user/   CALDAV_USER=...   CALDAV_PASS=...

A background thread refreshes from CalDAV every LR_REFRESH_SECONDS (default 90). The last good
result is kept in memory and on disk, so a Nextcloud outage shows cached data with online=false.
"""
import http.server
import importlib.util
import json
import os
import re
import socketserver
import sys
import tempfile
import threading
import time
from urllib.parse import urlsplit

HERE = os.path.dirname(os.path.abspath(__file__))
WEB = os.environ.get("ATHAN_WEB", "/opt/athan/web")
BIND = os.environ.get("LR_BIND", "127.0.0.1")
PORT = int(os.environ.get("LR_PORT", "8080"))
REFRESH = int(os.environ.get("LR_REFRESH_SECONDS", "90"))
STATE = os.environ.get("STATE_DIRECTORY", "/var/lib/athan-local").split(":")[0]
CONF = os.environ.get("ATHAN_CONF") or ("/etc/athan-tv/athan.conf" if os.path.exists("/etc/athan-tv/athan.conf")
                                        else "/etc/default/athan")
CRED_DIR = os.environ.get("CREDENTIALS_DIRECTORY")
SECRETS = os.path.join(CRED_DIR, "secrets") if CRED_DIR else os.environ.get("ATHAN_SECRETS", "/etc/athan-tv/secrets.env")
DAYS = 7                                         # Week tab; Home shows the first LR_CALENDAR_DAYS


def load_family_module():
    """fetch-family.py has a hyphen in its name, so load it by path (installed next to this file)."""
    for path in (os.path.join(HERE, "fetch-family.py"), os.path.join(HERE, "..", "scripts", "fetch-family.py")):
        if os.path.exists(path):
            spec = importlib.util.spec_from_file_location("fetch_family", path)
            mod = importlib.util.module_from_spec(spec)
            spec.loader.exec_module(mod)
            return mod
    raise RuntimeError("fetch-family.py not found next to athan-local.py")


FF = load_family_module()


def read_env(path):
    try:
        return FF.read_conf(path)
    except PermissionError:
        return {}


def caldav_settings():
    s = read_env(SECRETS)
    if s.get("NC_URL") and s.get("NC_USER") and s.get("NC_APP_PASSWORD"):
        base = s["NC_URL"].rstrip("/")
        return f"{base}/remote.php/dav/calendars/{s['NC_USER']}/", s["NC_USER"], s["NC_APP_PASSWORD"]
    if s.get("CALDAV_URL") and s.get("CALDAV_USER") and s.get("CALDAV_PASS"):
        return s["CALDAV_URL"], s["CALDAV_USER"], s["CALDAV_PASS"]
    return None


class Family:
    """Last good calendar/lists data plus whether the latest refresh worked."""

    def __init__(self):
        self.lock = threading.Lock()
        self.cache_file = os.path.join(STATE, "family.json")
        self.data = None
        self.online = False
        self.error = None
        self.configured = False
        try:
            with open(self.cache_file, encoding="utf-8") as f:
                self.data = json.load(f)
        except (OSError, ValueError):
            pass

    def refresh(self):
        settings = caldav_settings()
        conf = read_env(CONF)
        lists = [x.strip() for x in conf.get("FAMILY_LISTS", "Groceries, To-do").split(",") if x.strip()]
        if FF.caldav is None:
            result = (False, False, "python3-caldav is not installed", None)
        elif not settings:
            result = (False, False, "no CalDAV credentials in secrets.env", None)
        else:
            try:
                data = FF.collect(*settings, days=DAYS, want_lists=lists)
                result = (True, True, None, data)
            except Exception as e:                       # keep the last good data
                msg = re.sub(r"https?://\S+", "<server>", f"{type(e).__name__}: {e}")[:200]
                result = (True, False, msg, None)
        configured, online, error, data = result
        with self.lock:
            self.configured, self.online, self.error = configured, online, error
            if data is not None:
                self.data = data
                self._save(data)
        if error:
            print(f"family refresh: {error}", file=sys.stderr, flush=True)

    def _save(self, data):
        try:
            os.makedirs(STATE, exist_ok=True)
            fd, tmp = tempfile.mkstemp(dir=STATE, prefix=".family-", suffix=".json")
            with os.fdopen(fd, "w", encoding="utf-8") as f:
                json.dump(data, f, ensure_ascii=False)
            os.replace(tmp, self.cache_file)
        except OSError as e:
            print(f"could not save family cache: {e}", file=sys.stderr, flush=True)

    def snapshot(self):
        with self.lock:
            d = self.data or {}
            return {"configured": self.configured, "online": self.online, "error": self.error,
                    "updated": d.get("updated"), "days": d.get("days", []), "lists": d.get("lists", [])}

    def loop(self):
        while True:
            self.refresh()
            time.sleep(REFRESH)


FAMILY = Family()


class Handler(http.server.SimpleHTTPRequestHandler):
    server_version = "athan-local"
    sys_version = ""

    def __init__(self, *a, **kw):
        super().__init__(*a, directory=WEB, **kw)

    def end_headers(self):
        self.send_header("Cache-Control", "no-cache")
        self.send_header("X-Content-Type-Options", "nosniff")
        super().end_headers()

    def send_json(self, obj, status=200):
        body = json.dumps(obj, ensure_ascii=False).encode("utf-8")
        self.send_response(status)
        self.send_header("Content-Type", "application/json; charset=utf-8")
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def do_GET(self):
        path = urlsplit(self.path).path
        if path == "/api/family":
            return self.send_json(FAMILY.snapshot())
        if path.startswith("/api/"):
            return self.send_json({"error": "not found"}, 404)
        if path in ("/", "/index.html"):
            self.path = "/livingroom.html"
        elif any(part.startswith(".") for part in path.split("/")):
            return self.send_error(404)                  # temp files written by the fetchers
        return super().do_GET()

    def do_HEAD(self):
        if urlsplit(self.path).path in ("/", "/index.html"):
            self.path = "/livingroom.html"
        return super().do_HEAD()

    def log_request(self, code="-", size="-"):           # journald gets failed requests only
        if str(getattr(code, "value", code)).startswith(("4", "5")):
            super().log_request(code, size)


class Server(socketserver.ThreadingMixIn, http.server.HTTPServer):
    daemon_threads = True
    allow_reuse_address = True


def main():
    threading.Thread(target=FAMILY.loop, daemon=True).start()
    with Server((BIND, PORT), Handler) as httpd:
        print(f"athan-local serving {WEB} on http://{BIND}:{PORT}/", flush=True)
        httpd.serve_forever()


if __name__ == "__main__":
    main()
