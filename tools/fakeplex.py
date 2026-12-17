#!/usr/bin/env python3
"""Fake plex.tv + Plex Media Server for Plex2Luxe tests (Python 3 stdlib + the ffmpeg CLI).

Usage: python3 tools/fakeplex.py [--port 32400]
Test media is generated once into tools/.fakeplex-cache/. Every request is recorded in memory:
GET /_log returns [{method, path, query}], POST /_log/clear empties it.
"""
import argparse
import json
import os
import re
import secrets
import struct
import subprocess
import threading
import time
import unicodedata
import zlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from urllib.parse import parse_qsl, urlsplit

CACHE = os.path.join(os.path.dirname(os.path.abspath(__file__)), ".fakeplex-cache")
MACHINE_ID = "fakeplex0000machineidentifier"
USER_TOKEN, SERVER_TOKEN = "fake-user-token", "fake-server-token"
DURATION = 60000  # every item plays the same 60 s test video
LOCK = threading.RLock()
LOG, PINS, POSTERS = [], {}, {}

# --- tiny 5x7 bitmap font (columns, bit 0 = top row) for the DIRECT/TRANSCODE labels and poster initials
FONT = dict(zip("ABCDEFGHIJKLMNOPQRSTUVWXYZ?", [
    (0x7C, 0x12, 0x11, 0x12, 0x7C), (0x7F, 0x49, 0x49, 0x49, 0x36), (0x3E, 0x41, 0x41, 0x41, 0x22),
    (0x7F, 0x41, 0x41, 0x22, 0x1C), (0x7F, 0x49, 0x49, 0x49, 0x41), (0x7F, 0x09, 0x09, 0x09, 0x01),
    (0x3E, 0x41, 0x49, 0x49, 0x7A), (0x7F, 0x08, 0x08, 0x08, 0x7F), (0x00, 0x41, 0x7F, 0x41, 0x00),
    (0x20, 0x40, 0x41, 0x3F, 0x01), (0x7F, 0x08, 0x14, 0x22, 0x41), (0x7F, 0x40, 0x40, 0x40, 0x40),
    (0x7F, 0x02, 0x0C, 0x02, 0x7F), (0x7F, 0x04, 0x08, 0x10, 0x7F), (0x3E, 0x41, 0x41, 0x41, 0x3E),
    (0x7F, 0x09, 0x09, 0x09, 0x06), (0x3E, 0x41, 0x51, 0x21, 0x5E), (0x7F, 0x09, 0x19, 0x29, 0x46),
    (0x46, 0x49, 0x49, 0x49, 0x31), (0x01, 0x01, 0x7F, 0x01, 0x01), (0x3F, 0x40, 0x40, 0x40, 0x3F),
    (0x1F, 0x20, 0x40, 0x20, 0x1F), (0x3F, 0x40, 0x38, 0x40, 0x3F), (0x63, 0x14, 0x08, 0x14, 0x63),
    (0x07, 0x08, 0x70, 0x08, 0x07), (0x61, 0x51, 0x49, 0x45, 0x43), (0x02, 0x01, 0x51, 0x09, 0x06)]))
COLORS = [(192, 57, 43), (41, 128, 185), (39, 174, 96), (142, 68, 173), (211, 84, 0), (22, 160, 133),
          (127, 140, 141), (44, 62, 80)]


def render_png(text, w, h, bg, fg):
    """RGBA PNG of size w x h, text centered in the bitmap font."""
    cols = []
    for ch in text:
        cols += list(FONT.get(ch, FONT["?"])) + [0]
    cols = cols[:-1]
    s = max(1, min(w * 4 // 5 // len(cols), h * 3 // 5 // 7))
    x0, y0 = (w - len(cols) * s) // 2, (h - 7 * s) // 2
    bg, fg = bytes(bg), bytes(fg)
    blank = b"\x00" + bg * w
    glyph_rows = [b"\x00" + bg * x0 + b"".join((fg if (c >> y) & 1 else bg) * s for c in cols)
                  + bg * (w - x0 - len(cols) * s) for y in range(7)]
    raw = b"".join(glyph_rows[(y - y0) // s] if y0 <= y < y0 + 7 * s else blank for y in range(h))

    def chunk(kind, data):
        return struct.pack(">I", len(data)) + kind + data + struct.pack(">I", zlib.crc32(kind + data))
    return (b"\x89PNG\r\n\x1a\n" + chunk(b"IHDR", struct.pack(">IIBBBBB", w, h, 8, 6, 0, 0, 0))
            + chunk(b"IDAT", zlib.compress(raw)) + chunk(b"IEND", b""))


def ensure_media():
    playlist = os.path.join(CACHE, "hls", "index.m3u8")
    if os.path.exists(playlist):
        return
    os.makedirs(os.path.dirname(playlist), exist_ok=True)
    print("fakeplex: generating test media once (ffmpeg)...", flush=True)
    for word, out, hz in (("DIRECT", "direct.mp4", 440), ("TRANSCODE", "transcode.mkv", 880)):
        label = os.path.join(CACHE, word + ".png")
        with open(label, "wb") as f:
            f.write(render_png(word, 1100, 180, (0, 0, 0, 170), (255, 255, 255, 255)))
        # testsrc burns in a running seconds counter; the label goes on top.
        subprocess.run(["ffmpeg", "-v", "error", "-y", "-f", "lavfi", "-i", "testsrc=size=1280x720:rate=25:duration=60",
                        "-i", label, "-f", "lavfi", "-i", f"sine=frequency={hz}:duration=60",
                        "-filter_complex", "[0:v][1:v]overlay=(W-w)/2:30", "-c:v", "libx264", "-profile:v", "high",
                        "-level", "4.1", "-pix_fmt", "yuv420p", "-preset", "veryfast", "-g", "100", "-keyint_min", "100",
                        "-sc_threshold", "0", "-c:a", "aac", "-b:a", "128k"]
                       + (["-movflags", "+faststart"] if out.endswith(".mp4") else []) + [os.path.join(CACHE, out)],
                       check=True)
    subprocess.run(["ffmpeg", "-v", "error", "-y", "-i", os.path.join(CACHE, "transcode.mkv"), "-c", "copy",
                    "-f", "hls", "-hls_time", "4", "-hls_playlist_type", "vod",
                    "-hls_segment_filename", os.path.join(CACHE, "hls", "seg%03d.ts"), playlist], check=True)


# --- fixtures
ITEMS, CHILDREN, PARTS = {}, {}, {}
LANG = {"fre": "Français", "eng": "Anglais"}


def media(rk, container="mp4", video=None, audio=(("aac", "fre", None),), subs=()):
    v = dict(id=rk * 10, streamType=1, index=0, codec="h264", bitDepth=8, profile="high", level=41,
             width=1280, height=720, displayTitle="720p (H.264)")
    v.update(video or {})
    streams = [v]
    for i, (codec, lang, profile) in enumerate(audio):
        streams.append(dict(id=rk * 10 + 1 + i, streamType=2, index=1 + i, codec=codec, languageCode=lang,
                            channels=6 if codec == "dca" else 2, selected=i == 0,
                            displayTitle=f"{LANG[lang]} ({codec.upper()})", **({"profile": profile} if profile else {})))
    for j, (codec, lang) in enumerate(subs):
        streams.append(dict(id=rk * 10 + 5 + j, streamType=3, index=1 + len(audio) + j, codec=codec,
                            languageCode=lang, displayTitle=f"{LANG[lang]} ({codec.upper()})"))
    # Every part serves the same mp4 bytes, so its key ends in .mp4 whatever the declared container.
    part = dict(id=rk, key=f"/library/parts/{rk}/1700000000/file.mp4", container=container, duration=DURATION,
                size=4000000, Stream=streams)
    return [dict(id=rk, container=container, videoCodec=v["codec"], audioCodec=audio[0][0], width=v["width"],
                 height=v["height"], videoResolution=str(v["height"]), bitrate=4000, duration=DURATION, Part=[part])]


def add(rk, kind, title, parent=None, **extra):
    it = dict(ratingKey=str(rk), key=f"/library/metadata/{rk}", type=kind, title=title, year=1950 + rk % 70,
              summary=f"Résumé de « {title} » : une histoire fictive pour les tests de Plex2Luxe.",
              thumb=f"/library/metadata/{rk}/thumb/1700000000", art=f"/library/metadata/{rk}/art/1700000000",
              addedAt=1700000000 + rk * 60)
    if kind in ("movie", "episode"):
        it.update(duration=DURATION, Media=media(rk))
    it.update(extra)
    it = {k: v for k, v in it.items() if v is not None}
    ITEMS[str(rk)] = it
    if parent:
        CHILDREN.setdefault(str(parent), []).append(str(rk))
    return it


add(1001, "movie", "Le Fabuleux Destin d'Amélie Poulain")  # H.264/AAC mp4: direct play
add(1002, "movie", "Les Évadés de la planète Rouge (4K HDR)", Media=media(1002, "mkv", dict(
    codec="hevc", bitDepth=10, profile="main 10", level=153, width=3840, height=2160, displayTitle="4K (HEVC Main 10)")))
add(1003, "movie", "La Cité de la peur : édition spéciale", Media=media(
    1003, "mkv", audio=(("aac", "fre", None), ("dca", "eng", "dts")), subs=(("srt", "fre"), ("pgs", "eng"))))
add(1004, "movie", "La Grande Vadrouille", viewOffset=20000)
add(1005, "movie", "Les Parapluies de Cherbourg", thumb=None, art=None)
add(1006, "movie", "Il était une fois à Château-Thierry : la très longue épopée estivale d'Hélène, "
                   "de Gaël et de Françoise (version intégrale restaurée)")
WORDS = ["À bout de souffle", "Bienvenue à Gérardmer", "Ça tourne", "Désirs d'été", "Élégie de Noël",
         "Fièvre à Pâques", "Garçon manqué", "Hôtel du Nord", "Île déserte", "Jeux interdits", "Kermesse héroïque",
         "L'Écume des jours", "Mélodie en sous-sol", "Nuit étoilée", "Œil pour œil", "Pépé le Moko",
         "Quai des brumes", "Rêves de cinéma", "Sœurs de cœur", "Tête de mule", "Un été à Saint-Tropez",
         "Vénus beauté", "Week-end à Zuydcoote", "Xénia", "Yeux sans visage", "Zéro de conduite"]
for n in range(119):
    add(1007 + n, "movie", f"{WORDS[n % len(WORDS)]} {n // len(WORDS) + 1}")
SHOW = "Les Chroniques de l'Été"
add(2001, "show", SHOW, key="/library/metadata/2001/children", childCount=2, leafCount=16)
for season in (1, 2):
    srk = 2100 + season
    add(srk, "season", f"Saison {season}", parent=2001, index=season, parentRatingKey="2001", parentTitle=SHOW,
        key=f"/library/metadata/{srk}/children", leafCount=8)
    for ep in range(1, 9):
        erk = 2200 + (season - 1) * 8 + ep
        add(erk, "episode", f"Épisode {ep} : le secret de l'écluse n°{ep}", parent=srk, index=ep, parentIndex=season,
            parentRatingKey=str(srk), grandparentRatingKey="2001", grandparentTitle=SHOW,
            grandparentThumb="/library/metadata/2001/thumb/1700000000", viewOffset=15000 if erk == 2203 else None)
SECTIONS = {"1": [rk for rk, it in ITEMS.items() if it["type"] == "movie"], "2": ["2001"], "3": []}
DIRECTORIES = [dict(key="1", type="movie", title="Films", agent="tv.plex.agents.movie"),
               dict(key="2", type="show", title="Séries", agent="tv.plex.agents.series"),
               dict(key="3", type="artist", title="Musique", agent="tv.plex.agents.music")]
PARTS = {p["id"]: p for it in ITEMS.values() for m in it.get("Media", []) for p in m["Part"]}


def brief(it):
    """List calls omit Stream, like the real PMS."""
    it = json.loads(json.dumps(it))
    for m in it.get("Media", []):
        for p in m["Part"]:
            p.pop("Stream", None)
    return it


def sort_key(title):
    return unicodedata.normalize("NFD", title).encode("ascii", "ignore").decode().casefold()


def mc(**fields):
    return {"MediaContainer": fields}


class Handler(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"

    def log_message(self, *args):
        pass

    def send(self, code, body=b"", ctype="application/json"):
        if not isinstance(body, bytes):
            with LOCK:
                body = json.dumps(body, ensure_ascii=False).encode()
        self.send_response(code)
        self.send_header("Content-Type", ctype + ("; charset=utf-8" if "json" in ctype else ""))
        self.send_header("Content-Length", str(len(body)))
        self.end_headers()
        self.wfile.write(body)

    def send_file(self, path, ctype):
        size = os.path.getsize(path)
        start, end = 0, size - 1
        rng = re.fullmatch(r"bytes=(\d*)-(\d*)", self.headers.get("Range", ""))
        if rng and rng[1]:
            start, end = int(rng[1]), min(int(rng[2] or end), end)
        elif rng and rng[2]:
            start = max(0, size - int(rng[2]))
        if start > end:
            self.send_response(416)
            self.send_header("Content-Range", f"bytes */{size}")
            self.send_header("Content-Length", "0")
            return self.end_headers()
        self.send_response(206 if rng else 200)
        self.send_header("Content-Type", ctype)
        self.send_header("Accept-Ranges", "bytes")
        self.send_header("Content-Length", str(end - start + 1))
        if rng:
            self.send_header("Content-Range", f"bytes {start}-{end}/{size}")
        self.end_headers()
        with open(path, "rb") as f:
            f.seek(start)
            left = end - start + 1
            while left > 0:
                data = f.read(min(1 << 16, left))
                if not data:
                    break
                self.wfile.write(data)
                left -= len(data)

    def do_GET(self):
        try:
            self.route()
        except (BrokenPipeError, ConnectionResetError):
            self.close_connection = True

    do_POST = do_PUT = do_DELETE = do_GET

    def route(self):
        url = urlsplit(self.path)
        p, q, cmd = url.path, dict(parse_qsl(url.query, keep_blank_values=True)), self.command
        if int(self.headers.get("Content-Length") or 0):
            self.rfile.read(int(self.headers["Content-Length"]))
        if p in ("/_log", "/_log/clear"):
            with LOCK:
                if cmd == "POST":
                    LOG.clear()
                return self.send(200, LOG)
        with LOCK:
            LOG.append({"method": cmd, "path": p, "query": q})

        token = q.get("X-Plex-Token") or self.headers.get("X-Plex-Token")
        if p.startswith("/api/v2/"):
            need = USER_TOKEN if p in ("/api/v2/user", "/api/v2/resources") else None
        elif p == "/identity" or "/transcode/universal/session/" in p:
            need = None  # HLS variant/segment URLs are relative to start.m3u8, so they lose its query token
        else:
            need = SERVER_TOKEN
        if need and token != need:
            return self.send(401, {"error": "Unauthorized"})

        # plex.tv
        if p == "/api/v2/pins" and cmd == "POST":
            with LOCK:
                pin_id = 1000 + len(PINS)
                PINS[pin_id] = (time.time(), "".join(secrets.choice("ABCDEFGHJKLMNPQRSTUVWXYZ23456789") for _ in "1234"))
            return self.send(201, self.pin(pin_id))
        if m := re.fullmatch(r"/api/v2/pins/(\d+)", p):
            return self.send(200, self.pin(int(m[1]))) if int(m[1]) in PINS else self.send(404, {"error": "Not Found"})
        if p == "/api/v2/user":
            return self.send(200, {"id": 1, "uuid": "fakeuser", "username": "testeur", "title": "Testeur"})
        if p == "/api/v2/resources":
            port = self.server.server_address[1]
            return self.send(200, [
                {"name": "Serveur de test (Salon)", "product": "Plex Media Server", "provides": "server",
                 "clientIdentifier": MACHINE_ID, "accessToken": SERVER_TOKEN, "owned": True, "presence": True,
                 "httpsRequired": False, "publicAddressMatches": True, "relay": True, "connections": [
                     # No real plex.direct names: probing them would hit the internet. https on this http port fails fast.
                     {"protocol": "https", "address": "127.0.0.1", "port": port, "uri": f"https://127.0.0.1:{port}",
                      "local": True, "relay": False, "IPv6": False},
                     {"protocol": "https", "address": "127.0.0.1", "port": 1, "uri": "https://127.0.0.1:1",
                      "local": False, "relay": True, "IPv6": False}]},
                {"name": "iPhone", "product": "Plex for iOS", "provides": "client,player", "clientIdentifier": "phone",
                 "connections": []}])

        # Plex Media Server
        if p == "/identity":
            return self.send(200, mc(size=0, machineIdentifier=MACHINE_ID, version="1.40.0.0000-fake"))
        if p == "/library/sections":
            return self.send(200, mc(size=len(DIRECTORIES), Directory=DIRECTORIES))
        if m := re.fullmatch(r"/library/sections/(\w+)/all", p):
            return self.section(m[1], q)
        if p == "/hubs/continueWatching":
            items = [brief(it) for it in ITEMS.values() if it.get("viewOffset")]
            return self.send(200, mc(size=1, Hub=[dict(hubIdentifier="home.continue", key="/hubs/home/continueWatching",
                                                       title="Reprendre", type="mixed", size=len(items), Metadata=items)]))
        if m := re.fullmatch(r"/library/metadata/(\d+)", p):
            it = ITEMS.get(m[1])
            return self.send(200, mc(size=1, Metadata=[it])) if it else self.send(404, {"error": "Not Found"})
        if m := re.fullmatch(r"/library/metadata/(\d+)/children", p):
            if m[1] not in ITEMS:
                return self.send(404, {"error": "Not Found"})
            kids = [brief(ITEMS[rk]) for rk in CHILDREN.get(m[1], [])]
            return self.send(200, mc(size=len(kids), Metadata=kids))
        if p == "/photo/:/transcode":
            return self.send(200, self.poster(q), "image/png")
        if (m := re.fullmatch(r"/library/parts/(\d+)", p)) and cmd == "PUT":
            part = PARTS.get(int(m[1]))
            if not part:
                return self.send(404, {"error": "Not Found"})
            with LOCK:  # the selection is stored server-side, as on a real PMS
                for s in part["Stream"]:
                    field = {2: "audioStreamID", 3: "subtitleStreamID"}.get(s["streamType"])
                    if field in q:
                        s["selected"] = str(s["id"]) == q[field]
            return self.send(200)
        if re.fullmatch(r"/library/parts/\d+/\d+/file\.\w+", p):
            return self.send_file(os.path.join(CACHE, "direct.mp4"), "video/mp4")
        if p == "/:/timeline":
            it, t = ITEMS.get(q.get("ratingKey", "")), int(q.get("time") or 0)
            if it and t:
                with LOCK:
                    if t >= 0.9 * it.get("duration", DURATION):
                        it.pop("viewOffset", None)
                        it.setdefault("viewCount", 1)
                    else:
                        it["viewOffset"] = t
            return self.send(200, mc(size=0))
        # Transcodes ignore `offset` (the rendition always starts at 0); it stays visible in /_log.
        if p == "/video/:/transcode/universal/start.m3u8":
            body = ("#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=3000000,RESOLUTION=1280x720\n"
                    f"session/{q.get('session', 'none')}/base/index.m3u8\n")
            return self.send(200, body.encode(), "application/vnd.apple.mpegurl")
        if m := re.fullmatch(r"/video/:/transcode/universal/session/[^/]+/base/(index\.m3u8|seg\d+\.ts)", p):
            return self.send_file(os.path.join(CACHE, "hls", m[1]),
                                  "application/vnd.apple.mpegurl" if m[1].endswith("m3u8") else "video/mp2t")
        if p == "/video/:/transcode/universal/start.mkv":
            return self.send_file(os.path.join(CACHE, "transcode.mkv"), "video/x-matroska")
        if p == "/video/:/transcode/universal/decision":
            direct = q.get("directPlay") == "1"
            return self.send(200, mc(size=1, generalDecisionCode=1000 if direct else 1001,
                                     generalDecisionText="Direct play OK." if direct else "Direct play not available; Conversion OK.",
                                     directPlayDecisionCode=1000 if direct else 3000, transcodeDecisionCode=1001))
        if p in ("/video/:/transcode/universal/stop", "/video/:/transcode/universal/ping"):
            return self.send(200)
        self.send(404, {"error": "Not Found"})

    def pin(self, pin_id):
        created, code = PINS[pin_id]
        return {"id": pin_id, "code": code, "product": "Plex2Luxe", "trusted": False, "expiresIn": 1800,
                "clientIdentifier": self.headers.get("X-Plex-Client-Identifier"),
                "authToken": USER_TOKEN if time.time() - created >= 3 else None}  # linked 3 s after creation

    def section(self, key, q):
        items = [ITEMS[rk] for rk in SECTIONS.get(key, [])]
        sort = q.get("sort", "")
        if sort.startswith("addedAt"):
            items.sort(key=lambda it: it["addedAt"], reverse=sort.endswith(":desc"))
        else:
            items.sort(key=lambda it: sort_key(it["title"]))
        start = int(q.get("X-Plex-Container-Start") or self.headers.get("X-Plex-Container-Start") or 0)
        size = q.get("X-Plex-Container-Size") or self.headers.get("X-Plex-Container-Size")
        page = items[start:start + int(size)] if size is not None else items[start:]
        self.send(200, mc(size=len(page), totalSize=len(items), offset=start, Metadata=[brief(it) for it in page]))

    def poster(self, q):
        w = min(max(int(float(q.get("width") or 300)), 16), 1920)
        h = min(max(int(float(q.get("height") or 450)), 16), 1920)
        m = re.search(r"/library/metadata/(\d+)/", q.get("url", ""))
        it = ITEMS.get(m[1]) if m else None
        key = (it["ratingKey"] if it else "?", w, h)
        if key not in POSTERS:
            title = it["title"] if it else "?"
            initial = unicodedata.normalize("NFD", next((c for c in title if c.isalnum()), "?"))[0].upper()
            color = COLORS[int(key[0]) % len(COLORS)] if it else (90, 90, 90)
            POSTERS[key] = render_png(initial, w, h, color + (255,), (255, 255, 255, 255))
        return POSTERS[key]


def main():
    ap = argparse.ArgumentParser(description="Fake plex.tv + Plex Media Server for Plex2Luxe tests")
    ap.add_argument("--port", type=int, default=32400)
    port = ap.parse_args().port
    ensure_media()
    server = ThreadingHTTPServer(("127.0.0.1", port), Handler)
    print(f"fakeplex: http://127.0.0.1:{port} (plex.tv + PMS; request log at /_log)", flush=True)
    try:
        server.serve_forever()
    except KeyboardInterrupt:
        pass


if __name__ == "__main__":
    main()
